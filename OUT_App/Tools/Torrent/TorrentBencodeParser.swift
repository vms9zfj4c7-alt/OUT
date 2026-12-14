import CommonCrypto
import Foundation

/// Parseur natif Bencode (.torrent), liens Magnet (Hex & Base32) et listes de films / jeux vidéo.
enum TorrentBencodeParser {

    // MARK: - Nœuds Bencode réutilisables (Torrents, Trackers HTTP, DHT, BEP 10 / 9)

    indirect enum BencodeNode {
        case integer(Int64)
        case bytes([UInt8])
        case list([BencodeNode])
        case dictionary([(key: [UInt8], value: BencodeNode)], rawStart: Int, rawEnd: Int)

        func stringValue() -> String? {
            guard case .bytes(let raw) = self else { return nil }
            if let utf8 = String(bytes: raw, encoding: .utf8) { return utf8 }
            return String(bytes: raw, encoding: .isoLatin1)
        }

        func rawBytesValue() -> [UInt8]? {
            guard case .bytes(let raw) = self else { return nil }
            return raw
        }

        func int64Value() -> Int64? {
            guard case .integer(let v) = self else { return nil }
            return v
        }

        func listValue() -> [BencodeNode]? {
            guard case .list(let items) = self else { return nil }
            return items
        }

        func dictValue(for key: String) -> BencodeNode? {
            guard case .dictionary(let pairs, _, _) = self else { return nil }
            let target = Array(key.utf8)
            return pairs.first { $0.key == target }?.value
        }

        func rawRange() -> Range<Int>? {
            switch self {
            case .dictionary(_, let start, let end):
                return start..<end
            default:
                return nil
            }
        }
    }

    struct BitTorrentFileSpan {
        let fileIndex: Int
        let path: String
        let byteOffset: Int64
        let length: Int64
    }

    struct BitTorrentLayout {
        let infoHashBytes: [UInt8]
        let infoHashHex: String
        let name: String
        let pieceLength: Int64
        let pieceHashes: [Data]
        let totalLength: Int64
        let files: [BitTorrentFileSpan]
        let trackers: [String]
        let isPrivate: Bool
    }

    static func decodePrefix(_ bytes: [UInt8]) throws -> (node: BencodeNode, nextOffset: Int) {
        var cursor = 0
        let node = try decodeValue(bytes: bytes, cursor: &cursor, depth: 0)
        return (node, cursor)
    }

    static func encode(_ node: BencodeNode) -> Data {
        var out = Data()
        appendEncoded(node, to: &out)
        return out
    }

    private static func appendEncoded(_ node: BencodeNode, to out: inout Data) {
        switch node {
        case .integer(let v):
            out.append(contentsOf: "i\(v)e".utf8)
        case .bytes(let raw):
            out.append(contentsOf: "\(raw.count):".utf8)
            out.append(contentsOf: raw)
        case .list(let items):
            out.append(UInt8(ascii: "l"))
            for item in items {
                appendEncoded(item, to: &out)
            }
            out.append(UInt8(ascii: "e"))
        case .dictionary(let pairs, _, _):
            out.append(UInt8(ascii: "d"))
            let sorted = pairs.sorted { lhs, rhs in
                lhs.key.lexicographicallyPrecedes(rhs.key)
            }
            for (k, v) in sorted {
                out.append(contentsOf: "\(k.count):".utf8)
                out.append(contentsOf: k)
                appendEncoded(v, to: &out)
            }
            out.append(UInt8(ascii: "e"))
        }
    }

    static func wrapRawInfoDictionary(_ infoData: Data, trackers: [String]) -> Data {
        var out = Data()
        out.append(UInt8(ascii: "d"))
        if let first = trackers.first, !first.isEmpty {
            let k = Array("announce".utf8)
            let v = Array(first.utf8)
            out.append(contentsOf: "\(k.count):".utf8)
            out.append(contentsOf: k)
            out.append(contentsOf: "\(v.count):".utf8)
            out.append(contentsOf: v)
        }
        if trackers.count > 1 {
            let k = Array("announce-list".utf8)
            out.append(contentsOf: "\(k.count):".utf8)
            out.append(contentsOf: k)
            let tierNodes = trackers.map { BencodeNode.list([.bytes(Array($0.utf8))]) }
            appendEncoded(.list(tierNodes), to: &out)
        }
        let infoKey = Array("info".utf8)
        out.append(contentsOf: "\(infoKey.count):".utf8)
        out.append(contentsOf: infoKey)
        out.append(infoData)
        out.append(UInt8(ascii: "e"))
        return out
    }

