import Foundation

/// Analyse les noms de fichiers/chemins (jeux vidéo, films, séries) et fusionne automatiquement les différentes versions.
enum MediaCatalogGrouper {

    private static let gameExtensions: Set<String> = [
        "cia", "3ds", "3dsx", "nds", "dsi", "gba", "gbc", "gb",
        "nsp", "xci", "nsz", "xcz", "nro",
        "rvz", "wbfs", "wad", "gcm", "ciso", "nkit",
        "chd", "pbp", "pkg", "vpk", "cso",
        "nes", "sfc", "smc", "n64", "z64", "v64", "pce", "sms", "md", "gen", "rom",
        "exe", "msi", "dmg", "appimage", "xiso"
    ]

    private static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "avi", "wmv", "ts", "m2ts", "mts", "webm", "flv", "vob", "mpg", "mpeg"
    ]

    private static let archiveOrDiscExtensions: Set<String> = [
        "iso", "bin", "cue", "img", "mdf", "mds", "zip", "7z", "rar", "tar", "gz", "part"
    ]

    private static let sceneNoiseTokens: Set<String> = [
        "1080p", "2160p", "720p", "480p", "4k", "uhd", "fhd", "hd", "sd",
        "hdr", "hdr10", "hdr10+", "dv", "dovi", "dolby", "vision", "sdr", "10bit", "8bit",
        "bluray", "blu-ray", "bdrip", "brrip", "remux", "web", "web-dl", "webdl", "webrip",
        "hdtv", "dvdrip", "dvd", "cam", "ts", "hdrip", "amzn", "nf", "dsnp", "atvp",
        "x264", "h264", "avc", "x265", "h265", "hevc", "av1", "xvid", "divx", "mpeg2",
        "aac", "ac3", "eac3", "ddp", "ddp5", "dd5", "dts", "dts-hd", "truehd", "atmos", "flac", "mp3",
        "truefrench", "french", "vff", "vfq", "vf2", "vf", "multi", "vostfr", "subfrench",
        "fastsub", "eng", "english", "jpn", "vo", "voa", "proper", "repack", "internal",
        "extended", "uncut", "unrated", "remastered", "imax", "hybrid", "limited", "complete",
        "decrypted", "encrypted", "trimmed", "untrimmed", "nkit", "scrubbed", "clean",
        "fitgirl", "dodi", "elamigos", "codex", "skidrow", "rune", "tenoke", "gog", "flt", "razor1911",
        "update", "patch", "dlc", "hotfix", "goty", "deluxe", "ultimate", "definitive"
    ]

    // MARK: - API publique

    static func parseReleaseMetadata(
        path: String,
        fileExtension rawExtension: String? = nil,
        explicitCategory: MediaCategory? = nil
    ) -> ParsedReleaseMetadata {
        let components = path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        let fileName = components.last ?? path
        let ext: String
        if let rawExtension = rawExtension, !rawExtension.isEmpty {
            ext = rawExtension.lowercased()
        } else {
            ext = (fileName as NSString).pathExtension.lowercased()
        }

        let fullLowerPath = path.lowercased()
        let lowerFileName = fileName.lowercased()

        let seasonEpisode = extractFirstRegex(
            pattern: "(?i)\\b(S\\d{1,2}E\\d{1,3}|S\\d{1,2}|(?:Saison|Season)\\s*\\d{1,2})\\b",
            in: fileName
        )?.uppercased()

        let category = detectCategory(
            explicitCategory: explicitCategory,
            fullLowerPath: fullLowerPath,
            lowerFileName: lowerFileName,
            ext: ext,
            seasonEpisode: seasonEpisode
        )

        let region = detectRegion(in: path)
        let languages = detectLanguages(in: path)
        let resolution = detectResolution(in: lowerFileName)
        let qualityCodec = detectQualityOrCodec(in: fileName, ext: ext)
        let revision = detectRevisionOrEdition(in: fileName)
        let platform = detectPlatform(in: fullLowerPath, ext: ext, category: category)

        var stem = (fileName as NSString).deletingPathExtension
        if stem.isEmpty { stem = fileName }

        let year = extractYear(in: stem, category: category)
        let cleaned = cleanDisplayTitle(from: stem, seasonEpisode: seasonEpisode, year: year, category: category)
        let mergeKey = buildMergeKey(from: cleaned, seasonEpisode: seasonEpisode)

        return ParsedReleaseMetadata(
            normalizedTitle: cleaned.isEmpty ? stem : cleaned,
            mergeKey: mergeKey.isEmpty ? stem.lowercased() : mergeKey,
            mediaCategory: category,
            year: year,
            seasonEpisode: seasonEpisode,
            platformOrSystem: platform,
            region: region,
            languages: languages,
            resolution: resolution,
            qualityOrCodec: qualityCodec,
            revisionOrEdition: revision,
            fileFormat: ext.isEmpty ? "BIN" : ext.uppercased()
        )
    }

    static func groupAndMerge(entries: [TorrentFileEntry]) -> [CatalogMediaGroup] {
        let relevant = entries.filter { !$0.isJunkOrAuxiliary }
        let source = relevant.isEmpty ? entries : relevant

        // 1. Premier regroupement par (categorie + base mergeKey)
        var rawBuckets: [String: [TorrentFileEntry]] = [:]
        for entry in source {
            let bucketKey = "\(entry.parsed.mediaCategory.rawValue)|\(entry.parsed.mergeKey)"
            rawBuckets[bucketKey, default: []].append(entry)
        }

        // 2. Sous-découpage intelligent si deux années distinctes réelles coexistent (ex: Dune 1984 vs Dune 2021)
        var finalizedBuckets: [(key: String, entries: [TorrentFileEntry])] = []
        for (bucketKey, bucketEntries) in rawBuckets {
            let distinctYears = Set(bucketEntries.compactMap { $0.parsed.year })
            if distinctYears.count > 1 && bucketEntries.first?.parsed.mediaCategory != .game {
                let byYear = Dictionary(grouping: bucketEntries) { entry in
                    entry.parsed.year ?? "no-year"
                }
                for (yearTag, groupEntries) in byYear {
                    finalizedBuckets.append((key: "\(bucketKey)|\(yearTag)", entries: groupEntries))
                }
            } else {
                finalizedBuckets.append((key: bucketKey, entries: bucketEntries))
            }
        }

        // 3. Construction des groupes et tri des versions
        let groups: [CatalogMediaGroup] = finalizedBuckets.map { bucket in
            let options = bucket.entries.map { buildVersionOption(for: $0) }
                .sorted { lhs, rhs in
                    if lhs.qualityScore != rhs.qualityScore {
                        return lhs.qualityScore > rhs.qualityScore
                    }
                    if lhs.entry.sizeBytes != rhs.entry.sizeBytes {
                        return lhs.entry.sizeBytes > rhs.entry.sizeBytes
                    }
                    return lhs.entry.name.localizedCaseInsensitiveCompare(rhs.entry.name) == .orderedAscending
                }

            let representative = options.first?.entry ?? bucket.entries[0]
            let bestTitle = chooseBestDisplayTitle(from: bucket.entries)
            let commonYear = bucket.entries.compactMap { $0.parsed.year }.first
            let platformHint = bucket.entries.compactMap { $0.parsed.platformOrSystem }.first

            let fullTitle: String
            if let ep = representative.parsed.seasonEpisode,
               !bestTitle.localizedCaseInsensitiveContains(ep) {
                fullTitle = "\(bestTitle) · \(ep)"
            } else {
                fullTitle = bestTitle
            }

            return CatalogMediaGroup(
                id: bucket.key,
                displayTitle: fullTitle,
                category: representative.parsed.mediaCategory,
                year: commonYear,
                platformHint: platformHint,
                versions: options,
                metadata: nil
            )
        }

        return groups.sorted { lhs, rhs in
            if lhs.versions.count != rhs.versions.count {
                return lhs.versions.count > rhs.versions.count
            }
            return lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle) == .orderedAscending
        }
    }

    // MARK: - Construction d'une option de version

    static func buildVersionOption(for entry: TorrentFileEntry) -> MediaVersionOption {
        let p = entry.parsed
        var badges: [MediaVersionBadge] = []

        if let region = p.region, !region.isEmpty {
            badges.append(MediaVersionBadge(id: "reg-\(region)", text: region, tone: .region))
        }
        if !p.languages.isEmpty {
            let langText = p.languages.prefix(3).joined(separator: "/")
            badges.append(MediaVersionBadge(id: "lang-\(langText)", text: langText, tone: .language))
        }
        if let res = p.resolution, !res.isEmpty {
            badges.append(MediaVersionBadge(id: "res-\(res)", text: res, tone: .resolution))
        }
        if let platform = p.platformOrSystem, !platform.isEmpty, p.mediaCategory == .game {
            badges.append(MediaVersionBadge(id: "sys-\(platform)", text: platform, tone: .system))
        }
        if !p.fileFormat.isEmpty {
            badges.append(MediaVersionBadge(id: "fmt-\(p.fileFormat)", text: p.fileFormat, tone: .format))
        }
        if let codec = p.qualityOrCodec, !codec.isEmpty, codec.caseInsensitiveCompare(p.fileFormat) != .orderedSame {
            badges.append(MediaVersionBadge(id: "cdc-\(codec)", text: codec, tone: .format))
        }
        if let rev = p.revisionOrEdition, !rev.isEmpty {
            badges.append(MediaVersionBadge(id: "rev-\(rev)", text: rev, tone: .edition))
        }

        let score = computeQualityScore(for: p, sizeBytes: entry.sizeBytes)

        return MediaVersionOption(
            id: entry.id,
            entry: entry,
            versionTitle: p.versionHeadline,
            badges: badges,
            qualityScore: score
        )
    }

    // MARK: - Détection heuristique

    private static func detectCategory(
        explicitCategory: MediaCategory?,
        fullLowerPath: String,
        lowerFileName: String,
        ext: String,
        seasonEpisode: String?
    ) -> MediaCategory {
        if let explicitCategory = explicitCategory, explicitCategory != .other {
            return explicitCategory
        }

        if gameExtensions.contains(ext) {
            return .game
        }

        if seasonEpisode != nil {
            if videoExtensions.contains(ext) || archiveOrDiscExtensions.contains(ext) {
                return .series
            }
        }

        if videoExtensions.contains(ext) {
            return .movie
        }

        // Indices forts de jeux sur des archives/ISO (.zip, .7z, .rar, .iso)
        let gameKeywords = [
            "(europe)", "(usa)", "(japan)", "(world)", "(france)", "(en,fr", "(fr,en",
            "(rev ", "(decrypted)", "[!]", "nintendo", "switch", "3ds", "gamecube", "wii",
            "playstation", "ps1", "ps2", "ps3", "psp", "vita", "xbox", "gba", "nds",
            "roms", "jeux", "games", "fitgirl", "dodi", "codex", "gog", "repack"
        ]
        if gameKeywords.contains(where: { fullLowerPath.contains($0) }) {
            return .game
        }

        let seriesKeywords = ["saison", "season", "/series/", "/séries/", "/tv/", "complete.s0"]
        if seriesKeywords.contains(where: { fullLowerPath.contains($0) }) {
            return .series
        }

        let movieKeywords = [
            "1080p", "2160p", "720p", "4k", "bluray", "bdrip", "web-dl", "webrip",
            "truefrench", "vostfr", "multi", "x264", "x265", "hevc", "/films/", "/movies/"
        ]
        if movieKeywords.contains(where: { fullLowerPath.contains($0) }) || archiveOrDiscExtensions.contains(ext) && lowerFileName.contains("dvd") {
            return .movie
        }

        return .other
    }

    private static func detectRegion(in text: String) -> String? {
        let lower = text.lowercased()
        let checks: [(pattern: String, label: String)] = [
            ("europe|eur\\)|\\[eu\\]|pal", "Europe"),
            ("france|fra\\)|\\[fr\\]", "France"),
            ("usa|ntsc-u|\\[us\\]", "USA"),
            ("japan|jpn\\)|ntsc-j|\\[jp\\]", "Japon"),
            ("world|global", "Monde"),
            ("germany|\\(de\\)", "Allemagne"),
            ("spain|\\(es\\)", "Espagne"),
            ("italy|\\(it\\)", "Italie")
        ]
        for item in checks {
            if lower.range(of: "\\b(\(item.pattern))|\\((\(item.pattern))\\)", options: .regularExpression) != nil
                || lower.contains("(\(item.label.lowercased()))") {
                return item.label
            }
        }
        return nil
    }

    private static func detectLanguages(in text: String) -> [String] {
        var langs: [String] = []
        let upper = text.uppercased()

        let map: [(token: String, label: String)] = [
            ("TRUEFRENCH", "TRUEFRENCH"),
            ("VFF", "VFF"),
            ("VFQ", "VFQ"),
            ("VOSTFR", "VOSTFR"),
            ("MULTI", "MULTI"),
            ("FRENCH", "FR")
        ]
        for item in map where upper.contains(item.token) {
            if !langs.contains(item.label) { langs.append(item.label) }
        }

        // Liste explicite type (En,Fr,De,Es,It)
        if let parenMatch = extractFirstRegex(
            pattern: "\\(([A-Za-z]{2}(?:,[A-Za-z]{2})+)\\)",
            in: text
        ) {
            let codes = parenMatch
                .trimmingCharacters(in: CharacterSet(charactersIn: "()"))
                .split(separator: ",")
                .map { $0.uppercased() }
            for c in codes where !langs.contains(c) {
                langs.append(c)
            }
        } else {
            if extractFirstRegex(pattern: "\\b(FR|FRA)\\b", in: upper) != nil && !langs.contains("FR") && !langs.contains("TRUEFRENCH") {
                langs.append("FR")
            }
            if extractFirstRegex(pattern: "\\b(EN|ENG)\\b", in: upper) != nil && !langs.contains("EN") {
                langs.append("EN")
            }
        }
        return langs
    }

    private static func detectResolution(in lowerName: String) -> String? {
        if lowerName.contains("2160p") || lowerName.contains("4k") || lowerName.contains("uhd") {
            return "4K 2160p"
        }
        if lowerName.contains("1080p") || lowerName.contains("1080i") {
            return "1080p"
        }
        if lowerName.contains("720p") {
            return "720p"
        }
        if lowerName.contains("480p") || lowerName.contains("576p") {
            return "SD"
        }
        return nil
    }

    private static func detectQualityOrCodec(in fileName: String, ext: String) -> String? {
        let lower = fileName.lowercased()
        var parts: [String] = []
        if lower.contains("remux") { parts.append("REMUX") }
        else if lower.contains("bluray") || lower.contains("blu-ray") { parts.append("BluRay") }
        else if lower.contains("web-dl") || lower.contains("webdl") { parts.append("WEB-DL") }
        else if lower.contains("webrip") { parts.append("WEBRip") }

        if lower.contains("x265") || lower.contains("h265") || lower.contains("hevc") {
            parts.append("HEVC")
        } else if lower.contains("x264") || lower.contains("h264") {
            parts.append("x264")
        } else if lower.contains("av1") {
            parts.append("AV1")
        }

        if lower.contains("hdr10+") { parts.append("HDR10+") }
        else if lower.contains("hdr") { parts.append("HDR") }
        if lower.contains("dovi") || lower.contains("dolby.vision") || lower.contains("dolby vision") {
            parts.append("DV")
        }
        if lower.contains("decrypted") { parts.append("Decrypted") }

        if parts.isEmpty {
            return ext.isEmpty ? nil : ext.uppercased()
        }
        return parts.joined(separator: " ")
    }

    private static func detectRevisionOrEdition(in fileName: String) -> String? {
        if let rev = extractFirstRegex(pattern: "(?i)(Rev\\s*\\d+|v\\d+(?:\\.\\d+)+)", in: fileName) {
            return rev
        }
        let lower = fileName.lowercased()
        let editions: [(String, String)] = [
            ("director", "Director's Cut"),
            ("extended", "Version longue"),
            ("ultimate", "Ultimate"),
            ("definitive", "Definitive"),
            ("goty", "GOTY"),
            ("deluxe", "Deluxe"),
            ("remastered", "Remastered"),
            ("update", "Mise à jour"),
            ("dlc", "DLC"),
            ("proper", "PROPER"),
            ("repack", "Repack")
        ]
        for (token, label) in editions where lower.contains(token) {
            return label
        }
        return nil
    }

    private static func detectPlatform(in fullLowerPath: String, ext: String, category: MediaCategory) -> String? {
        guard category == .game else { return nil }
        switch ext {
        case "cia", "3ds", "3dsx": return "Nintendo 3DS"
        case "nsp", "xci", "nsz", "xcz", "nro": return "Nintendo Switch"
        case "nds", "dsi": return "Nintendo DS"
        case "gba": return "Game Boy Advance"
        case "gbc", "gb": return "Game Boy"
        case "rvz", "gcm", "nkit": return "GameCube / Wii"
        case "wbfs", "wad": return "Nintendo Wii"
        case "nes": return "NES"
        case "sfc", "smc": return "Super Nintendo"
        case "n64", "z64", "v64": return "Nintendo 64"
        case "pbp", "cso": return "PSP"
        case "vpk": return "PS Vita"
        case "pkg": return "PlayStation"
        case "chd":
            if fullLowerPath.contains("ps2") { return "PlayStation 2" }
            if fullLowerPath.contains("dreamcast") { return "Dreamcast" }
            if fullLowerPath.contains("ps1") || fullLowerPath.contains("psx") { return "PlayStation" }
            return "Disque CHD"
        case "exe", "msi": return "PC Windows"
        case "dmg": return "macOS"
        default:
            if fullLowerPath.contains("switch") { return "Nintendo Switch" }
            if fullLowerPath.contains("3ds") { return "Nintendo 3DS" }
            if fullLowerPath.contains("ps2") { return "PlayStation 2" }
            if fullLowerPath.contains("ps3") { return "PlayStation 3" }
            if fullLowerPath.contains("gamecube") { return "GameCube" }
            if fullLowerPath.contains("wii u") || fullLowerPath.contains("wiiu") { return "Wii U" }
            if fullLowerPath.contains("wii") { return "Nintendo Wii" }
            if fullLowerPath.contains("gba") { return "GBA" }
            if fullLowerPath.contains("nds") { return "Nintendo DS" }
            if fullLowerPath.contains("psp") { return "PSP" }
            if fullLowerPath.contains("pc") || fullLowerPath.contains("repack") { return "PC" }
            return ext.uppercased()
        }
    }

    private static func extractYear(in text: String, category: MediaCategory) -> String? {
        guard category != .game || text.contains("(") else {
            return extractFirstRegex(pattern: "(19\\d{2}|20[0-3]\\d)", in: text)
        }
        return extractFirstRegex(pattern: "(?:^|[\\s.\\-_(])(19\\d{2}|20[0-3]\\d)(?:$|[\\s.\\-_)])", in: text)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "0123456789").inverted) }
    }

    private static func cleanDisplayTitle(
        from rawStem: String,
        seasonEpisode: String?,
        year: String?,
        category: MediaCategory
    ) -> String {
        var s = rawStem

        // Retire les blocs entre parenthèses/crochets typiques des ROMs & releases
        s = replacingRegex(pattern: "\\[[^\\]]*\\]", in: s, with: " ")
        s = replacingRegex(pattern: "\\{[^\\}]*\\}", in: s, with: " ")
        s = replacingRegex(pattern: "\\([^\\)]*\\)", in: s, with: " ")

        // Pour les films/séries, coupe souvent au niveau de SxxExx ou de l'année si suivie de tags scène
        if let year = year, category != .game {
            if let range = s.range(of: year) {
                let after = String(s[range.upperBound...])
                let afterTokens = after.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                if afterTokens.contains(where: { sceneNoiseTokens.contains(String($0)) }) {
                    s = String(s[..<range.lowerBound])
                } else {
                    s.removeSubrange(range)
                }
            }
        }
        if let se = seasonEpisode {
            if let range = s.range(of: se, options: .caseInsensitive) {
                s = String(s[..<range.lowerBound])
            }
        }

        // Coupe groupe scène final "-GROUP"
        s = replacingRegex(pattern: "-[A-Za-z0-9]{2,15}$", in: s, with: "")

        // Remplace points/underscores séparateurs par espaces
        s = s.replacingOccurrences(of: "_", with: " ")
        if !s.contains(" ") || s.filter({ $0 == "." }).count >= 2 {
            s = s.replacingOccurrences(of: ".", with: " ")
        }

        // Filtre les mots-clés techniques restants
        let rawWords = s.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var keptWords: [String] = []
        var hitNoise = false
        for word in rawWords {
            let normalizedWord = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if sceneNoiseTokens.contains(normalizedWord) {
                hitNoise = true
                continue
            }
            if !hitNoise {
                keptWords.append(word)
            }
        }

        let joined = (keptWords.isEmpty ? rawWords : keptWords).joined(separator: " ")
        return joined
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—:.,")))
    }

    private static func buildMergeKey(from cleanedTitle: String, seasonEpisode: String?) -> String {
        let folded = cleanedTitle
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
        let alnum = folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if let se = seasonEpisode, !se.isEmpty {
            return "\(alnum) \(se.lowercased())"
        }
        return alnum
    }

    private static func chooseBestDisplayTitle(from entries: [TorrentFileEntry]) -> String {
        let titles = entries.map { $0.parsed.normalizedTitle }
        return titles.max { a, b in
            let aScore = a.count + (a.contains(" ") ? 5 : 0)
            let bScore = b.count + (b.contains(" ") ? 5 : 0)
            return aScore < bScore
        } ?? entries[0].name
    }

    private static func computeQualityScore(for p: ParsedReleaseMetadata, sizeBytes: Int64) -> Int {
        var score = 0
        if p.languages.contains("TRUEFRENCH") { score += 45 }
        else if p.languages.contains("VFF") || p.languages.contains("FR") { score += 40 }
        else if p.languages.contains("MULTI") { score += 35 }
        else if p.languages.contains("VOSTFR") { score += 25 }

        if p.region == "Europe" || p.region == "France" { score += 35 }
        else if p.region == "USA" { score += 20 }
        else if p.region == "Monde" { score += 18 }

        if p.resolution == "4K 2160p" { score += 40 }
        else if p.resolution == "1080p" { score += 30 }
        else if p.resolution == "720p" { score += 15 }

        if ["CIA", "NSP", "RVZ", "CHD", "MKV"].contains(p.fileFormat) { score += 12 }
        if p.qualityOrCodec?.contains("Decrypted") == true { score += 15 }
        if p.revisionOrEdition?.contains("Rev") == true { score += 8 }
        if sizeBytes > 0 { score += min(10, Int(sizeBytes / 500_000_000)) }
        return score
    }

    // MARK: - Helpers Regex sûrs

    private static func extractFirstRegex(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range) else { return nil }
        let targetRange = match.numberOfRanges > 1 ? match.range(at: 1) : match.range(at: 0)
        guard let swiftRange = Range(targetRange, in: text) else { return nil }
        return String(text[swiftRange])
    }

    private static func replacingRegex(pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }
}
