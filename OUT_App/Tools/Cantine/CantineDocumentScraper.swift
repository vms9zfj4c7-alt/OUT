import Foundation
import PDFKit
import UIKit
import Vision

/// Extracteur web, Mon Bureau Numérique, PDFKit et OCR Vision pour retrouver les menus de cantine du même secteur.
enum CantineDocumentScraper {
    private static let fastSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 14
        cfg.timeoutIntervalForResource = 25
        cfg.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: cfg)
    }()

    private static let browserUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private struct PageCandidate: Sendable {
        let url: URL
        let score: Int
        let label: String
        let school: SchoolSuggestion?
        let isPrimarySchool: Bool
    }

    private struct FileCandidate: Sendable {
        let url: URL
        let score: Int
        let label: String
        let school: SchoolSuggestion?
        let isPrimarySchool: Bool
    }

    private struct PageFetchResult: Sendable {
        let document: CantineExtractedDocument?
        let subpages: [PageCandidate]
        let files: [FileCandidate]
        let detectedLoginWallURL: String?
    }

    static func discoverMenuDocuments(
        for school: SchoolSuggestion?,
        nearbySchools: [SchoolSuggestion] = [],
        areaHint: String? = nil,
        customURLString: String?,
        lastMealHint: String?,
        onProgress: @MainActor @Sendable (String) -> Void
    ) async -> [CantineExtractedDocument] {
        let outcome = await discoverMenuSources(
            for: school,
            customSchoolName: nil,
            nearbySchools: nearbySchools,
            areaHint: areaHint,
            customURLString: customURLString,
            lastMealHint: lastMealHint,
            onProgress: onProgress
        )
        return outcome.documents
    }

    /// Recherche en 2 phases : d'abord l'établissement cible (3 niveaux + prestataires + ENT), puis les établissements voisins si besoin.
    static func discoverMenuSources(
        for school: SchoolSuggestion?,
        customSchoolName: String? = nil,
        nearbySchools: [SchoolSuggestion] = [],
        areaHint: String? = nil,
        customURLString: String?,
        lastMealHint: String?,
        onProgress: @MainActor @Sendable (String) -> Void
    ) async -> CantineScrapeOutcome {
        var collectedDocs: [CantineExtractedDocument] = []
        var visitedPageURLs: Set<String> = []
        var visitedFileURLs: Set<String> = []
        var requiresENTLogin = false
        var entLoginURLString: String?

        var phase1Level1Pages: [PageCandidate] = []
        var phase1Level2Pages: [PageCandidate] = []
        var phase1Level3Pages: [PageCandidate] = []
        var phase1Files: [FileCandidate] = []

        if let rawCustom = customURLString?.trimmingCharacters(in: .whitespacesAndNewlines),
           let customURL = normalizedHTTPURL(from: rawCustom) {
            await onProgress("Analyse du lien personnalisé...")
            if looksLikeDirectFileURL(customURL) {
                phase1Files.append(FileCandidate(url: customURL, score: 320, label: customURL.lastPathComponent, school: school, isPrimarySchool: true))
            } else {
                phase1Level1Pages.append(PageCandidate(url: customURL, score: 320, label: "Lien personnalisé", school: school, isPrimarySchool: true))
            }
        }

        let isDirectSchoolSelected = school != nil && !(school?.isSectorSearchAnchor ?? false)
        if isDirectSchoolSelected, let school, let siteURL = school.normalizedWebsiteURL {
            phase1Level1Pages.append(PageCandidate(url: siteURL, score: 170, label: school.name, school: school, isPrimarySchool: true))
            let commonSlugs = [
                "/l-etablissement/restauration-scolaire/",
                "/vie-de-l-etablissement/service-de-restauration/",
                "/restauration",
                "/cantine",
                "/menus"
            ]
            for slug in commonSlugs {
                if let sub = resolveURL(raw: slug, baseURL: siteURL) {
                    phase1Level2Pages.append(PageCandidate(url: sub, score: 60, label: "\(school.name) • \(slug)", school: school, isPrimarySchool: true))
                }
            }
        }

        let targetName = school?.name ?? customSchoolName?.nilIfEmpty
        if let targetName, !(school?.isSectorSearchAnchor ?? false) {
            await onProgress("Recherche ciblée pour \(targetName)...")
        } else {
            let sectorText = areaHint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "du secteur"
            await onProgress("Recherche en ligne des menus \(sectorText)...")
        }

        let primaryQueries = buildSearchQueries(
            school: isDirectSchoolSelected ? school : nil,
            customSchoolName: customSchoolName,
            nearbySchools: isDirectSchoolSelected ? [] : nearbySchools,
            areaHint: areaHint,
            lastMealHint: lastMealHint
        )
        let primaryWebHits = await fetchWebSearchResults(queries: primaryQueries)
        for hit in primaryWebHits {
            let matched = matchingSchool(for: hit.url, primary: school, nearby: nearbySchools)
            let isPrimary = isDirectSchoolSelected || matched?.id == school?.id
            let s = scoreURLAndTitle(
                url: hit.url,
                title: hit.title,
                school: matched ?? school,
                isPrimarySchool: isPrimary,
                lastMealHint: lastMealHint
            )
            if looksLikeDirectFileURL(hit.url) {
                phase1Files.append(FileCandidate(url: hit.url, score: s + 45, label: hit.title, school: matched ?? school, isPrimarySchool: isPrimary))
            } else {
                phase1Level2Pages.append(PageCandidate(url: hit.url, score: s, label: hit.title, school: matched ?? school, isPrimarySchool: isPrimary))
            }
        }

        let sortedP1L1 = deduplicateAndSortPages(phase1Level1Pages).prefix(8)
        if !sortedP1L1.isEmpty {
            await onProgress("Exploration du site et de l'ENT...")
            await withTaskGroup(of: PageFetchResult.self) { group in
                for item in sortedP1L1 where visitedPageURLs.insert(canonicalURLKey(item.url)).inserted {
                    group.addTask {
                        await fetchHTMLPageAndDiscoverResources(item: item, lastMealHint: lastMealHint)
                    }
                }
                for await res in group {
                    if let wall = res.detectedLoginWallURL {
                        requiresENTLogin = true
                        if entLoginURLString == nil { entLoginURLString = wall }
                    }
                    if let doc = res.document { collectedDocs.append(doc) }
                    phase1Level2Pages.append(contentsOf: res.subpages)
                    phase1Files.append(contentsOf: res.files)
                }
            }
        }

        let sortedP1L2 = deduplicateAndSortPages(phase1Level2Pages)
            .filter { !visitedPageURLs.contains(canonicalURLKey($0.url)) }
            .prefix(12)
        if !sortedP1L2.isEmpty {
            await onProgress("Analyse des rubriques restauration (\(sortedP1L2.count))...")
            await withTaskGroup(of: PageFetchResult.self) { group in
                for item in sortedP1L2 where visitedPageURLs.insert(canonicalURLKey(item.url)).inserted {
                    group.addTask {
                        await fetchHTMLPageAndDiscoverResources(item: item, lastMealHint: lastMealHint)
                    }
                }
                for await res in group {
                    if let wall = res.detectedLoginWallURL {
                        requiresENTLogin = true
                        if entLoginURLString == nil { entLoginURLString = wall }
                    }
                    if let doc = res.document { collectedDocs.append(doc) }
                    phase1Level3Pages.append(contentsOf: res.subpages)
                    phase1Files.append(contentsOf: res.files)
                }
            }
        }

        let sortedP1L3 = deduplicateAndSortPages(phase1Level3Pages)
            .filter { !visitedPageURLs.contains(canonicalURLKey($0.url)) && $0.score >= 85 }
            .prefix(8)
        if !sortedP1L3.isEmpty {
            await onProgress("Ouverture des articles menus récents (\(sortedP1L3.count))...")
            await withTaskGroup(of: PageFetchResult.self) { group in
                for item in sortedP1L3 where visitedPageURLs.insert(canonicalURLKey(item.url)).inserted {
                    group.addTask {
                        await fetchHTMLPageAndDiscoverResources(item: item, lastMealHint: lastMealHint)
                    }
                }
                for await res in group {
                    if let wall = res.detectedLoginWallURL {
                        requiresENTLogin = true
                        if entLoginURLString == nil { entLoginURLString = wall }
                    }
                    if let doc = res.document { collectedDocs.append(doc) }
                    phase1Files.append(contentsOf: res.files)
                }
            }
        }

        let sortedP1Files = deduplicateAndSortFiles(phase1Files)
            .filter { $0.score > -10 && !visitedFileURLs.contains(canonicalURLKey($0.url)) }
            .prefix(8)
        if !sortedP1Files.isEmpty {
            await onProgress("Extraction PDF et lecture OCR des menus (\(sortedP1Files.count))...")
            await withTaskGroup(of: CantineExtractedDocument?.self) { group in
                for item in sortedP1Files where visitedFileURLs.insert(canonicalURLKey(item.url)).inserted {
                    group.addTask {
                        await downloadAndExtractResource(item: item, lastMealHint: lastMealHint)
                    }
                }
                for await doc in group {
                    if let doc { collectedDocs.append(doc) }
                }
            }
        }

        let hasConfidentPhase1Menu = hasConfidentMenuDocument(in: collectedDocs, lastMealHint: lastMealHint)
        let nearbyWithWeb = nearbySchools.filter { $0.normalizedWebsiteURL != nil }.prefix(6)
        if !hasConfidentPhase1Menu && (!nearbyWithWeb.isEmpty || (school?.isSectorSearchAnchor ?? false)) {
            let sectorDisplay = areaHint?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? [school?.postalCode, school?.city].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            await onProgress("Élargissement au secteur \(sectorDisplay.isEmpty ? "proche" : sectorDisplay)...")

            var nearbyL1: [PageCandidate] = []
            var nearbyL2: [PageCandidate] = []
            var nearbyFiles: [FileCandidate] = []

            for neighbor in nearbyWithWeb {
                guard let siteURL = neighbor.normalizedWebsiteURL else { continue }
                let distPenalty = Int(min(neighbor.distanceKm ?? 15, 35))
                nearbyL1.append(PageCandidate(
                    url: siteURL,
                    score: 120 - distPenalty,
                    label: neighbor.name,
                    school: neighbor,
                    isPrimarySchool: false
                ))
            }

            let sectorQueries = buildSearchQueries(
                school: nil,
                customSchoolName: customSchoolName,
                nearbySchools: Array(nearbyWithWeb),
                areaHint: areaHint ?? sectorDisplay,
                lastMealHint: lastMealHint
            )
            let sectorHits = await fetchWebSearchResults(queries: sectorQueries)
            for hit in sectorHits {
                let matched = matchingSchool(for: hit.url, primary: school, nearby: nearbySchools)
                let s = scoreURLAndTitle(
                    url: hit.url,
                    title: hit.title,
                    school: matched,
                    isPrimarySchool: false,
                    lastMealHint: lastMealHint
                )
                if looksLikeDirectFileURL(hit.url) {
                    nearbyFiles.append(FileCandidate(url: hit.url, score: s + 40, label: hit.title, school: matched, isPrimarySchool: false))
                } else {
                    nearbyL2.append(PageCandidate(url: hit.url, score: s, label: hit.title, school: matched, isPrimarySchool: false))
                }
            }

            let sortedNL1 = deduplicateAndSortPages(nearbyL1)
                .filter { !visitedPageURLs.contains(canonicalURLKey($0.url)) }
                .prefix(6)
            if !sortedNL1.isEmpty {
                await withTaskGroup(of: PageFetchResult.self) { group in
                    for item in sortedNL1 where visitedPageURLs.insert(canonicalURLKey(item.url)).inserted {
                        group.addTask {
                            await fetchHTMLPageAndDiscoverResources(item: item, lastMealHint: lastMealHint)
                        }
                    }
                    for await res in group {
                        if let doc = res.document { collectedDocs.append(doc) }
                        nearbyL2.append(contentsOf: res.subpages)
                        nearbyFiles.append(contentsOf: res.files)
                    }
                }
            }

            let sortedNL2 = deduplicateAndSortPages(nearbyL2)
                .filter { !visitedPageURLs.contains(canonicalURLKey($0.url)) }
                .prefix(8)
            if !sortedNL2.isEmpty {
                await withTaskGroup(of: PageFetchResult.self) { group in
                    for item in sortedNL2 where visitedPageURLs.insert(canonicalURLKey(item.url)).inserted {
                        group.addTask {
                            await fetchHTMLPageAndDiscoverResources(item: item, lastMealHint: lastMealHint)
                        }
                    }
                    for await res in group {
                        if let doc = res.document { collectedDocs.append(doc) }
                        nearbyFiles.append(contentsOf: res.files)
                    }
                }
            }

            let sortedNFiles = deduplicateAndSortFiles(nearbyFiles)
                .filter { $0.score > -10 && !visitedFileURLs.contains(canonicalURLKey($0.url)) }
                .prefix(6)
            if !sortedNFiles.isEmpty {
                await onProgress("Extraction des menus du secteur (\(sortedNFiles.count))...")
                await withTaskGroup(of: CantineExtractedDocument?.self) { group in
                    for item in sortedNFiles where visitedFileURLs.insert(canonicalURLKey(item.url)).inserted {
                        group.addTask {
                            await downloadAndExtractResource(item: item, lastMealHint: lastMealHint)
                        }
                    }
                    for await doc in group {
                        if let doc { collectedDocs.append(doc) }
                    }
                }
            }
        }

        let reranked = collectedDocs.map { doc -> CantineExtractedDocument in
            let textToCheck = doc.ocrOrExtractedText ?? {
                if case .text(let t) = doc.content { return t }
                return ""
            }()
            let finalScore = doc.preScore + computeContentMatchScore(
                title: doc.title,
                text: textToCheck,
                lastMealHint: lastMealHint,
                isPDFOrImage: doc.isPDF || {
                    if case .images = doc.content { return true }
                    return false
                }()
            )
            return CantineExtractedDocument(
                title: doc.title,
                sourceURLString: doc.sourceURLString,
                isPDF: doc.isPDF,
                content: doc.content,
                sourceSchoolName: doc.sourceSchoolName,
                sourceLocationLabel: doc.sourceLocationLabel,
                ocrOrExtractedText: doc.ocrOrExtractedText,
                preScore: finalScore
            )
        }
        .sorted { $0.preScore > $1.preScore }

        return CantineScrapeOutcome(
            documents: Array(reranked.prefix(12)),
            requiresENTLogin: requiresENTLogin,
            entLoginURLString: entLoginURLString
        )
    }

    private static func hasConfidentMenuDocument(in docs: [CantineExtractedDocument], lastMealHint: String?) -> Bool {
        guard !docs.isEmpty else { return false }
        let weekdays = ["lundi", "mardi", "mercredi", "jeudi", "vendredi"]
        for doc in docs {
            let text = (doc.ocrOrExtractedText ?? "").lowercased().folding(options: .diacriticInsensitive, locale: .current)
            let dayHits = weekdays.reduce(0) { $0 + (text.contains($1) ? 1 : 0) }
            if let meal = lastMealHint?.trimmingCharacters(in: .whitespacesAndNewlines), !meal.isEmpty {
                if computeLastMealBonus(in: text, lastMealHint: meal) >= 120 {
                    return true
                }
            } else if dayHits >= 2 || (doc.isPDF && doc.preScore >= 90 && text.count >= 120) {
                return true
            }
        }
        return false
    }

    static func extractLocalPDF(at url: URL) throws -> CantineExtractedDocument {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        let data = try Data(contentsOf: url)
        guard let doc = buildDocumentFromPDFData(
            data: data,
            title: url.lastPathComponent,
            sourceURLString: nil,
            sourceSchoolName: nil,
            sourceLocationLabel: nil,
            baseScore: 200
        ) else {
            throw NSError(
                domain: "CantinePDF",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Impossible de lire ce fichier PDF."]
            )
        }
        return doc
    }

    static func buildDocumentFromImageData(
        _ imageData: Data,
        title: String,
        sourceURLString: String? = nil,
        sourceSchoolName: String? = nil,
        sourceLocationLabel: String? = nil,
        baseScore: Int = 150
    ) -> CantineExtractedDocument {
        let ocrText = extractOCRText(fromImageDatas: [imageData])
        return CantineExtractedDocument(
            title: title,
            sourceURLString: sourceURLString,
            isPDF: false,
            content: .images([imageData]),
            sourceSchoolName: sourceSchoolName,
            sourceLocationLabel: sourceLocationLabel,
            ocrOrExtractedText: ocrText,
            preScore: baseScore
        )
    }

    // MARK: - Requêtes Web

    private static func buildSearchQueries(
        school: SchoolSuggestion?,
        customSchoolName: String?,
        nearbySchools: [SchoolSuggestion],
        areaHint: String?,
        lastMealHint: String?
    ) -> [String] {
        var queries: [String] = []
        let cleanMeal = lastMealHint?.trimmingCharacters(in: .whitespacesAndNewlines)

        let monthYearFormatter = DateFormatter()
        monthYearFormatter.locale = Locale(identifier: "fr_FR")
        monthYearFormatter.dateFormat = "MMMM yyyy"
        let monthYear = monthYearFormatter.string(from: Date())
            .lowercased()
            .folding(options: .diacriticInsensitive, locale: .current)

        let postal = school?.postalCode.nilIfEmpty
            ?? nearbySchools.first?.postalCode.nilIfEmpty
            ?? SchoolDirectoryService.extractPostalCode(from: areaHint ?? "")
        let primaryCity = (school?.city.nilIfEmpty ?? nearbySchools.first?.city.nilIfEmpty ?? "")

        if let school, !school.isSectorSearchAnchor {
            if let host = school.normalizedWebsiteURL?.host, !host.isEmpty {
                queries.append("site:\(host) menu OR restauration OR cantine OR pdf")
            }
            let simplifiedName = cleanSchoolNameForQuery(school.name)
            queries.append("menu cantine \(simplifiedName) \(school.city) \(monthYear)")
        } else if let customSchool = customSchoolName?.nilIfEmpty {
            let simplifiedCustom = cleanSchoolNameForQuery(customSchool)
            queries.append("menu cantine \(simplifiedCustom) \(areaHint ?? "") \(monthYear)")
        }

        if let postal, !postal.isEmpty {
            let cityPart = primaryCity.isEmpty ? "" : "\(primaryCity) "
            queries.append("menu cantine restauration \(cityPart)\(postal) \(monthYear)")
        } else if !primaryCity.isEmpty {
            queries.append("menu cantine restauration \(primaryCity) \(monthYear)")
        } else if let hint = areaHint?.nilIfEmpty, queries.isEmpty {
            queries.append("menu cantine \(hint) \(monthYear)")
        }

        if let meal = cleanMeal, meal.count >= 3 {
            let place = !primaryCity.isEmpty ? primaryCity : (postal ?? school?.name ?? customSchoolName ?? "")
            queries.append("menu cantine \(meal) \(place)")
        }

        var unique: [String] = []
        for q in queries {
            let clean = q.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            if !clean.isEmpty && !unique.contains(clean) {
                unique.append(clean)
            }
        }
        return Array(unique.prefix(4))
    }

    private static func cleanSchoolNameForQuery(_ raw: String) -> String {
        var s = raw
        let noisePhrases = [
            "lycée général et technologique", "lycee general et technologique",
            "lycée général", "lycee general", "lycée polyvalent", "lycee polyvalent",
            "lycée professionnel", "lycee professionnel", "lycée technologique", "lycee technologique",
            "d'enseignement général", "d'enseignement general", "public", "privé", "prive"
        ]
        for phrase in noisePhrases {
            s = s.replacingOccurrences(of: phrase, with: " ", options: .caseInsensitive)
        }
        return s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func fetchWebSearchResults(queries: [String]) async -> [(url: URL, title: String)] {
        guard !queries.isEmpty else { return [] }
        var allHits: [(url: URL, title: String)] = []
        await withTaskGroup(of: [(URL, String)].self) { group in
            for q in queries {
                group.addTask {
                    let primary = await queryDuckDuckGoHTML(q)
                    if !primary.isEmpty { return primary }
                    let lite = await queryDuckDuckGoLite(q)
                    if !lite.isEmpty { return lite }
                    return await queryBingHTMLFallback(q)
                }
            }
            for await hits in group {
                allHits.append(contentsOf: hits)
            }
        }
        return allHits
    }

    private static func queryDuckDuckGoHTML(_ query: String) async -> [(url: URL, title: String)] {
        var comps = URLComponents(string: "https://html.duckduckgo.com/html/")!
        comps.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = comps.url else { return [] }

        var req = URLRequest(url: url)
        req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("fr-FR,fr;q=0.9", forHTTPHeaderField: "Accept-Language")

        guard let (data, response) = try? await fastSession.data(for: req),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let html = decodeHTML(data) else {
            return []
        }

        let lowerHTML = html.lowercased()
        if lowerHTML.contains("anomaly-modal") || lowerHTML.contains("challenge-form") {
            return []
        }

        return parseSearchResultLinks(in: html, baseURL: url, excludeHostSubstring: "duckduckgo.com")
    }

    private static func queryDuckDuckGoLite(_ query: String) async -> [(url: URL, title: String)] {
        var comps = URLComponents(string: "https://lite.duckduckgo.com/lite/")!
        comps.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = comps.url else { return [] }

        var req = URLRequest(url: url)
        req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("fr-FR,fr;q=0.9", forHTTPHeaderField: "Accept-Language")

        guard let (data, response) = try? await fastSession.data(for: req),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let html = decodeHTML(data) else {
            return []
        }
        if html.lowercased().contains("anomaly-modal") {
            return []
        }
        return parseSearchResultLinks(in: html, baseURL: url, excludeHostSubstring: "duckduckgo.com")
    }

    private static func queryBingHTMLFallback(_ query: String) async -> [(url: URL, title: String)] {
        var comps = URLComponents(string: "https://www.bing.com/search")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "setlang", value: "fr-FR")
        ]
        guard let url = comps.url else { return [] }

        var req = URLRequest(url: url)
        req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("fr-FR,fr;q=0.9", forHTTPHeaderField: "Accept-Language")

        guard let (data, response) = try? await fastSession.data(for: req),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let html = decodeHTML(data) else {
            return []
        }
        return parseSearchResultLinks(in: html, baseURL: url, excludeHostSubstring: "bing.com")
            .filter { !(($0.url.host ?? "").lowercased().contains("microsoft.com")) }
    }

    private static func parseSearchResultLinks(in html: String, baseURL: URL, excludeHostSubstring: String) -> [(url: URL, title: String)] {
        let links = extractAnchorLinks(in: html, baseURL: baseURL)
        var results: [(URL, String)] = []
        var seen: Set<String> = []
        for link in links {
            let resolved = unwrapDuckDuckGoURL(link.url)
            let host = resolved.host?.lowercased() ?? ""
            guard !host.isEmpty,
                  !host.contains(excludeHostSubstring),
                  let scheme = resolved.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                continue
            }
            let normalized = upgradeToHTTPSIfNeeded(resolved)
            let key = canonicalURLKey(normalized)
            if seen.insert(key).inserted {
                results.append((normalized, link.text.isEmpty ? normalized.lastPathComponent : link.text))
            }
        }
        return Array(results.prefix(12))
    }

    private static func unwrapDuckDuckGoURL(_ rawURL: URL) -> URL {
        if rawURL.host?.contains("duckduckgo.com") == true,
           let comps = URLComponents(url: rawURL, resolvingAgainstBaseURL: false),
           let target = comps.queryItems?.first(where: { $0.name == "uddg" })?.value,
           let decoded = URL(string: target) {
            return decoded
        }
        return rawURL
    }

    // MARK: - Exploration HTML à 3 niveaux (Sites, ENT France & Prestataires)

    private static func fetchHTMLPageAndDiscoverResources(
        item: PageCandidate,
        lastMealHint: String?
    ) async -> PageFetchResult {
        var req = URLRequest(url: upgradeToHTTPSIfNeeded(item.url))
        req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("fr-FR,fr;q=0.9", forHTTPHeaderField: "Accept-Language")

        guard let (data, response) = try? await fastSession.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return PageFetchResult(document: nil, subpages: [], files: [], detectedLoginWallURL: nil)
        }

        let responseURL = http.url ?? item.url
        let schoolName = item.school?.name
        let locLabel = locationLabel(for: item.school)
        let resolvedTitle = extractFilename(from: http) ?? item.label

        if isPDFResponse(data: data, http: http, url: responseURL) {
            let pdfDoc = buildDocumentFromPDFData(
                data: data,
                title: resolvedTitle,
                sourceURLString: responseURL.absoluteString,
                sourceSchoolName: schoolName,
                sourceLocationLabel: locLabel,
                baseScore: item.score + 50
            )
            return PageFetchResult(document: pdfDoc, subpages: [], files: [], detectedLoginWallURL: nil)
        }

        if isImageResponse(data: data, http: http), data.count >= 12_000,
           let img = UIImage(data: data),
           let jpeg = img.jpegData(compressionQuality: 0.78) {
            let doc = buildDocumentFromImageData(
                jpeg,
                title: resolvedTitle,
                sourceURLString: responseURL.absoluteString,
                sourceSchoolName: schoolName,
                sourceLocationLabel: locLabel,
                baseScore: item.score + 35
            )
            return PageFetchResult(document: doc, subpages: [], files: [], detectedLoginWallURL: nil)
        }

        guard data.count <= 3_500_000, let html = decodeHTML(data) else {
            return PageFetchResult(document: nil, subpages: [], files: [], detectedLoginWallURL: nil)
        }

        if isENTLoginWall(responseURL: responseURL, html: html) {
            return PageFetchResult(document: nil, subpages: [], files: [], detectedLoginWallURL: responseURL.absoluteString)
        }

        let effectiveBaseURL = parseBaseHref(in: html) ?? responseURL
        let links = extractAnchorLinks(in: html, baseURL: effectiveBaseURL)
        var discoveredSubpages: [PageCandidate] = []
        var discoveredFiles: [FileCandidate] = []
        let pageHost = responseURL.host?.lowercased()

        for link in links {
            let unwrapped = unwrapPDFViewerURLIfNeeded(link.url)
            let hrefLower = unwrapped.absoluteString.lowercased()
            let textLower = link.text.lowercased().folding(options: .diacriticInsensitive, locale: .current)
            let combined = hrefLower + " " + textLower

            if looksLikeNoiseLink(combined) { continue }

            let fileScore = scoreURLAndTitle(
                url: unwrapped,
                title: link.text,
                school: item.school,
                isPrimarySchool: item.isPrimarySchool,
                lastMealHint: lastMealHint
            )

            if looksLikeDirectFileURL(unwrapped) {
                let label = link.text.isEmpty ? unwrapped.lastPathComponent : link.text
                discoveredFiles.append(FileCandidate(
                    url: unwrapped,
                    score: fileScore + 55,
                    label: label,
                    school: item.school,
                    isPrimarySchool: item.isPrimarySchool
                ))
            } else {
                let linkHost = unwrapped.host?.lowercased()
                let sameDomain = pageHost != nil && linkHost == pageHost
                let trustedDomain = isAllowedMenuDomain(host: linkHost)
                if looksLikeMenuSubpage(combined: combined) || trustedDomain {
                    if sameDomain || trustedDomain || fileScore >= 70 {
                        let subTitle = link.text.isEmpty ? unwrapped.lastPathComponent : "\(item.school?.name ?? item.label) • \(link.text)"
                        discoveredSubpages.append(PageCandidate(
                            url: unwrapped,
                            score: fileScore + 30,
                            label: subTitle,
                            school: item.school,
                            isPrimarySchool: item.isPrimarySchool
                        ))
                    }
                }
            }
        }

        // Extraction des <iframe>, <embed>, <object> et visionneuses PDF.js
        for embeddedURL in extractEmbeddedResourceURLs(in: html, baseURL: effectiveBaseURL) {
            let unwrapped = unwrapPDFViewerURLIfNeeded(embeddedURL)
            let embScore = scoreURLAndTitle(
                url: unwrapped,
                title: unwrapped.lastPathComponent,
                school: item.school,
                isPrimarySchool: item.isPrimarySchool,
                lastMealHint: lastMealHint
            )
            if looksLikeDirectFileURL(unwrapped) {
                discoveredFiles.append(FileCandidate(
                    url: unwrapped,
                    score: embScore + 65,
                    label: unwrapped.lastPathComponent,
                    school: item.school,
                    isPrimarySchool: item.isPrimarySchool
                ))
            } else if isAllowedMenuDomain(host: unwrapped.host?.lowercased())
                || looksLikeMenuSubpage(combined: unwrapped.absoluteString.lowercased()) {
                discoveredSubpages.append(PageCandidate(
                    url: unwrapped,
                    score: embScore + 35,
                    label: item.label,
                    school: item.school,
                    isPrimarySchool: item.isPrimarySchool
                ))
            }
        }

        // Détecte aussi les images de menus intégrées dans la page
        let pageLooksMenu = looksLikeMenuSubpage(combined: (responseURL.absoluteString + " " + item.label).lowercased().folding(options: .diacriticInsensitive, locale: .current))
        for img in extractImageURLs(in: html, baseURL: effectiveBaseURL) {
            let leafName = img.url.lastPathComponent.lowercased().folding(options: .diacriticInsensitive, locale: .current)
            let altNorm = img.alt.lowercased().folding(options: .diacriticInsensitive, locale: .current)
            if looksLikeImageAssetNoise(leafName + " " + altNorm) { continue }
            let fullImgLower = (img.url.absoluteString + " " + img.alt).lowercased().folding(options: .diacriticInsensitive, locale: .current)
            let isMenuImg = (pageLooksMenu && fullImgLower.contains("lecturefichiergw"))
                || leafName.contains("menu")
                || leafName.contains("cantine")
                || leafName.contains("repas")
                || leafName.contains("semaine")
                || altNorm.contains("menu")
                || altNorm.contains("cantine")
                || altNorm.contains("repas")
                || altNorm.contains("semaine")
            if isMenuImg {
                let title = img.alt.isEmpty ? "Image menu (\(item.school?.name ?? item.label))" : img.alt
                let bonus = (leafName.contains("menu") || altNorm.contains("menu") ? 90 : 50) + computeTemporalScore(in: fullImgLower)
                discoveredFiles.append(FileCandidate(
                    url: img.url,
                    score: (item.isPrimarySchool ? 100 : 70) + bonus,
                    label: title,
                    school: item.school,
                    isPrimarySchool: item.isPrimarySchool
                ))
            }
        }

        // Sonde WordPress REST API si le site principal est WordPress sans liens directs trouvés
        if item.isPrimarySchool && discoveredFiles.isEmpty && (html.contains("wp-content/") || html.contains("wp-json")),
           let scheme = responseURL.scheme, let host = responseURL.host {
            let wpResources = await probeWordPressMenuAPI(scheme: scheme, host: host, school: item.school, lastMealHint: lastMealHint)
            discoveredFiles.append(contentsOf: wpResources.files)
            discoveredSubpages.append(contentsOf: wpResources.pages)
        }

        let plainText = stripHTMLTags(html)
        let htmlDoc: CantineExtractedDocument?
        if plainText.count >= 120 {
            let looksRelevantHTML = pageLooksMenu || computeContentMatchScore(title: item.label, text: plainText, lastMealHint: lastMealHint, isPDFOrImage: false) > 0
            if looksRelevantHTML {
                htmlDoc = CantineExtractedDocument(
                    title: item.label,
                    sourceURLString: responseURL.absoluteString,
                    isPDF: false,
                    content: .text(String(plainText.prefix(10_000))),
                    sourceSchoolName: schoolName,
                    sourceLocationLabel: locLabel,
                    ocrOrExtractedText: plainText,
                    preScore: item.score
                )
            } else {
                htmlDoc = nil
            }
        } else {
            htmlDoc = nil
        }

        return PageFetchResult(
            document: htmlDoc,
            subpages: discoveredSubpages,
            files: discoveredFiles,
            detectedLoginWallURL: nil
        )
    }

    private static func downloadAndExtractResource(
        item: FileCandidate,
        lastMealHint: String?
    ) async -> CantineExtractedDocument? {
        var req = URLRequest(url: upgradeToHTTPSIfNeeded(item.url))
        req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("fr-FR,fr;q=0.9", forHTTPHeaderField: "Accept-Language")

        guard let (data, response) = try? await fastSession.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              data.count > 100 && data.count <= 20_000_000 else {
            return nil
        }

        let finalURL = http.url ?? item.url
        let realName = extractFilename(from: http)
        let title = realName.map { clean -> String in
            if let sName = item.school?.name, !clean.localizedCaseInsensitiveContains(sName) {
                return "\(clean) (\(sName))"
            }
            return clean
        } ?? item.label

        let lowerTitle = title.lowercased().folding(options: .diacriticInsensitive, locale: .current)
        var adjustedScore = item.score + computeTemporalScore(in: lowerTitle)
        if lowerTitle.contains("allergen") || lowerTitle.contains("tarif") || lowerTitle.contains("reglement") {
            adjustedScore -= 140
        }
        if lowerTitle.contains("menu") || lowerTitle.contains("cuisine centrale") {
            adjustedScore += 60
        }

        let schoolName = item.school?.name
        let locLabel = locationLabel(for: item.school)

        if isPDFResponse(data: data, http: http, url: finalURL) {
            return buildDocumentFromPDFData(
                data: data,
                title: title,
                sourceURLString: finalURL.absoluteString,
                sourceSchoolName: schoolName,
                sourceLocationLabel: locLabel,
                baseScore: adjustedScore
            )
        }

        if isImageResponse(data: data, http: http),
           data.count >= 12_000,
           let uiImg = UIImage(data: data),
           uiImg.size.width >= 200,
           uiImg.size.height >= 150,
           let jpeg = uiImg.jpegData(compressionQuality: 0.78) {
            return buildDocumentFromImageData(
                jpeg,
                title: title,
                sourceURLString: finalURL.absoluteString,
                sourceSchoolName: schoolName,
                sourceLocationLabel: locLabel,
                baseScore: adjustedScore
            )
        }

        return nil
    }

    // MARK: - PDFKit + Apple Vision OCR

    private static func buildDocumentFromPDFData(
        data: Data,
        title: String,
        sourceURLString: String?,
        sourceSchoolName: String?,
        sourceLocationLabel: String?,
        baseScore: Int
    ) -> CantineExtractedDocument? {
        guard let pdf = PDFDocument(data: data), pdf.pageCount > 0 else {
            return nil
        }

        var pageTexts: [String] = []
        var hasSparseTextPage = false
        let textLimit = min(pdf.pageCount, 8)
        for idx in 0..<textLimit {
            let pageStr = pdf.page(at: idx)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if idx < 4 && pageStr.count < 80 {
                hasSparseTextPage = true
            }
            if !pageStr.isEmpty {
                pageTexts.append("--- Page \(idx + 1) ---\n\(pageStr)")
            }
        }

        let combinedText = pageTexts.joined(separator: "\n\n")
        let lowerCombined = combinedText.lowercased()
        let menuHints = ["lundi", "mardi", "mercredi", "jeudi", "vendredi", "menu", "entree", "entrée", "plat", "dessert"]
        let hintCount = menuHints.reduce(0) { $0 + (lowerCombined.contains($1) ? 1 : 0) }
        let needsVisualOCR = hasSparseTextPage || combinedText.count < 350 || hintCount < 2

        if !needsVisualOCR {
            let clippedText = String(combinedText.prefix(20_000))
            return CantineExtractedDocument(
                title: title,
                sourceURLString: sourceURLString,
                isPDF: true,
                content: .text(clippedText),
                sourceSchoolName: sourceSchoolName,
                sourceLocationLabel: sourceLocationLabel,
                ocrOrExtractedText: clippedText,
                preScore: baseScore
            )
        }

        // PDF scanné / hybride / Canva -> rendu haute lisibilité adapté à l'orientation (.cropBox) + OCR Vision
        var images: [Data] = []
        let imageLimit = min(pdf.pageCount, 6)
        for idx in 0..<imageLimit {
            guard let page = pdf.page(at: idx) else { continue }
            let box = page.bounds(for: .cropBox)
            let isLandscape = box.width > box.height
            let targetSize = isLandscape ? CGSize(width: 2400, height: 1700) : CGSize(width: 1700, height: 2400)
            let thumb = page.thumbnail(of: targetSize, for: .cropBox)
            if let jpeg = thumb.jpegData(compressionQuality: 0.78) {
                images.append(jpeg)
            }
        }
        guard !images.isEmpty else {
            guard !combinedText.isEmpty else { return nil }
            let clippedText = String(combinedText.prefix(20_000))
            return CantineExtractedDocument(
                title: title,
                sourceURLString: sourceURLString,
                isPDF: true,
                content: .text(clippedText),
                sourceSchoolName: sourceSchoolName,
                sourceLocationLabel: sourceLocationLabel,
                ocrOrExtractedText: clippedText,
                preScore: baseScore
            )
        }

        let ocrText = extractOCRText(fromImageDatas: images) ?? ""
        let mergedParts: [String] = [
            combinedText.isEmpty ? nil : "--- Texte PDF ---\n\(combinedText)",
            ocrText.isEmpty ? nil : "--- OCR Vision ---\n\(ocrText)"
        ].compactMap { $0 }
        let mergedText = mergedParts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)

        return CantineExtractedDocument(
            title: title,
            sourceURLString: sourceURLString,
            isPDF: true,
            content: .images(images),
            sourceSchoolName: sourceSchoolName,
            sourceLocationLabel: sourceLocationLabel,
            ocrOrExtractedText: mergedText.isEmpty ? nil : String(mergedText.prefix(20_000)),
            preScore: baseScore
        )
    }

    private struct OCRTextBlock {
        let text: String
        let midY: CGFloat
        let minX: CGFloat
        let height: CGFloat
    }

    private static func orderedOCRLines(from observations: [VNRecognizedTextObservation]) -> [String] {
        let blocks: [OCRTextBlock] = observations.compactMap { obs in
            guard let candidate = obs.topCandidates(1).first?.string
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !candidate.isEmpty else {
                return nil
            }
            let box = obs.boundingBox
            return OCRTextBlock(
                text: candidate,
                midY: box.midY,
                minX: box.minX,
                height: box.height
            )
        }
        .sorted { lhs, rhs in
            if abs(lhs.midY - rhs.midY) > 0.004 {
                return lhs.midY > rhs.midY
            }
            return lhs.minX < rhs.minX
        }

        guard !blocks.isEmpty else { return [] }

        var rows: [[OCRTextBlock]] = []
        for block in blocks {
            if var lastRow = rows.last, let anchor = lastRow.first {
                let tolerance = max(0.012, min(anchor.height, block.height) * 0.7)
                if abs(block.midY - anchor.midY) <= tolerance {
                    lastRow.append(block)
                    rows[rows.count - 1] = lastRow
                    continue
                }
            }
            rows.append([block])
        }

        return rows.map { row in
            row.sorted { $0.minX < $1.minX }
                .map(\.text)
                .joined(separator: " | ")
        }
    }

    private static func extractOCRText(fromImageDatas imageDatas: [Data]) -> String? {
        var collected: [String] = []
        for (idx, data) in imageDatas.prefix(4).enumerated() {
            guard let uiImage = UIImage(data: data), let cgImage = uiImage.cgImage else { continue }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["fr-FR", "en-US"]
            request.usesLanguageCorrection = true

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
                let lines = orderedOCRLines(from: request.results ?? [])
                if !lines.isEmpty {
                    let prefix = imageDatas.count > 1 ? "--- Page \(idx + 1) ---\n" : ""
                    collected.append(prefix + lines.joined(separator: "\n"))
                }
            } catch {
                continue
            }
        }
        let joined = collected.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : String(joined.prefix(18_000))
    }

    // MARK: - Scoring et détection exacte

    private static func scoreURLAndTitle(
        url: URL,
        title: String,
        school: SchoolSuggestion?,
        isPrimarySchool: Bool,
        lastMealHint: String?
    ) -> Int {
        let lowerURL = url.absoluteString.lowercased().folding(options: .diacriticInsensitive, locale: .current)
        let lowerTitle = title.lowercased().folding(options: .diacriticInsensitive, locale: .current)
        let combined = lowerURL + " " + lowerTitle

        var score = isPrimarySchool ? 60 : 20
        if isAllowedMenuDomain(host: url.host?.lowercased()) { score += 45 }
        if lowerURL.contains("lecturefichiergw") || lowerURL.contains("wpdmdl=") { score += 45 }
        if lowerURL.contains(".pdf") { score += 35 }
        if let host = school?.normalizedWebsiteURL?.host?.lowercased(), lowerURL.contains(host) { score += 45 }

        for kw in ["menu", "cantine", "restauration", "self", "cuisine-centrale", "cuisine centrale", "semaine", "repas"] {
            if lowerURL.contains(kw) { score += 28 }
            if lowerTitle.contains(kw) { score += 26 }
        }

        if let city = school?.city.lowercased().folding(options: .diacriticInsensitive, locale: .current),
           !city.isEmpty,
           combined.contains(city) {
            score += 20
        }

        for kw in ["allergen", "tarif", "prix", "reglement", "inscription", "bourses", "internat", "infirmerie", "fournitures"] {
            if combined.contains(kw) { score -= 90 }
        }

        score += computeTemporalScore(in: combined)
        score += computeLastMealBonus(in: combined, lastMealHint: lastMealHint)
        return score
    }

    private static func computeTemporalScore(in normalizedText: String) -> Int {
        var score = 0
        let cal = Calendar(identifier: .iso8601)
        let now = Date()
        let currentYear = cal.component(.year, from: now)
        let currentWeek = cal.component(.weekOfYear, from: now)
        let nextWeekDate = cal.date(byAdding: .weekOfYear, value: 1, to: now) ?? now
        let nextWeek = cal.component(.weekOfYear, from: nextWeekDate)

        if containsWholeWord(normalizedText, word: "\(currentYear)") {
            score += 65
        } else {
            for oldYear in (currentYear - 4)..<currentYear {
                if containsWholeWord(normalizedText, word: "\(oldYear)") {
                    score -= 130
                    break
                }
            }
        }

        let weekPatterns = [
            "\\b(?:semaine|sem|s)\\s*0?\(currentWeek)\\b",
            "\\b(?:semaine|sem|s)\\s*0?\(nextWeek)\\b"
        ]
        for pat in weekPatterns {
            if let r = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]),
               r.firstMatch(in: normalizedText, range: NSRange(location: 0, length: (normalizedText as NSString).length)) != nil {
                score += 85
                break
            }
        }

        let monthFormatter = DateFormatter()
        monthFormatter.locale = Locale(identifier: "fr_FR")
        monthFormatter.dateFormat = "MMMM"
        let currentMonth = monthFormatter.string(from: now).lowercased().folding(options: .diacriticInsensitive, locale: .current)
        let nextMonthDate = cal.date(byAdding: .month, value: 1, to: now) ?? now
        let nextMonth = monthFormatter.string(from: nextMonthDate).lowercased().folding(options: .diacriticInsensitive, locale: .current)
        if containsWholeWord(normalizedText, word: currentMonth) || containsWholeWord(normalizedText, word: nextMonth) {
            score += 50
        }

        return score
    }

    private static func containsWholeWord(_ text: String, word: String) -> Bool {
        guard !word.isEmpty else { return false }
        let escaped = NSRegularExpression.escapedPattern(for: word)
        guard let r = try? NSRegularExpression(pattern: "\\b\(escaped)\\b", options: [.caseInsensitive]) else {
            return text.contains(word)
        }
        return r.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    private static func computeContentMatchScore(
        title: String,
        text: String,
        lastMealHint: String?,
        isPDFOrImage: Bool
    ) -> Int {
        let normTitle = title.lowercased().folding(options: .diacriticInsensitive, locale: .current)
        let normText = text.lowercased().folding(options: .diacriticInsensitive, locale: .current)
        var score = isPDFOrImage ? 30 : 0

        if normTitle.contains("allergen") || normTitle.contains("tarif") {
            score -= 130
        }

        // Bonus semaine / mois courant (frontières de mots pour éviter ex. "mai" dans "semaine")
        let monthFormatter = DateFormatter()
        monthFormatter.locale = Locale(identifier: "fr_FR")
        monthFormatter.dateFormat = "MMMM"
        let currentMonth = monthFormatter.string(from: Date()).lowercased().folding(options: .diacriticInsensitive, locale: .current)
        let yearStr = String(Calendar.current.component(.year, from: Date()))

        if containsWholeWord(normTitle, word: currentMonth) && normTitle.contains(yearStr) {
            score += 55
        } else if containsWholeWord(normText, word: currentMonth) && normText.contains(yearStr) {
            score += 35
        }
        score += computeTemporalScore(in: normTitle)

        for dayWord in ["lundi", "mardi", "mercredi", "jeudi", "vendredi"] where normText.contains(dayWord) {
            score += 8
        }

        score += computeLastMealBonus(in: normTitle + "\n" + normText, lastMealHint: lastMealHint)
        return score
    }

    private static func computeLastMealBonus(in normalizedText: String, lastMealHint: String?) -> Int {
        guard let rawMeal = lastMealHint?.trimmingCharacters(in: .whitespacesAndNewlines), !rawMeal.isEmpty else {
            return 0
        }
        let normMeal = rawMeal.lowercased().folding(options: .diacriticInsensitive, locale: .current)
        if normalizedText.contains(normMeal) && normMeal.count >= 4 {
            return 220
        }
        let stopWords: Set<String> = ["avec", "sans", "dans", "pour", "midi", "soir", "hier", "sauce", "et", "du", "de", "la", "le", "les", "des", "un", "une", "au", "aux"]
        let tokens = normMeal
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stopWords.contains($0) }
        guard !tokens.isEmpty else { return 0 }

        var matched = 0
        for tok in tokens where normalizedText.contains(tok) {
            matched += 1
        }
        if matched == tokens.count {
            return 200
        }
        return matched * 85
    }

    private static func matchingSchool(
        for url: URL,
        primary: SchoolSuggestion?,
        nearby: [SchoolSuggestion]
    ) -> SchoolSuggestion? {
        guard let host = url.host?.lowercased() else { return primary }
        if let primary, primary.normalizedWebsiteURL?.host?.lowercased() == host {
            return primary
        }
        return nearby.first(where: { $0.normalizedWebsiteURL?.host?.lowercased() == host }) ?? primary
    }

    private static func locationLabel(for school: SchoolSuggestion?) -> String? {
        guard let school else { return nil }
        let base = [school.postalCode, school.city].filter { !$0.isEmpty }.joined(separator: " ")
        guard !base.isEmpty else { return nil }
        if let dist = school.distanceKm, dist >= 0.5 {
            return "\(base) • à \(Int(round(dist))) km"
        }
        return base
    }

    // MARK: - Helpers réseau / HTML / Décodage

    private static func looksLikeDirectFileURL(_ url: URL) -> Bool {
        let lower = url.absoluteString.lowercased()
        let ext = url.pathExtension.lowercased()
        if ["pdf", "png", "jpg", "jpeg", "webp"].contains(ext) {
            return true
        }
        let signatures = [
            "lecturefichiergw", "id_fichier=", ".pdf?",
            "/download/", "/telecharger/", "wpdmdl=",
            "file.php", "getfile", "document.php",
            "drive.google.com/file/", "docs.google.com/document/"
        ]
        if signatures.contains(where: { lower.contains($0) }) {
            return true
        }
        return (lower.contains("nextcloud") || lower.contains("owncloud")) && (lower.contains("/s/") || lower.contains("download"))
    }

    private static func isAllowedMenuDomain(host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        let allowFragments = [
            "monbureaunumerique", "eclat-bfc.fr", "e-lyco.fr", "mon-ent-occitanie.fr",
            "ent.auvergnerhonealpes.fr", "monlycee.net", "ent.iledefrance.fr",
            "lyceeconnecte.fr", "atrium-sud.fr", "toutatice.fr", "l-educdenormandie.fr",
            "enthdf.fr", "laclasse.com", "arsene76.fr", "skolengo",
            "bonapp.elior.com", "elior.", "sohappy.sodexo.fr", "sodexo.",
            "scolarest.fr", "clicetmiam.fr", "api-restauration.com", "convivio.fr",
            "restoria.fr", "dupont-restauration.fr", "ansamble.fr", "quiditmiam.fr",
            "cmidy.fr", "ma-cantine.agriculture.gouv.fr", ".ac-"
        ]
        return allowFragments.contains { host.contains($0) }
    }

    private static func isENTLoginWall(responseURL: URL, html: String) -> Bool {
        let urlLower = responseURL.absoluteString.lowercased()
        if urlLower.contains("/cas/login") || urlLower.contains("educonnect") || urlLower.contains("/idp/profile/") {
            return true
        }
        let htmlLower = html.prefix(12_000).lowercased()
        let hasPasswordField = htmlLower.contains("type=\"password\"") || htmlLower.contains("type='password'")
        let hasENTMarker = htmlLower.contains("educonnect") || htmlLower.contains("cas/login")
            || htmlLower.contains("se connecter") || htmlLower.contains("identifiant")
        return hasPasswordField && hasENTMarker
    }

    private static func unwrapPDFViewerURLIfNeeded(_ url: URL) -> URL {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let fileParam = comps.queryItems?.first(where: { $0.name.lowercased() == "file" || $0.name.lowercased() == "pdf" })?.value,
              let resolved = resolveURL(raw: fileParam, baseURL: url) else {
            return upgradeToHTTPSIfNeeded(url)
        }
        return resolved
    }

    private static func parseBaseHref(in html: String) -> URL? {
        guard let r = try? NSRegularExpression(pattern: "<base\\b[^>]*href=[\"']([^\"']+)[\"']", options: [.caseInsensitive]),
              let m = r.firstMatch(in: html, range: NSRange(location: 0, length: min((html as NSString).length, 4000))) else {
            return nil
        }
        let raw = (html as NSString).substring(with: m.range(at: 1))
        return normalizedHTTPURL(from: raw)
    }

    private static func probeWordPressMenuAPI(
        scheme: String,
        host: String,
        school: SchoolSuggestion?,
        lastMealHint: String?
    ) async -> (files: [FileCandidate], pages: [PageCandidate]) {
        var files: [FileCandidate] = []
        var pages: [PageCandidate] = []
        let baseScheme = scheme.lowercased() == "http" ? "https" : scheme

        if let mediaURL = URL(string: "\(baseScheme)://\(host)/wp-json/wp/v2/media?search=menu&per_page=8") {
            var req = URLRequest(url: mediaURL)
            req.timeoutInterval = 8
            req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await fastSession.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for item in arr {
                    if let srcStr = item["source_url"] as? String,
                       let u = normalizedHTTPURL(from: srcStr),
                       looksLikeDirectFileURL(u) {
                        let title = ((item["title"] as? [String: Any])?["rendered"] as? String) ?? u.lastPathComponent
                        let s = scoreURLAndTitle(url: u, title: title, school: school, isPrimarySchool: true, lastMealHint: lastMealHint)
                        files.append(FileCandidate(url: u, score: s + 70, label: stripHTMLTags(title), school: school, isPrimarySchool: true))
                    }
                }
            }
        }

        if let postsURL = URL(string: "\(baseScheme)://\(host)/wp-json/wp/v2/posts?search=menu&per_page=5") {
            var req = URLRequest(url: postsURL)
            req.timeoutInterval = 8
            req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await fastSession.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for item in arr {
                    if let linkStr = item["link"] as? String,
                       let u = normalizedHTTPURL(from: linkStr) {
                        let title = ((item["title"] as? [String: Any])?["rendered"] as? String) ?? u.lastPathComponent
                        let s = scoreURLAndTitle(url: u, title: title, school: school, isPrimarySchool: true, lastMealHint: lastMealHint)
                        pages.append(PageCandidate(url: u, score: s + 40, label: stripHTMLTags(title), school: school, isPrimarySchool: true))
                    }
                }
            }
        }

        return (files, pages)
    }

    private static func looksLikeMenuSubpage(combined: String) -> Bool {
        let keys = ["menu", "cantine", "restaur", "self", "cuisine", "repas", "semaine", "dejeuner", "intendance"]
        return keys.contains { combined.contains($0) }
    }

    private static func looksLikeNoiseLink(_ combined: String) -> Bool {
        let noise = [
            "mailto:", "tel:", "javascript:",
            "/login", "/cas/", "/idp/", "/auth/",
            "se connecter", "connexion", "educonnect", "authentification",
            "facebook.com", "twitter.com", "x.com/", "instagram.com", "youtube.com",
            "mentions-legales", "cookies", "politique-de-confidentialite"
        ]
        return noise.contains { combined.contains($0) }
    }

    private static func looksLikeImageAssetNoise(_ lower: String) -> Bool {
        let skip = ["logo", "favicon", "avatar", "bandeau", "header", "footer", "sprite", "icon", "drapeau"]
        return skip.contains { lower.contains($0) }
    }

    private static func isPDFResponse(data: Data, http: HTTPURLResponse, url: URL) -> Bool {
        if data.prefix(4) == Data("%PDF".utf8) { return true }
        let mime = http.mimeType?.lowercased() ?? ""
        if mime.contains("pdf") { return true }
        return url.pathExtension.lowercased() == "pdf"
    }

    private static func isImageResponse(data: Data, http: HTTPURLResponse) -> Bool {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return true } // PNG
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return true } // JPEG
        if data.count >= 12,
           data.prefix(4) == Data("RIFF".utf8),
           data[8..<12] == Data("WEBP".utf8) {
            return true
        }
        let mime = http.mimeType?.lowercased() ?? ""
        return mime.hasPrefix("image/")
    }

    private static func extractFilename(from http: HTTPURLResponse) -> String? {
        guard let cd = http.value(forHTTPHeaderField: "Content-Disposition") else { return nil }
        if let range = cd.range(of: "filename*=", options: .caseInsensitive) {
            var val = String(cd[range.upperBound...]).split(separator: ";").first.map(String.init) ?? ""
            if let quoteIdx = val.range(of: "''") {
                val = String(val[quoteIdx.upperBound...])
            }
            let decoded = val.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).removingPercentEncoding
            if let decoded, !decoded.isEmpty { return decoded }
        }
        if let range = cd.range(of: "filename=", options: .caseInsensitive) {
            let val = String(cd[range.upperBound...]).split(separator: ";").first.map(String.init) ?? ""
            let cleaned = val.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).removingPercentEncoding ?? val
            if !cleaned.isEmpty { return cleaned }
        }
        return nil
    }

    private static func upgradeToHTTPSIfNeeded(_ url: URL) -> URL {
        guard url.scheme?.lowercased() == "http" else { return url }
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        comps?.scheme = "https"
        return comps?.url ?? url
    }

    private static func canonicalURLKey(_ url: URL) -> String {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString.lowercased()
        }
        comps.scheme = (comps.scheme?.lowercased() == "http") ? "https" : comps.scheme?.lowercased()
        comps.host = comps.host?.lowercased()
        comps.fragment = nil
        if comps.path.hasSuffix("/") && comps.path.count > 1 {
            comps.path.removeLast()
        }
        if let items = comps.queryItems {
            let filtered = items
                .filter { !$0.name.lowercased().hasPrefix("utm_") }
                .sorted { $0.name < $1.name }
            comps.queryItems = filtered.isEmpty ? nil : filtered
        }
        return comps.string ?? url.absoluteString.lowercased()
    }

    private static func deduplicateAndSortPages(_ list: [PageCandidate]) -> [PageCandidate] {
        var bestByURL: [String: (order: Int, item: PageCandidate)] = [:]
        for (idx, item) in list.enumerated() {
            let key = canonicalURLKey(item.url)
            if let existing = bestByURL[key] {
                if item.score > existing.item.score {
                    bestByURL[key] = (existing.order, item)
                }
            } else {
                bestByURL[key] = (idx, item)
            }
        }
        return bestByURL.values
            .sorted { lhs, rhs in
                if lhs.item.score != rhs.item.score { return lhs.item.score > rhs.item.score }
                return lhs.order < rhs.order
            }
            .map(\.item)
    }

    private static func deduplicateAndSortFiles(_ list: [FileCandidate]) -> [FileCandidate] {
        var bestByURL: [String: (order: Int, item: FileCandidate)] = [:]
        for (idx, item) in list.enumerated() {
            let key = canonicalURLKey(item.url)
            if let existing = bestByURL[key] {
                if item.score > existing.item.score {
                    bestByURL[key] = (existing.order, item)
                }
            } else {
                bestByURL[key] = (idx, item)
            }
        }
        return bestByURL.values
            .sorted { lhs, rhs in
                if lhs.item.score != rhs.item.score { return lhs.item.score > rhs.item.score }
                return lhs.order < rhs.order
            }
            .map(\.item)
    }

    private static func normalizedHTTPURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let upgraded: String
        if trimmed.lowercased().hasPrefix("http://") {
            upgraded = "https://" + trimmed.dropFirst("http://".count)
        } else if trimmed.lowercased().hasPrefix("https://") {
            upgraded = trimmed
        } else {
            upgraded = "https://\(trimmed)"
        }
        if let direct = URL(string: upgraded) { return direct }
        let safeAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~:/?#[]@!$&'()*+,;=%")
        guard let encoded = upgraded.addingPercentEncoding(withAllowedCharacters: safeAllowed) else { return nil }
        return URL(string: encoded)
    }

    private static func resolveURL(raw: String, baseURL: URL) -> URL? {
        let decoded = raw
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#38;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty,
              !decoded.hasPrefix("#"),
              !decoded.lowercased().hasPrefix("javascript:"),
              !decoded.lowercased().hasPrefix("mailto:"),
              !decoded.lowercased().hasPrefix("tel:"),
              !decoded.lowercased().hasPrefix("data:") else {
            return nil
        }

        let withoutFragment = decoded.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? decoded
        guard !withoutFragment.isEmpty else { return nil }

        let resolved: URL?
        if let direct = URL(string: withoutFragment, relativeTo: baseURL)?.absoluteURL {
            resolved = direct
        } else {
            let safeAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~:/?#[]@!$&'()*+,;=%")
            if let encoded = withoutFragment.addingPercentEncoding(withAllowedCharacters: safeAllowed) {
                resolved = URL(string: encoded, relativeTo: baseURL)?.absoluteURL
            } else {
                resolved = nil
            }
        }
        return resolved.map { upgradeToHTTPSIfNeeded($0) }
    }

    private static func decodeHTML(_ data: Data) -> String? {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    private static func extractAnchorLinks(in html: String, baseURL: URL) -> [(url: URL, text: String)] {
        let pattern = "<a\\b[^>]*href=[\"']([^\"']+)[\"'][^>]*>(.*?)</a>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var out: [(URL, String)] = []
        for m in matches.prefix(600) {
            let href = ns.substring(with: m.range(at: 1))
            let rawText = ns.substring(with: m.range(at: 2))
            let cleanText = stripHTMLTags(rawText)
            if let resolved = resolveURL(raw: href, baseURL: baseURL) {
                out.append((resolved, cleanText))
            }
        }
        return out
    }

    private static func extractEmbeddedResourceURLs(in html: String, baseURL: URL) -> [URL] {
        let patterns = [
            "<(?:iframe|embed)\\b[^>]*src=[\"']([^\"']+)[\"']",
            "<object\\b[^>]*data=[\"']([^\"']+)[\"']"
        ]
        var urls: [URL] = []
        let ns = html as NSString
        for pat in patterns {
            guard let regex = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) else { continue }
            for m in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)).prefix(40) {
                let raw = ns.substring(with: m.range(at: 1))
                if let resolved = resolveURL(raw: raw, baseURL: baseURL) {
                    urls.append(resolved)
                }
            }
        }
        return urls
    }

    private static func extractImageURLs(in html: String, baseURL: URL) -> [(url: URL, alt: String)] {
        let pattern = "<img\\b[^>]*>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let srcRegex = try? NSRegularExpression(pattern: "(?:data-lazy-src|data-src|src)=[\"']([^\"']+)[\"']", options: [.caseInsensitive])
        let srcsetRegex = try? NSRegularExpression(pattern: "srcset=[\"']([^\"',\\s]+)", options: [.caseInsensitive])
        let altRegex = try? NSRegularExpression(pattern: "alt=[\"']([^\"']*)[\"']", options: [.caseInsensitive])
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var out: [(URL, String)] = []
        for m in matches.prefix(120) {
            let fullTag = ns.substring(with: m.range(at: 0))
            let tagNS = fullTag as NSString
            let rawSrc: String?
            if let sm = srcRegex?.firstMatch(in: fullTag, range: NSRange(location: 0, length: tagNS.length)) {
                rawSrc = tagNS.substring(with: sm.range(at: 1))
            } else if let ssm = srcsetRegex?.firstMatch(in: fullTag, range: NSRange(location: 0, length: tagNS.length)) {
                rawSrc = tagNS.substring(with: ssm.range(at: 1))
            } else {
                rawSrc = nil
            }
            guard let src = rawSrc else { continue }
            var alt = ""
            if let altRegex,
               let am = altRegex.firstMatch(in: fullTag, range: NSRange(location: 0, length: tagNS.length)) {
                alt = tagNS.substring(with: am.range(at: 1))
            }
            if let resolved = resolveURL(raw: src, baseURL: baseURL) {
                out.append((resolved, alt))
            }
        }
        return out
    }

    private static func stripHTMLTags(_ html: String) -> String {
        var cleaned = html
        let stripBlocks = [
            "<!--[\\s\\S]*?-->",
            "<script[^>]*>[\\s\\S]*?</script>",
            "<style[^>]*>[\\s\\S]*?</style>",
            "<noscript[^>]*>[\\s\\S]*?</noscript>",
            "<(nav|header|footer|aside)\\b[^>]*>[\\s\\S]*?</\\1>"
        ]
        for pat in stripBlocks {
            if let r = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) {
                cleaned = r.stringByReplacingMatches(in: cleaned, range: NSRange(location: 0, length: (cleaned as NSString).length), withTemplate: " ")
            }
        }
        if let cellRegex = try? NSRegularExpression(pattern: "</?(?:td|th)\\b[^>]*>", options: [.caseInsensitive]) {
            cleaned = cellRegex.stringByReplacingMatches(in: cleaned, range: NSRange(location: 0, length: (cleaned as NSString).length), withTemplate: " | ")
        }
        if let blockEndRegex = try? NSRegularExpression(pattern: "<(?:br\\s*/?|/(?:tr|p|li|div|h[1-6]))[^>]*>", options: [.caseInsensitive]) {
            cleaned = blockEndRegex.stringByReplacingMatches(in: cleaned, range: NSRange(location: 0, length: (cleaned as NSString).length), withTemplate: "\n")
        }
        if let tagRegex = try? NSRegularExpression(pattern: "<[^>]+>", options: []) {
            cleaned = tagRegex.stringByReplacingMatches(in: cleaned, range: NSRange(location: 0, length: (cleaned as NSString).length), withTemplate: " ")
        }
        let entities: [(String, String)] = [
            ("&nbsp;", " "), ("&#160;", " "), ("&amp;", "&"),
            ("&eacute;", "é"), ("&Eacute;", "É"), ("&egrave;", "è"), ("&Egrave;", "È"),
            ("&ecirc;", "ê"), ("&euml;", "ë"), ("&agrave;", "à"), ("&acirc;", "â"),
            ("&ccedil;", "ç"), ("&ocirc;", "ô"), ("&oelig;", "œ"), ("&OElig;", "Œ"),
            ("&ugrave;", "ù"), ("&ucirc;", "û"), ("&icirc;", "î"), ("&iuml;", "ï"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&#8217;", "'"),
            ("&rsquo;", "'"), ("&lsquo;", "'"), ("&ldquo;", "\""), ("&rdquo;", "\""),
            ("&laquo;", "\""), ("&raquo;", "\""), ("&ndash;", "-"), ("&mdash;", "-"),
            ("&deg;", "°")
        ]
        for (k, v) in entities {
            cleaned = cleaned.replacingOccurrences(of: k, with: v)
        }
        let lines = cleaned
            .components(separatedBy: .newlines)
            .map { line in
                line.components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
            }
            .filter { !$0.isEmpty && $0 != "|" }
        return lines.joined(separator: "\n")
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