    static func parseBitTorrentLayout(from torrentData: Data) throws -> BitTorrentLayout {
        let bytes = [UInt8](torrentData)
        guard !bytes.isEmpty else {
            throw TorrentToolError.invalidTorrentFormat("Données torrent vides.")
        }
        var cursor = 0
        let root = try decodeValue(bytes: bytes, cursor: &cursor, depth: 0)
        guard case .dictionary = root else {
            throw TorrentToolError.invalidTorrentFormat("Racine Bencode invalide.")
        }
        guard let infoDict = root.dictValue(for: "info"),
              case .dictionary = infoDict,
              let infoRange = infoDict.rawRange() else {
            throw TorrentToolError.invalidTorrentFormat("Dictionnaire info manquant.")
        }
        guard let pieceLength = infoDict.dictValue(for: "piece length")?.int64Value(), pieceLength > 0,
              let rawPieces = infoDict.dictValue(for: "pieces")?.rawBytesValue(),
              rawPieces.count >= 20, rawPieces.count % 20 == 0 else {
            throw TorrentToolError.invalidTorrentFormat("Table des pièces SHA-1 absente ou invalide.")
        }

        let hashBytes = sha1Bytes(of: bytes[infoRange])
        let hashHex = hashBytes.map { String(format: "%02x", $0) }.joined()
        let name = infoDict.dictValue(for: "name.utf-8")?.stringValue()
            ?? infoDict.dictValue(for: "name")?.stringValue()
            ?? "Torrent \(String(hashHex.prefix(8)))"

        var pieceHashes: [Data] = []
        pieceHashes.reserveCapacity(rawPieces.count / 20)
        var pos = 0
        while pos + 20 <= rawPieces.count {
            pieceHashes.append(Data(rawPieces[pos..<(pos + 20)]))
            pos += 20
        }

        var trackers: [String] = []
        if let single = root.dictValue(for: "announce")?.stringValue(), !single.isEmpty {
            trackers.append(single)
        }
        if case .list(let tiers) = root.dictValue(for: "announce-list") {
            for tier in tiers {
                if case .list(let urls) = tier {
                    for u in urls {
                        if let s = u.stringValue(), !s.isEmpty, !trackers.contains(s) {
                            trackers.append(s)
                        }
                    }
                }
            }
        }

        var spans: [BitTorrentFileSpan] = []
        var runningOffset: Int64 = 0

        if case .list(let fileDicts) = infoDict.dictValue(for: "files") {
            for (offset, item) in fileDicts.enumerated() {
                let len = max(0, item.dictValue(for: "length")?.int64Value() ?? 0)
                let pathVal = item.dictValue(for: "path.utf-8") ?? item.dictValue(for: "path")
                var segs: [String] = []
                if case .list(let sv) = pathVal {
                    for s in sv {
                        if let txt = s.stringValue(), !txt.isEmpty { segs.append(txt) }
                    }
                }
                let relPath = segs.isEmpty ? "fichier_\(offset + 1)" : segs.joined(separator: "/")
                spans.append(BitTorrentFileSpan(
                    fileIndex: offset + 1,
                    path: relPath,
                    byteOffset: runningOffset,
                    length: len
                ))
                runningOffset += len
            }
        } else {
            let len = max(0, infoDict.dictValue(for: "length")?.int64Value() ?? 0)
            spans.append(BitTorrentFileSpan(
                fileIndex: 1,
                path: name,
                byteOffset: 0,
                length: len
            ))
            runningOffset = len
        }

        let isPrivate = (infoDict.dictValue(for: "private")?.int64Value() ?? 0) == 1

        let expectedPieces = runningOffset > 0 ? Int((runningOffset + pieceLength - 1) / pieceLength) : 0
        guard pieceHashes.count >= expectedPieces else {
            throw TorrentToolError.invalidTorrentFormat("Nombre d'empreintes SHA-1 insuffisant.")
        }

        return BitTorrentLayout(
            infoHashBytes: hashBytes,
            infoHashHex: hashHex,
            name: name,
            pieceLength: pieceLength,
            pieceHashes: pieceHashes,
            totalLength: runningOffset,
            files: spans,
            trackers: trackers,
            isPrivate: isPrivate
        )
    }

    // MARK: - Parseur .torrent complet

