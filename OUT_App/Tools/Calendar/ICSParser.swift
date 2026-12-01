import Foundation

/// Erreurs explicites liées à l'importation ou au parsing iCalendar (.ics / webcal://).
enum ICSParserError: LocalizedError {
    case invalidURL
    case badServerStatus(Int)
    case htmlPageInsteadOfCalendar
    case emptyOrInvalidICS
    case networkFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "L'adresse du flux iCal est invalide (utilise https://, http:// ou webcal://)."
        case .badServerStatus(let code):
            if code == 401 || code == 403 {
                return "Accès refusé par le service (HTTP \(code)). Vérifie que le lien iCal est bien actif ou génère un nouveau lien."
            }
            return "Le serveur du calendrier a répondu avec l'erreur HTTP \(code)."
        case .htmlPageInsteadOfCalendar:
            return "Ce lien renvoie une page web et non un flux iCal (.ics). Copie le lien d'export iCal depuis Pronote ou Mon Bureau Numérique."
        case .emptyOrInvalidICS:
            return "Le fichier ou flux reçu ne contient aucun bloc iCalendar valide (BEGIN:VCALENDAR)."
        case .networkFailed(let reason):
            return "Impossible de charger le calendrier : \(reason)"
        }
    }
}

/// Parseur RFC 5545 léger pour flux `.ics` Pronote, Mon Bureau Numérique, ENT et agendas standards.
enum ICSParser {
    private static let fastSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.httpMaximumConnectionsPerHost = 6
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    static func fetchAndParse(from url: URL, source: CalendarEventSource) async throws -> [CalendarUnifiedEvent] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("text/calendar, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("OUT-iOS/1.0", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await fastSession.data(for: request)
        } catch {
            throw ICSParserError.networkFailed(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ICSParserError.badServerStatus(http.statusCode)
        }

        guard let rawText = decodeText(from: data) else {
            throw ICSParserError.emptyOrInvalidICS
        }
        return try parse(icsText: rawText, source: source)
    }

    static func parseLocalFile(at url: URL, source: CalendarEventSource) throws -> [CalendarUnifiedEvent] {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let data = try Data(contentsOf: url)
        guard let rawText = decodeText(from: data) else {
            throw ICSParserError.emptyOrInvalidICS
        }
        return try parse(icsText: rawText, source: source)
    }

