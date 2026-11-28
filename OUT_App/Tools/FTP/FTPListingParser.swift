import Foundation

/// Décodeur multi-formats (MLSD, UNIX ls -l, DOS/IIS, NLST) des réponses LIST/MLSD FTP.
enum FTPListingParser {
    private static let unixMonthTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d HH:mm yyyy"
        return f
    }()

    private static let unixMonthYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d yyyy"
        return f
    }()

    private static let mlsdDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyyMMddHHmmss"
        return f
    }()

    private static let dosDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd-yy hh:mma"
        return f
    }()

    private static let dosDate4Formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd-yyyy hh:mma"
        return f
    }()

    static func normalizePath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "/" }
        let components = trimmed.split(separator: "/", omittingEmptySubsequences: true)
        var resolved: [Substring] = []
        for comp in components {
            if comp == "." { continue }
            if comp == ".." {
                if !resolved.isEmpty { resolved.removeLast() }
                continue
            }
            resolved.append(comp)
        }
        return "/" + resolved.joined(separator: "/")
    }

    static func joinPath(_ base: String, _ name: String) -> String {
        let normalizedBase = normalizePath(base)
        let cleanName = name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanName.isEmpty else { return normalizedBase }
        if normalizedBase == "/" {
            return "/\(cleanName)"
        }
        return "\(normalizedBase)/\(cleanName)"
    }

    static func parentPath(of path: String) -> String {
        let normalized = normalizePath(path)
        guard normalized != "/" else { return "/" }
        var parts = normalized.split(separator: "/", omittingEmptySubsequences: true)
        if !parts.isEmpty { parts.removeLast() }
        return "/" + parts.joined(separator: "/")
    }

    static func parse(rawListing: String, directoryPath: String, preferMLSD: Bool) -> [FTPItem] {
        var items: [FTPItem] = []
        var seenPaths: Set<String> = []
        let now = Date()
        let currentYear = Calendar.current.component(.year, from: now)
        let futureCutoff = now.addingTimeInterval(86400 * 30)

        rawListing.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return }
            if trimmed.lowercased().hasPrefix("total ") && trimmed.dropFirst(6).allSatisfy(\.isNumber) {
                return
            }

            let parsed: FTPItem?
            if preferMLSD, let mlsdItem = parseMLSDLine(line, directoryPath: directoryPath) {
                parsed = mlsdItem
            } else if let unixItem = parseUnixLine(line, directoryPath: directoryPath, currentYear: currentYear, futureCutoff: futureCutoff) {
                parsed = unixItem
            } else if let dosItem = parseDOSLine(line, directoryPath: directoryPath) {
                parsed = dosItem
            } else {
                parsed = parsePlainNameLine(trimmed, directoryPath: directoryPath)
            }

            guard let item = parsed else { return }
            if item.name == "." || item.name == ".." { return }
            if seenPaths.insert(item.fullPath).inserted {
                items.append(item)
            }
        }

        return items
    }

    // MARK: - Parseurs spécialisés

    private static func parseMLSDLine(_ line: String, directoryPath: String) -> FTPItem? {
        guard let spaceIdx = line.firstIndex(of: " ") else { return nil }
        let factsStr = String(line[..<spaceIdx])
        let rawName = String(line[line.index(after: spaceIdx)...])
        let name = rawName.trimmingCharacters(in: .newlines)
        guard !name.isEmpty, factsStr.contains("=") else { return nil }

        var isDir = false
        var size: Int64?
        var modDate: Date?
        var perm: String?

        for fact in factsStr.split(separator: ";") {
            let kv = fact.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let key = kv[0].lowercased()
            let val = String(kv[1])
            switch key {
            case "type":
                let lower = val.lowercased()
                if lower == "cdir" || lower == "pdir" {
                    return nil
                }
                isDir = (lower == "dir")
            case "size", "sizd":
                size = Int64(val)
            case "modify":
                let clean = String(val.prefix(14))
                modDate = mlsdDateFormatter.date(from: clean)
            case "perm":
                perm = val
            default:
                break
            }
        }

        return FTPItem(
            name: name,
            fullPath: joinPath(directoryPath, name),
            isDirectory: isDir,
            size: isDir ? nil : size,
            modifiedDate: modDate,
            permissions: perm
        )
    }

    private static func parseUnixLine(
        _ line: String,
        directoryPath: String,
        currentYear: Int,
        futureCutoff: Date
    ) -> FTPItem? {
        // Exemple : -rw-r--r--   1 user  group    12345 Nov 27 19:20 mon fichier.zip
        guard line.count >= 10 else { return nil }
        let firstChar = line[line.startIndex]
        guard firstChar == "-" || firstChar == "d" || firstChar == "l" else { return nil }

        // Découpage en 8 premiers jetons séparés par espaces tout en préservant les espaces dans le nom final
        var tokens: [(String, Range<String.Index>)] = []
        var cursor = line.startIndex
        while cursor < line.endIndex && tokens.count < 8 {
            while cursor < line.endIndex && (line[cursor] == " " || line[cursor] == "\t") {
                cursor = line.index(after: cursor)
            }
            guard cursor < line.endIndex else { break }
            let tokenStart = cursor
            while cursor < line.endIndex && line[cursor] != " " && line[cursor] != "\t" {
                cursor = line.index(after: cursor)
            }
            tokens.append((String(line[tokenStart..<cursor]), tokenStart..<cursor))
        }

        guard tokens.count == 8, cursor < line.endIndex else { return nil }

        // Sauter l'espace séparateur après le 8e champ sans manger les éventuels espaces du nom
        if line[cursor] == " " || line[cursor] == "\t" {
            cursor = line.index(after: cursor)
        }
        while cursor < line.endIndex && tokens[7].0.count < 4 && line[cursor] == " " {
            cursor = line.index(after: cursor)
        }
        let rawRemainder = String(line[cursor...]).trimmingCharacters(in: .newlines)
        guard !rawRemainder.isEmpty else { return nil }
        let perms = tokens[0].0
        let isSymlink = perms.hasPrefix("l")
        let isDir = perms.hasPrefix("d")

        var itemName = rawRemainder.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        if isSymlink, let arrowRange = itemName.range(of: " -> ") {
            itemName = String(itemName[..<arrowRange.lowerBound])
        }
        guard !itemName.isEmpty else { return nil }

        let sizeVal = Int64(tokens[4].0)
        let monthStr = tokens[5].0
        let dayStr = tokens[6].0
        let timeOrYearStr = tokens[7].0
        let date = parseUnixDate(
            month: monthStr,
            day: dayStr,
            timeOrYear: timeOrYearStr,
            currentYear: currentYear,
            futureCutoff: futureCutoff
        )

        return FTPItem(
            name: itemName,
            fullPath: joinPath(directoryPath, itemName),
            isDirectory: isDir,
            size: isDir ? nil : sizeVal,
            modifiedDate: date,
            permissions: perms
        )
    }

    private static func parseUnixDate(
        month: String,
        day: String,
        timeOrYear: String,
        currentYear: Int,
        futureCutoff: Date
    ) -> Date? {
        if timeOrYear.contains(":") {
            if let d = unixMonthTimeFormatter.date(from: "\(month) \(day) \(timeOrYear) \(currentYear)") {
                if d > futureCutoff {
                    return unixMonthTimeFormatter.date(from: "\(month) \(day) \(timeOrYear) \(currentYear - 1)")
                }
                return d
            }
            return nil
        }
        return unixMonthYearFormatter.date(from: "\(month) \(day) \(timeOrYear)")
    }

    private static func parseDOSLine(_ line: String, directoryPath: String) -> FTPItem? {
        // Exemple : 11-27-26  07:20PM       <DIR>          Dossier Test
        var cursor = line.startIndex
        func nextToken() -> String? {
            while cursor < line.endIndex && (line[cursor] == " " || line[cursor] == "\t") {
                cursor = line.index(after: cursor)
            }
            guard cursor < line.endIndex else { return nil }
            let start = cursor
            while cursor < line.endIndex && line[cursor] != " " && line[cursor] != "\t" {
                cursor = line.index(after: cursor)
            }
            return String(line[start..<cursor])
        }

        guard let datePart = nextToken(),
              datePart.contains("-") || datePart.contains("/"),
              let timePart = nextToken(),
              let typeOrSize = nextToken() else {
            return nil
        }

        while cursor < line.endIndex && (line[cursor] == " " || line[cursor] == "\t") {
            cursor = line.index(after: cursor)
        }
        let name = String(line[cursor...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }

        let isDir = typeOrSize.uppercased() == "<DIR>"
        let size = isDir ? nil : Int64(typeOrSize)
        let dateTime = "\(datePart) \(timePart)"
        let parsedDate = dosDateFormatter.date(from: dateTime) ?? dosDate4Formatter.date(from: dateTime)

        return FTPItem(
            name: name,
            fullPath: joinPath(directoryPath, name),
            isDirectory: isDir,
            size: size,
            modifiedDate: parsedDate,
            permissions: nil
        )
    }

    private static func parsePlainNameLine(_ name: String, directoryPath: String) -> FTPItem? {
        guard !name.isEmpty else { return nil }
        return FTPItem(
            name: name,
            fullPath: joinPath(directoryPath, name),
            isDirectory: false,
            size: nil,
            modifiedDate: nil,
            permissions: nil
        )
    }
}