    static func parseTorrentFile(data: Data, fileNameHint: String? = nil) throws -> TorrentSourceManifest {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else {
            throw TorrentToolError.invalidTorrentFormat("Le fichier est vide.")
        }

        var cursor = 0
        let root = try decodeValue(bytes: bytes, cursor: &cursor, depth: 0)
        guard case .dictionary = root else {
            throw TorrentToolError.invalidTorrentFormat("La racine n'est pas un dictionnaire Bencode.")
        }

        guard let infoDict = root.dictValue(for: "info"),
              case .dictionary = infoDict,
              let infoRange = infoDict.rawRange() else {
            throw TorrentToolError.invalidTorrentFormat("Section 'info' absente ou invalide.")
        }

        let hasV1Pieces = infoDict.dictValue(for: "pieces")?.rawBytesValue()?.isEmpty == false
        if !hasV1Pieces && (infoDict.dictValue(for: "meta version")?.int64Value() == 2 || infoDict.dictValue(for: "file tree") != nil) {
            throw TorrentToolError.invalidTorrentFormat("Les torrents BitTorrent v2 seuls ne sont pas encore supportés.")
        }

        let infoHash = sha1Hex(of: bytes[infoRange])

        let torrentName = infoDict.dictValue(for: "name.utf-8")?.stringValue()
            ?? infoDict.dictValue(for: "name")?.stringValue()
            ?? fileNameHint?.replacingOccurrences(of: ".torrent", with: "", options: .caseInsensitive)
            ?? "Torrent \(String(infoHash.prefix(8)))"

        var trackers: [String] = []
        if let single = root.dictValue(for: "announce")?.stringValue(), !single.isEmpty {
            trackers.append(single)
        }
        if case .list(let tierList) = root.dictValue(for: "announce-list") {
            for tier in tierList {
                if case .list(let urls) = tier {
                    for u in urls {
                        if let str = u.stringValue(), !str.isEmpty, !trackers.contains(str) {
                            trackers.append(str)
                        }
                    }
                }
            }
        }

        var entries: [TorrentFileEntry] = []

        if case .list(let fileDicts) = infoDict.dictValue(for: "files") {
            for (offset, item) in fileDicts.enumerated() {
                let length = item.dictValue(for: "length")?.int64Value() ?? 0
                let pathValue = item.dictValue(for: "path.utf-8") ?? item.dictValue(for: "path")
                var pathSegments: [String] = []
                if case .list(let segValues) = pathValue {
                    for seg in segValues {
                        if let s = seg.stringValue(), !s.isEmpty {
                            pathSegments.append(s)
                        }
                    }
                }
                if pathSegments.isEmpty {
                    pathSegments = ["fichier_\(offset + 1)"]
                }
                // Ignore les fichiers padding BitTorrent v2/merkle éventuels
                if pathSegments.first == ".pad" { continue }

                let relativePath = pathSegments.joined(separator: "/")
                let fullDisplayPath = pathSegments.count > 1 ? relativePath : "\(torrentName)/\(relativePath)"
                let fileName = pathSegments.last ?? relativePath
                let folderPath = pathSegments.count > 1 ? pathSegments.dropLast().joined(separator: "/") : ""
                let ext = (fileName as NSString).pathExtension.lowercased()
                let parsed = MediaCatalogGrouper.parseReleaseMetadata(path: fullDisplayPath, fileExtension: ext)
                let idx = offset + 1

                entries.append(
                    TorrentFileEntry(
                        id: "torrent-\(infoHash)-\(idx)",
                        fileIndex: idx,
                        path: relativePath,
                        name: fileName,
                        folderPath: folderPath,
                        pathComponents: pathSegments,
                        sizeBytes: max(0, length),
                        fileExtension: ext,
                        debridTorrentID: nil,
                        debridFileID: "\(idx)",
                        directURL: nil,
                        parsed: parsed
                    )
                )
            }
        } else {
            let length = infoDict.dictValue(for: "length")?.int64Value() ?? 0
            let ext = (torrentName as NSString).pathExtension.lowercased()
            let parsed = MediaCatalogGrouper.parseReleaseMetadata(path: torrentName, fileExtension: ext)
            entries.append(
                TorrentFileEntry(
                    id: "torrent-\(infoHash)-1",
                    fileIndex: 1,
                    path: torrentName,
                    name: torrentName,
                    folderPath: "",
                    pathComponents: [torrentName],
                    sizeBytes: max(0, length),
                    fileExtension: ext,
                    debridTorrentID: nil,
                    debridFileID: "1",
                    directURL: nil,
                    parsed: parsed
                )
            )
        }

        let magnetURI = buildMagnetURI(hash: infoHash, displayName: torrentName, trackers: trackers)
        let tree = buildFolderTree(from: entries)
        let totalBytes = entries.reduce(0) { $0 + max(0, $1.sizeBytes) }
        let comment = root.dictValue(for: "comment.utf-8")?.stringValue()
            ?? root.dictValue(for: "comment")?.stringValue()

        return TorrentSourceManifest(
            id: UUID(),
            title: torrentName,
            kind: .torrentFile,
            infoHash: infoHash,
            magnetURI: magnetURI,
            rawTorrentData: data,
            trackers: trackers,
            files: entries,
            rootFolders: tree.folders,
            rootFiles: tree.rootFiles,
            totalBytes: totalBytes,
            debridProvider: nil,
            debridTorrentID: nil,
            debridStatus: nil,
            createdAt: Date(),
            notes: comment
        )
    }