    static func parse(icsText: String, source: CalendarEventSource) throws -> [CalendarUnifiedEvent] {
        let trimmedHead = icsText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmedHead.hasPrefix("<!doctype") || trimmedHead.hasPrefix("<html") {
            throw ICSParserError.htmlPageInsteadOfCalendar
        }
        guard icsText.contains("BEGIN:VCALENDAR") || icsText.contains("BEGIN:VEVENT") else {
            throw ICSParserError.emptyOrInvalidICS
        }

        let unfolded = unfoldICSLines(icsText)
        let lines = unfolded.components(separatedBy: "\n")

        var events: [CalendarUnifiedEvent] = []
        var inEvent = false
        var uid: String?
        var summary: String?
        var location: String?
        var descriptionText: String?
        var statusRaw: String?
        var categoriesRaw: String?
        var startParsed: (date: Date, isAllDay: Bool)?
        var endParsed: (date: Date, isAllDay: Bool)?
        var durationSeconds: TimeInterval?

        func resetBuilder() {
            uid = nil
            summary = nil
            location = nil
            descriptionText = nil
            statusRaw = nil
            categoriesRaw = nil
            startParsed = nil
            endParsed = nil
            durationSeconds = nil
        }

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .newlines)
            if line == "BEGIN:VEVENT" {
                inEvent = true
                resetBuilder()
                continue
            }
            if line == "END:VEVENT" {
                if inEvent, let start = startParsed {
                    let computedEnd: Date
                    if let end = endParsed {
                        computedEnd = end.date > start.date ? end.date : start.date.addingTimeInterval(start.isAllDay ? 86400 : 3600)
                    } else if let durationSeconds, durationSeconds > 0 {
                        computedEnd = start.date.addingTimeInterval(durationSeconds)
                    } else {
                        computedEnd = start.date.addingTimeInterval(start.isAllDay ? 86400 : 3600)
                    }

                    let cleanTitle = unescapeICSText(summary ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedTitle = cleanTitle.isEmpty ? "Événement sans titre" : cleanTitle
                    let cleanLoc = unescapeICSText(location ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanNotes = unescapeICSText(descriptionText ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanCategories = unescapeICSText(categoriesRaw ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)

                    let stableUID = uid ?? "\(resolvedTitle)_\(Int(start.date.timeIntervalSince1970))"
                    let eventID = "\(sourcePrefix(for: source))::\(stableUID)::\(Int(start.date.timeIntervalSince1970))"
                    let classification = CalendarStatusClassifier.classify(
                        statusRaw: statusRaw,
                        categoriesRaw: cleanCategories.isEmpty ? nil : cleanCategories,
                        title: resolvedTitle,
                        notes: cleanNotes.isEmpty ? nil : cleanNotes,
                        location: cleanLoc.isEmpty ? nil : cleanLoc
                    )

                    events.append(
                        CalendarUnifiedEvent(
                            id: eventID,
                            uid: stableUID,
                            title: resolvedTitle,
                            startDate: start.date,
                            endDate: computedEnd,
                            isAllDay: start.isAllDay,
                            location: cleanLoc.isEmpty ? nil : cleanLoc,
                            notes: cleanNotes.isEmpty ? nil : cleanNotes,
                            isCancelled: classification.isCancelled,
                            modificationKind: classification.kind,
                            absenceReason: classification.reason,
                            mergedSources: [],
                            source: source
                        )
                    )
                }
                inEvent = false
                resetBuilder()
                continue
            }

            guard inEvent else { continue }
            guard let colonIndex = line.firstIndex(of: ":") else { continue }
            let propPart = String(line[..<colonIndex])
            let valuePart = String(line[line.index(after: colonIndex)...])

            let propSegments = propPart.split(separator: ";", omittingEmptySubsequences: true)
            guard let nameSub = propSegments.first else { continue }
            let propName = nameSub.uppercased()
            let params = propSegments.dropFirst().map(String.init)

            switch propName {
            case "UID":
                uid = valuePart.trimmingCharacters(in: .whitespacesAndNewlines)
            case "SUMMARY":
                summary = valuePart
            case "LOCATION":
                location = valuePart
            case "DESCRIPTION":
                descriptionText = valuePart
            case "STATUS":
                statusRaw = valuePart.trimmingCharacters(in: .whitespacesAndNewlines)
            case "CATEGORIES":
                categoriesRaw = valuePart
            case "DTSTART":
                startParsed = parseICSDate(value: valuePart, params: params)
            case "DTEND":
                endParsed = parseICSDate(value: valuePart, params: params)
            case "DURATION":
                durationSeconds = parseDuration(valuePart)
            default:
                break
            }
        }

        return events.sorted { $0.startDate < $1.startDate }
    }

    private static func sourcePrefix(for source: CalendarEventSource) -> String {
        switch source {
        case .service(let id, _, _, _):
            return id.uuidString
        case .phone(let id, _, _, _, _, _):
            return id
        }
    }

    private static func decodeText(from data: Data) -> String? {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if let latin1 = String(data: data, encoding: .isoLatin1) { return latin1 }
        return String(data: data, encoding: .windowsCP1252)
    }

    private static func unfoldICSLines(_ text: String) -> String {
        var normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        normalized = normalized.replacingOccurrences(of: "\r", with: "\n")
        normalized = normalized.replacingOccurrences(of: "\n ", with: "")
        normalized = normalized.replacingOccurrences(of: "\n\t", with: "")
        return normalized
    }

    private static func unescapeICSText(_ raw: String) -> String {
        var out = raw
        out = out.replacingOccurrences(of: "\\n", with: "\n")
        out = out.replacingOccurrences(of: "\\N", with: "\n")
        out = out.replacingOccurrences(of: "\\,", with: ",")
        out = out.replacingOccurrences(of: "\\;", with: ";")
        out = out.replacingOccurrences(of: "\\\\", with: "\\")
        return out
    }

    private static let gregorianBase: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }()