    // MARK: - Parseur Magnet (Hex 40 & Base32 32)

    struct ParsedMagnet {
        let infoHash: String
        let displayName: String?
        let trackers: [String]
        let exactLength: Int64?
        let normalizedURI: String
    }

    static func parseMagnetURI(_ raw: String) throws -> ParsedMagnet {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("magnet:?") else {
            throw TorrentToolError.invalidMagnet("Le lien doit commencer par magnet:?")
        }

        let withoutScheme = String(trimmed.dropFirst("magnet:?".count))
        let rawQuery = withoutScheme.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? withoutScheme
        let rawPairs: [(name: String, rawValue: String)] = rawQuery
            .split(separator: "&", omittingEmptySubsequences: true)
            .map { part in
                let pieces = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = (String(pieces.first ?? "").removingPercentEncoding ?? String(pieces.first ?? "")).lowercased()
                let rawVal = pieces.count > 1 ? String(pieces[1]) : ""
                return (key, rawVal)
            }

        var infoHash: String?
        var displayName: String?
        var trackers: [String] = []
        var exactLength: Int64?

        for (name, rawValue) in rawPairs {
            let decoded = rawValue.removingPercentEncoding ?? rawValue
            if name == "xt", decoded.lowercased().hasPrefix("urn:btih:") {
                let candidate = String(decoded.dropFirst("urn:btih:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if candidate.count == 40, candidate.allSatisfy({ $0.isHexDigit }) {
                    infoHash = candidate.lowercased()
                } else if candidate.count == 32, let decodedHex = decodeBase32ToHex(candidate) {
                    infoHash = decodedHex
                }
            } else if name == "dn", !rawValue.isEmpty {
                let plusSpaced = rawValue.replacingOccurrences(of: "+", with: " ")
                let decodedName = plusSpaced.removingPercentEncoding ?? plusSpaced
                if !decodedName.isEmpty {
                    displayName = decodedName
                }
            } else if name == "tr", !decoded.isEmpty, !trackers.contains(decoded) {
                trackers.append(decoded)
            } else if name == "xl", let size = Int64(decoded), size > 0 {
                exactLength = size
            }
        }

        guard let validHash = infoHash else {
            throw TorrentToolError.invalidMagnet("Empreinte BTIH (SHA-1 hex ou Base32) introuvable dans le lien.")
        }

        return ParsedMagnet(
            infoHash: validHash,
            displayName: displayName,
            trackers: trackers,
            exactLength: exactLength,
            normalizedURI: buildMagnetURI(hash: validHash, displayName: displayName, trackers: trackers)
        )
    }

    static func extractRawInfoHashIfPresent(from input: String) -> String? {
        let clean = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.count == 40, clean.allSatisfy({ $0.isHexDigit }) {
            return clean.lowercased()
        }
        if clean.count == 32, let hex = decodeBase32ToHex(clean) {
            return hex
        }
        return nil
    }

    private static let magnetQueryValueAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    static func buildMagnetURI(hash: String, displayName: String? = nil, trackers: [String] = []) -> String {
        var parts = ["magnet:?xt=urn:btih:\(hash.lowercased())"]
        if let dn = displayName, !dn.isEmpty,
           let encoded = dn.addingPercentEncoding(withAllowedCharacters: magnetQueryValueAllowed) {
            parts.append("dn=\(encoded)")
        }
        var seenTrackers: Set<String> = []
        for tr in trackers {
            let clean = tr.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, seenTrackers.insert(clean).inserted else { continue }
            if let encoded = clean.addingPercentEncoding(withAllowedCharacters: magnetQueryValueAllowed) {
                parts.append("tr=\(encoded)")
            }
            if seenTrackers.count >= 20 { break }
        }
        return parts.joined(separator: "&")
    }

    // MARK: - Parseur de listes de médias / jeux (.txt, .json, .m3u, .dat, .html, .csv)

    static func parseMediaList(data: Data, fileName: String) throws -> TorrentSourceManifest {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw TorrentToolError.invalidListFormat("Encodage texte non lisible.")
        }
        return try parseMediaList(text: text, title: (fileName as NSString).deletingPathExtension, fileExtension: (fileName as NSString).pathExtension.lowercased())
    }

    static func parseMediaList(text: String, title: String = "Liste importée", fileExtension: String = "") throws -> TorrentSourceManifest {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TorrentToolError.emptyInput
        }

        var entries: [TorrentFileEntry] = []

        if trimmed.hasPrefix("[") || trimmed.hasPrefix("{") || fileExtension == "json" {
            entries = parseJSONList(text: trimmed)
        } else if trimmed.lowercased().contains("<datafile") || trimmed.lowercased().contains("<game ") || fileExtension == "dat" {
            entries = parseXMLDatList(text: trimmed)
        } else if trimmed.lowercased().contains("<a href=") || fileExtension == "html" || fileExtension == "htm" {
            entries = parseHTMLDirectoryList(text: trimmed)
        } else if trimmed.uppercased().contains("#EXTM3U") || fileExtension == "m3u" || fileExtension == "m3u8" {
            entries = parseM3UList(text: trimmed)
        } else {
            entries = parsePlainOrCSVList(text: trimmed)
        }

        guard !entries.isEmpty else {
            throw TorrentToolError.invalidListFormat("Aucun film, jeu vidéo ou fichier exploitable n'a été détecté dans ce contenu.")
        }

        let tree = buildFolderTree(from: entries)
        let totalBytes = entries.reduce(0) { $0 + max(0, $1.sizeBytes) }

        return TorrentSourceManifest(
            id: UUID(),
            title: title.isEmpty ? "Catalogue importé" : title,
            kind: .mediaListFile,
            infoHash: nil,
            magnetURI: nil,
            rawTorrentData: nil,
            trackers: [],
            files: entries,
            rootFolders: tree.folders,
            rootFiles: tree.rootFiles,
            totalBytes: totalBytes,
            debridProvider: nil,
            debridTorrentID: nil,
            debridStatus: nil,
            createdAt: Date(),
            notes: "\(entries.count) éléments détectés"
        )
    }

    // MARK: - Sous-parseurs de listes

    private static func parseJSONList(text: String) -> [TorrentFileEntry] {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        var rawObjects: [Any] = []
        if let arr = json as? [Any] {
            rawObjects = arr
        } else if let dict = json as? [String: Any] {
            for key in ["items", "files", "entries", "games", "movies", "media", "data", "results", "links"] {
                if let nested = dict[key] as? [Any] {
                    rawObjects = nested
                    break
                }
            }
            if rawObjects.isEmpty {
                rawObjects = [dict]
            }
        }

        var entries: [TorrentFileEntry] = []
        for (idx, item) in rawObjects.enumerated() {
            if let str = item as? String {
                if let built = entryFromStringLine(str, index: idx + 1) {
                    entries.append(built)
                }
            } else if let obj = item as? [String: Any] {
                if let isDir = obj["IsDir"] as? Bool, isDir { continue }
                let rawURL = (obj["url"] as? String)
                    ?? (obj["link"] as? String)
                    ?? (obj["href"] as? String)
                    ?? (obj["download_url"] as? String)
                    ?? (obj["magnet"] as? String)
                let rawPath = (obj["path"] as? String)
                    ?? (obj["Path"] as? String)
                    ?? (obj["filename"] as? String)
                    ?? (obj["name"] as? String)
                    ?? (obj["Name"] as? String)
                    ?? (obj["title"] as? String)
                    ?? rawURL
                    ?? ""
                let cleanPath = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanPath.isEmpty else { continue }

                let sizeVal: Int64
                if let i = obj["size"] as? Int64 { sizeVal = i }
                else if let i = obj["Size"] as? Int64 { sizeVal = i }
                else if let n = obj["size"] as? NSNumber { sizeVal = n.int64Value }
                else if let n = obj["Size"] as? NSNumber { sizeVal = n.int64Value }
                else if let s = obj["size"] as? String { sizeVal = parseHumanSize(s) }
                else { sizeVal = 0 }

                let catHint = (obj["category"] as? String ?? obj["type"] as? String ?? "").lowercased()
                let explicitCat: MediaCategory?
                if catHint.contains("game") || catHint.contains("jeu") || catHint.contains("rom") { explicitCat = .game }
                else if catHint.contains("movie") || catHint.contains("film") { explicitCat = .movie }
                else if catHint.contains("series") || catHint.contains("serie") || catHint.contains("tv") { explicitCat = .series }
                else { explicitCat = nil }

                entries.append(
                    makeEntry(
                        idPrefix: "json",
                        index: idx + 1,
                        path: cleanPath,
                        sizeBytes: max(0, sizeVal),
                        directURL: rawURL,
                        explicitCategory: explicitCat
                    )
                )
            }
        }
        return entries
    }

    private static func parseXMLDatList(text: String) -> [TorrentFileEntry] {
        // Parse rapide des balises <game name="..."><rom name="..." size="..."/>
        var entries: [TorrentFileEntry] = []
        let lines = text.components(separatedBy: .newlines)
        var currentGameFolder = ""
        var counter = 0

        for line in lines {
            if let g = firstRegexGroup(pattern: #"<game[^>]+name="([^"]+)""#, in: line) {
                currentGameFolder = decodeXMLEntities(g)
            }
            if let romName = firstRegexGroup(pattern: #"<rom[^>]+name="([^"]+)""#, in: line) {
                counter += 1
                let cleanRom = decodeXMLEntities(romName)
                let sizeStr = firstRegexGroup(pattern: #"size="(\d+)""#, in: line) ?? "0"
                let size = Int64(sizeStr) ?? 0
                let fullPath = currentGameFolder.isEmpty ? cleanRom : "\(currentGameFolder)/\(cleanRom)"
                entries.append(
                    makeEntry(
                        idPrefix: "dat",
                        index: counter,
                        path: fullPath,
                        sizeBytes: size,
                        directURL: nil,
                        explicitCategory: .game
                    )
                )
            }
        }
        return entries
    }

    private static func parseHTMLDirectoryList(text: String) -> [TorrentFileEntry] {
        guard let regex = try? NSRegularExpression(pattern: #"<a\s+[^>]*href="([^"]+)"[^>]*>(.*?)</a>"#, options: [.caseInsensitive]) else {
            return []
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var entries: [TorrentFileEntry] = []

        for (idx, m) in matches.enumerated() {
            guard m.numberOfRanges >= 3 else { continue }
            let href = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            let label = ns.substring(with: m.range(at: 2))
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if href == "../" || href == "/" || href.hasPrefix("?") || href.hasPrefix("#") || href.hasSuffix("/") {
                continue
            }
            let decoded = href.removingPercentEncoding ?? label
            let displayPath = decoded.split(separator: "/").last.map(String.init) ?? label
            guard !displayPath.isEmpty else { continue }

            let directURL = href.lowercased().hasPrefix("http") || href.lowercased().hasPrefix("magnet:") ? href : nil
            entries.append(
                makeEntry(
                    idPrefix: "html",
                    index: idx + 1,
                    path: displayPath,
                    sizeBytes: 0,
                    directURL: directURL,
                    explicitCategory: nil
                )
            )
        }
        return entries
    }

    private static func parseM3UList(text: String) -> [TorrentFileEntry] {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var entries: [TorrentFileEntry] = []
        var pendingTitle: String?

        for line in lines where !line.isEmpty {
            if line.hasPrefix("#EXTINF:") {
                if let comma = line.lastIndex(of: ",") {
                    pendingTitle = String(line[line.index(after: comma)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else if line.hasPrefix("#") {
                continue
            } else {
                let idx = entries.count + 1
                let urlPath = URL(string: line)?.lastPathComponent ?? ""
                let title = (pendingTitle?.isEmpty == false ? pendingTitle! : (urlPath.isEmpty ? "Média \(idx)" : urlPath))
                pendingTitle = nil
                entries.append(
                    makeEntry(
                        idPrefix: "m3u",
                        index: idx,
                        path: title,
                        sizeBytes: 0,
                        directURL: line,
                        explicitCategory: nil
                    )
                )
            }
        }
        return entries
    }

    private static func parsePlainOrCSVList(text: String) -> [TorrentFileEntry] {
        let lines = text.components(separatedBy: .newlines)
        var entries: [TorrentFileEntry] = []
        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix("//") else { continue }
            if let built = entryFromStringLine(trimmed, index: entries.count + 1) {
                entries.append(built)
            }
        }
        return entries
    }

    private static func entryFromStringLine(_ line: String, index: Int) -> TorrentFileEntry? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Support séparateurs '|', ';' ou tabulation: chemin_ou_nom | taille | url
        let separator: Character?
        if trimmed.contains(" | ") || trimmed.contains("|") { separator = "|" }
        else if trimmed.contains("\t") { separator = "\t" }
        else if trimmed.contains(";") && !trimmed.lowercased().hasPrefix("magnet:") { separator = ";" }
        else { separator = nil }

        if let sep = separator {
            let cols = trimmed.split(separator: sep).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            var foundURL: String?
            var foundSize: Int64 = 0
            var foundPath: String?
            for col in cols where !col.isEmpty {
                let lower = col.lowercased()
                if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("magnet:?") {
                    foundURL = col
                } else if parseHumanSize(col) > 0 && foundSize == 0 {
                    foundSize = parseHumanSize(col)
                } else if foundPath == nil {
                    foundPath = col
                }
            }
            if let url = foundURL, foundPath == nil {
                foundPath = URL(string: url)?.lastPathComponent.removingPercentEncoding ?? "Fichier_\(index)"
            }
            guard let path = foundPath, !path.isEmpty else { return nil }
            return makeEntry(idPrefix: "line", index: index, path: path, sizeBytes: foundSize, directURL: foundURL, explicitCategory: nil)
        }

        // Ligne simple : URL, Magnet ou nom de fichier / dossier/fichier
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            let nameFromURL = URL(string: trimmed)?.lastPathComponent.removingPercentEncoding ?? ""
            let path = nameFromURL.isEmpty ? "Lien_\(index)" : nameFromURL
            return makeEntry(idPrefix: "url", index: index, path: path, sizeBytes: 0, directURL: trimmed, explicitCategory: nil)
        } else if lower.hasPrefix("magnet:?") {
            let parsed = try? parseMagnetURI(trimmed)
            let shortHash = parsed.map { String($0.infoHash.prefix(8)) } ?? "\(index)"
            let title = parsed?.displayName ?? "Magnet_\(shortHash)"
            return makeEntry(idPrefix: "mag", index: index, path: title, sizeBytes: parsed?.exactLength ?? 0, directURL: trimmed, explicitCategory: nil)
        } else {
            return makeEntry(idPrefix: "txt", index: index, path: trimmed, sizeBytes: 0, directURL: nil, explicitCategory: nil)
        }
    }

    static func makeEntry(
        idPrefix: String,
        index: Int,
        path: String,
        sizeBytes: Int64,
        directURL: String?,
        explicitCategory: MediaCategory?
    ) -> TorrentFileEntry {
        let normalized = path
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let components = normalized.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let name = components.last ?? normalized
        let folderPath = components.count > 1 ? components.dropLast().joined(separator: "/") : ""
        let ext = (name as NSString).pathExtension.lowercased()
        let parsed = MediaCatalogGrouper.parseReleaseMetadata(path: normalized, fileExtension: ext, explicitCategory: explicitCategory)

        return TorrentFileEntry(
            id: "\(idPrefix)-\(index)-\(abs(normalized.hashValue))",
            fileIndex: index,
            path: normalized,
            name: name,
            folderPath: folderPath,
            pathComponents: components.isEmpty ? [name] : components,
            sizeBytes: max(0, sizeBytes),
            fileExtension: ext,
            debridTorrentID: nil,
            debridFileID: nil,
            directURL: directURL,
            parsed: parsed
        )
    }

    // MARK: - Constructeur d'arborescence dossiers / fichiers

    static func buildFolderTree(from entries: [TorrentFileEntry]) -> (folders: [TorrentFolderNode], rootFiles: [TorrentFileEntry]) {
        final class MutableNode {
            let name: String
            let fullPath: String
            var children: [String: MutableNode] = [:]
            var files: [TorrentFileEntry] = []

            init(name: String, fullPath: String) {
                self.name = name
                self.fullPath = fullPath
            }

            func build() -> TorrentFolderNode {
                let builtSubs = children.values
                    .map { $0.build() }
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                let sortedFiles = files.sorted {
                    $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
                let subBytes = builtSubs.reduce(Int64(0)) { $0 + $1.totalBytes }
                let ownBytes = sortedFiles.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }
                let subCount = builtSubs.reduce(0) { $0 + $1.totalFileCount }
                return TorrentFolderNode(
                    id: fullPath,
                    name: name,
                    fullPath: fullPath,
                    subfolders: builtSubs,
                    files: sortedFiles,
                    totalBytes: subBytes + ownBytes,
                    totalFileCount: subCount + sortedFiles.count
                )
            }
        }

        let root = MutableNode(name: "", fullPath: "")
        for entry in entries {
            let comps = entry.pathComponents
            if comps.count <= 1 {
                root.files.append(entry)
            } else {
                var current = root
                var accumPath = ""
                for folder in comps.dropLast() {
                    accumPath = accumPath.isEmpty ? folder : "\(accumPath)/\(folder)"
                    if let existing = current.children[folder] {
                        current = existing
                    } else {
                        let created = MutableNode(name: folder, fullPath: accumPath)
                        current.children[folder] = created
                        current = created
                    }
                }
                current.files.append(entry)
            }
        }

        let builtRoot = root.build()
        return (builtRoot.subfolders, builtRoot.files)
    }

    // MARK: - Décodeur Bencode bas niveau

    private static func decodeValue(bytes: [UInt8], cursor: inout Int, depth: Int) throws -> BencodeNode {
        guard depth < 32 else {
            throw TorrentToolError.invalidTorrentFormat("Profondeur Bencode excessive.")
        }
        guard cursor < bytes.count else {
            throw TorrentToolError.invalidTorrentFormat("Fin inattendue du flux torrent.")
        }

        let token = bytes[cursor]
        switch token {
        case UInt8(ascii: "i"):
            cursor += 1
            let start = cursor
            while cursor < bytes.count && bytes[cursor] != UInt8(ascii: "e") {
                cursor += 1
            }
            guard cursor < bytes.count,
                  let text = String(bytes: bytes[start..<cursor], encoding: .ascii),
                  let number = Int64(text) else {
                throw TorrentToolError.invalidTorrentFormat("Entier Bencode invalide.")
            }
            cursor += 1
            return .integer(number)

        case UInt8(ascii: "l"):
            cursor += 1
            var items: [BencodeNode] = []
            while cursor < bytes.count && bytes[cursor] != UInt8(ascii: "e") {
                items.append(try decodeValue(bytes: bytes, cursor: &cursor, depth: depth + 1))
            }
            guard cursor < bytes.count else {
                throw TorrentToolError.invalidTorrentFormat("Liste Bencode non fermée.")
            }
            cursor += 1
            return .list(items)

        case UInt8(ascii: "d"):
            let rawStart = cursor
            cursor += 1
            var pairs: [(key: [UInt8], value: BencodeNode)] = []
            while cursor < bytes.count && bytes[cursor] != UInt8(ascii: "e") {
                let keyVal = try decodeValue(bytes: bytes, cursor: &cursor, depth: depth + 1)
                guard case .bytes(let keyBytes) = keyVal else {
                    throw TorrentToolError.invalidTorrentFormat("Clé de dictionnaire Bencode non textuelle.")
                }
                let val = try decodeValue(bytes: bytes, cursor: &cursor, depth: depth + 1)
                pairs.append((key: keyBytes, value: val))
            }
            guard cursor < bytes.count else {
                throw TorrentToolError.invalidTorrentFormat("Dictionnaire Bencode non fermé.")
            }
            cursor += 1
            return .dictionary(pairs, rawStart: rawStart, rawEnd: cursor)

        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            let lenStart = cursor
            while cursor < bytes.count && bytes[cursor] != UInt8(ascii: ":") {
                cursor += 1
            }
            guard cursor < bytes.count,
                  let lenText = String(bytes: bytes[lenStart..<cursor], encoding: .ascii),
                  let length = Int(lenText),
                  length >= 0 else {
                throw TorrentToolError.invalidTorrentFormat("Longueur de chaîne Bencode invalide.")
            }
            cursor += 1
            guard length <= bytes.count - cursor else {
                throw TorrentToolError.invalidTorrentFormat("Chaîne Bencode tronquée.")
            }
            let slice = Array(bytes[cursor..<(cursor + length)])
            cursor += length
            return .bytes(slice)

        default:
            throw TorrentToolError.invalidTorrentFormat("Jeton Bencode inattendu (0x\(String(format: "%02x", token))).")
        }
    }

    // MARK: - Utilitaires crypto / taille / encodage

    static func sha1Bytes(of bytes: ArraySlice<UInt8>) -> [UInt8] {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        bytes.withUnsafeBufferPointer { ptr in
            _ = CC_SHA1(ptr.baseAddress, CC_LONG(ptr.count), &digest)
        }
        return digest
    }

    static func hexTo20Bytes(_ hex: String) -> [UInt8]? {
        let chars = Array(hex.trimmingCharacters(in: .whitespacesAndNewlines))
        guard chars.count == 40 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(20)
        for i in stride(from: 0, to: 40, by: 2) {
            let pair = String(chars[i...i + 1])
            guard let b = UInt8(pair, radix: 16) else { return nil }
            out.append(b)
        }
        return out
    }

    private static func sha1Hex(of bytes: ArraySlice<UInt8>) -> String {
        sha1Bytes(of: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func decodeBase32ToHex(_ base32: String) -> String? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var map: [Character: UInt8] = [:]
        for (i, c) in alphabet.enumerated() { map[c] = UInt8(i) }

        var buffer = 0
        var bitsLeft = 0
        var output: [UInt8] = []

        for char in base32.uppercased() {
            if char == "=" { break }
            guard let val = map[char] else { return nil }
            buffer = (buffer << 5) | Int(val)
            bitsLeft += 5
            if bitsLeft >= 8 {
                bitsLeft -= 8
                output.append(UInt8((buffer >> bitsLeft) & 0xFF))
            }
        }
        guard output.count == 20 else { return nil }
        return output.map { String(format: "%02x", $0) }.joined()
    }

    private static func parseHumanSize(_ raw: String) -> Int64 {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            .replacingOccurrences(of: ",", with: ".")
        if let exact = Int64(s) { return exact }
        guard let numStr = firstRegexGroup(pattern: #"^(\d+(?:\.\d+)?)"#, in: s),
              let val = Double(numStr) else {
            return 0
        }
        if s.contains("TB") || s.contains("TO") || s.hasSuffix("T") {
            return Int64(val * 1_099_511_627_776)
        }
        if s.contains("GB") || s.contains("GO") || s.hasSuffix("G") {
            return Int64(val * 1_073_741_824)
        }
        if s.contains("MB") || s.contains("MO") || s.hasSuffix("M") {
            return Int64(val * 1_048_576)
        }
        if s.contains("KB") || s.contains("KO") || s.hasSuffix("K") {
            return Int64(val * 1_024)
        }
        return 0
    }

    private static func firstRegexGroup(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges > 1 else {
            return nil
        }
        return ns.substring(with: m.range(at: 1))
    }

    private static func decodeXMLEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}