    private final class TimeZoneCacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var calendarsByTZID: [String: Calendar] = [:]
        private var utcCalendar: Calendar = {
            var c = Calendar(identifier: .gregorian)
            c.locale = Locale(identifier: "en_US_POSIX")
            c.timeZone = TimeZone(secondsFromGMT: 0) ?? TimeZone(abbreviation: "UTC") ?? .current
            return c
        }()
        private var localCalendar: Calendar = {
            var c = Calendar(identifier: .gregorian)
            c.locale = Locale(identifier: "en_US_POSIX")
            c.timeZone = .current
            return c
        }()

        func calendar(isUTC: Bool, tzid: String?) -> Calendar {
            if isUTC { return utcCalendar }
            guard let tzid, !tzid.isEmpty else { return localCalendar }

            lock.lock()
            defer { lock.unlock() }
            if let cached = calendarsByTZID[tzid] {
                return cached
            }
            var c = ICSParser.gregorianBase
            if let exact = TimeZone(identifier: tzid) {
                c.timeZone = exact
            } else if tzid.localizedCaseInsensitiveContains("paris") {
                c.timeZone = TimeZone(identifier: "Europe/Paris") ?? .current
            } else {
                c.timeZone = .current
            }
            calendarsByTZID[tzid] = c
            return c
        }
    }

    private static let tzCache = TimeZoneCacheBox()

    private static func parseICSDate(value: String, params: [String]) -> (date: Date, isAllDay: Bool)? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        var tzid: String?
        var isValueDate = false

        for p in params {
            let upper = p.uppercased()
            if upper == "VALUE=DATE" {
                isValueDate = true
            } else if upper.hasPrefix("TZID=") {
                tzid = String(p.dropFirst("TZID=".count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }

        let bytes = Array(trimmed.utf8)
        guard bytes.count >= 8 else { return nil }
        guard let year = asciiDigits(bytes, start: 0, count: 4),
              let month = asciiDigits(bytes, start: 4, count: 2),
              let day = asciiDigits(bytes, start: 6, count: 2) else {
            return nil
        }

        if isValueDate || bytes.count == 8 {
            let cal = tzCache.calendar(isUTC: false, tzid: nil)
            var comps = DateComponents()
            comps.year = year
            comps.month = month
            comps.day = day
            comps.hour = 0
            comps.minute = 0
            comps.second = 0
            guard let d = cal.date(from: comps) else { return nil }
            return (d, true)
        }

        guard bytes.count >= 13, bytes[8] == 0x54 /* 'T' */,
              let hour = asciiDigits(bytes, start: 9, count: 2),
              let minute = asciiDigits(bytes, start: 11, count: 2) else {
            return nil
        }

        let second: Int
        if bytes.count >= 15, let sec = asciiDigits(bytes, start: 13, count: 2) {
            second = sec
        } else {
            second = 0
        }

        let isUTC = (bytes.last == 0x5A /* 'Z' */)
        let cal = tzCache.calendar(isUTC: isUTC, tzid: tzid)
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        guard let d = cal.date(from: comps) else { return nil }
        return (d, false)
    }

    private static func asciiDigits(_ bytes: [UInt8], start: Int, count: Int) -> Int? {
        guard start + count <= bytes.count else { return nil }
        var value = 0
        for idx in start..<(start + count) {
            let b = bytes[idx]
            guard b >= 0x30 && b <= 0x39 else { return nil }
            value = value * 10 + Int(b - 0x30)
        }
        return value
    }

    private static func parseDuration(_ raw: String) -> TimeInterval? {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard upper.hasPrefix("P") || upper.hasPrefix("+P") else { return nil }
        let body = upper.replacingOccurrences(of: "+", with: "").dropFirst()
        var days = 0.0
        var hours = 0.0
        var minutes = 0.0
        var seconds = 0.0

        var inTime = false
        var numberBuffer = ""

        for ch in body {
            if ch == "T" {
                inTime = true
                numberBuffer = ""
                continue
            }
            if ch.isNumber {
                numberBuffer.append(ch)
                continue
            }
            let val = Double(numberBuffer) ?? 0
            numberBuffer = ""
            switch ch {
            case "W": days += val * 7
            case "D": days += val
            case "H": if inTime { hours += val }
            case "M": if inTime { minutes += val }
            case "S": if inTime { seconds += val }
            default: break
            }
        }
        let total = days * 86400 + hours * 3600 + minutes * 60 + seconds
        return total > 0 ? total : nil
    }
}
