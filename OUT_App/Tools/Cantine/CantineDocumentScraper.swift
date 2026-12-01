import Foundation
import PDFKit
import UIKit
import Vision

/// Extracteur web, Mon Bureau Numérique, PDFKit et OCR Vision pour retrouver les menus de cantine du même secteur.
enum CantineDocumentScraper {
    private static let fastSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 18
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

    /// Recherche les menus du lycée/collège choisi ET des autres lycées/collèges du même secteur (code postal / commune / rayon 35 km).
    static func discoverMenuDocuments(
        for school: SchoolSuggestion?,
        nearbySchools: [SchoolSuggestion] = [],
        areaHint: String? = nil,
        customURLString: String?,
        lastMealHint: String?,
        onProgress: @MainActor @Sendable (String) -> Void
    ) async -> [CantineExtractedDocument] {
        var collectedDocs: [CantineExtractedDocument] = []
        var visitedPageURLs: Set<String> = []
        var visitedFileURLs: Set<String> = []
        var level1Pages: [PageCandidate] = []
        var level2Pages: [PageCandidate] = []
        var candidateFiles: [FileCandidate] = []

        if let rawCustom = customURLString?.trimmingCharacters(in: .whitespacesAndNewlines),
           let customURL = normalizedHTTPURL(from: rawCustom) {
            await onProgress("Analyse du lien personnalisé / Mon Bureau Numérique...")
            if looksLikeDirectFileURL(customURL) {
                candidateFiles.append(FileCandidate(url: customURL, score: 300, label: customURL.lastPathComponent, school: school, isPrimarySchool: true))
            } else {
                level1Pages.append(PageCandidate(url: customURL, score: 300, label: "Lien personnalisé", school: school, isPrimarySchool: true))
            }
        }

        // 1. Site officiel de l'établissement sélectionné (si ce n'est pas juste un secteur)
        if let school, let siteURL = school.normalizedWebsiteURL {
            level1Pages.append(PageCandidate(url: siteURL, score: 150, label: school.name, school: school, isPrimarySchool: true))
            let commonSlugs = [
                "/l-etablissement/restauration-scolaire/",
                "/vie-de-l-etablissement/service-de-restauration/",
                "/restauration",
                "/cantine",
                "/menus"
            ]
            for slug in commonSlugs {
                if let sub = URL(string: slug, relativeTo: siteURL)?.absoluteURL {
                    level2Pages.append(PageCandidate(url: sub, score: 115, label: "\(school.name) • \(slug)", school: school, isPrimarySchool: true))
                }
            }
        }

        // 2. Sites officiels / Mon Bureau Numérique des lycées et collèges du même endroit
        let nearbyWithWeb = nearbySchools.filter { $0.normalizedWebsiteURL != nil }.prefix(8)
        for neighbor in nearbyWithWeb {
            guard let siteURL = neighbor.normalizedWebsiteURL else { continue }
            let distPenalty = Int(min(neighbor.distanceKm ?? 15, 35))
            level1Pages.append(PageCandidate(
                url: siteURL,
                score: 120 - distPenalty,
                label: neighbor.name,
                school: neighbor,
                isPrimarySchool: false
            ))
        }

        // 3. Recherche web DuckDuckGo ciblant l'établissement ET le même secteur / code postal
        let sectorDisplay = areaHint?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? [school?.postalCode, school?.city].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        if !nearbyWithWeb.isEmpty && !sectorDisplay.isEmpty {
            await onProgress("Exploration de \(nearbyWithWeb.count) lycées et collèges du secteur \(sectorDisplay)...")
        } else if let school {
            await onProgress("Recherche en ligne pour \(school.name)...")
        } else {
            await onProgress("Recherche en ligne des menus du secteur...")
        }

        let searchQueries = buildSearchQueries(
            school: school,
            nearbySchools: Array(nearbySchools),
            areaHint: areaHint,
            lastMealHint: lastMealHint
        )
        let webHits = await fetchDuckDuckGoResults(queries: searchQueries)
        for hit in webHits {
            let matchedSchool = matchingSchool(for: hit.url, primary: school, nearby: nearbySchools)
            let isPrimary = matchedSchool?.id == school?.id && school != nil && !(school?.isSectorSearchAnchor ?? false)
            let s = scoreURLAndTitle(
                url: hit.url,
                title: hit.title,
                school: matchedSchool ?? school,
                isPrimarySchool: isPrimary,
                lastMealHint: lastMealHint
            )
            if looksLikeDirectFileURL(hit.url) {
                candidateFiles.append(FileCandidate(url: hit.url, score: s + 40, label: hit.title, school: matchedSchool ?? school, isPrimarySchool: isPrimary))
            } else {
                level2Pages.append(PageCandidate(url: hit.url, score: s, label: hit.title, school: matchedSchool ?? school, isPrimarySchool: isPrimary))
            }
        }

        // 4. Niveau 1 : Explore les pages d'accueil (établissement + voisins du même endroit) pour trouver les vraies rubriques "Restauration / Menus"
        let sortedLevel1 = deduplicateAndSortPages(level1Pages).prefix(10)
        if !sortedLevel1.isEmpty {
            await onProgress("Repérage des pages restauration / Mon Bureau Numérique...")
            await withTaskGroup(of: (CantineExtractedDocument?, [PageCandidate], [FileCandidate]).self) { group in
                for item in sortedLevel1 where visitedPageURLs.insert(canonicalURLKey(item.url)).inserted {
                    group.addTask {
                        await fetchHTMLPageAndDiscoverResources(item: item, lastMealHint: lastMealHint)
                    }
                }
                for await (doc, subpages, files) in group {
                    if let doc {
                        collectedDocs.append(doc)
                    }
                    level2Pages.append(contentsOf: subpages)
                    candidateFiles.append(contentsOf: files)
                }
            }
        }

        // 5. Niveau 2 : Explore les sous-pages découvertes (/restauration-scolaire, cuisine centrale, articles menu...) pour récupérer les PDFs et captures
        let sortedLevel2 = deduplicateAndSortPages(level2Pages)
            .filter { !visitedPageURLs.contains(canonicalURLKey($0.url)) }
            .prefix(12)
        if !sortedLevel2.isEmpty {
            await onProgress("Lecture des pages menus trouvées dans le secteur (\(sortedLevel2.count))...")
            await withTaskGroup(of: (CantineExtractedDocument?, [PageCandidate], [FileCandidate]).self) { group in
                for item in sortedLevel2 where visitedPageURLs.insert(canonicalURLKey(item.url)).inserted {
                    group.addTask {
                        await fetchHTMLPageAndDiscoverResources(item: item, lastMealHint: lastMealHint)
                    }
                }
                for await (doc, _, files) in group {
                    if let doc {
                        collectedDocs.append(doc)
                    }
                    candidateFiles.append(contentsOf: files)
                }
            }
        }

        // 6. Télécharge, extrait PDFKit et applique l'OCR Vision iOS sur les meilleurs PDFs et images de menus du secteur
        let sortedFiles = deduplicateAndSortFiles(candidateFiles)
            .filter { $0.score > -10 && !visitedFileURLs.contains(canonicalURLKey($0.url)) }
            .prefix(8)
        if !sortedFiles.isEmpty {
            await onProgress("Extraction PDF et lecture OCR des menus (\(sortedFiles.count))...")
            await withTaskGroup(of: CantineExtractedDocument?.self) { group in
                for item in sortedFiles where visitedFileURLs.insert(canonicalURLKey(item.url)).inserted {
                    group.addTask {
                        await downloadAndExtractResource(item: item, lastMealHint: lastMealHint)
                    }
                }
                for await doc in group {
                    if let doc {
                        collectedDocs.append(doc)
                    }
                }
            }
        }

        // 7. Re-classe tous les documents selon correspondance exacte du dernier repas + proximité du secteur + fraîcheur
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

        return Array(reranked.prefix(10))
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
        nearbySchools: [SchoolSuggestion],
        areaHint: String?,
        lastMealHint: String?
    ) -> [String] {
        var queries: [String] = []
        let cleanMeal = lastMealHint?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let school, !school.isSectorSearchAnchor {
            queries.append("menu cantine \"\(school.name)\" \(school.city) monbureaunumerique OR pdf")
        }

        let postal = school?.postalCode.nilIfEmpty
            ?? nearbySchools.first?.postalCode.nilIfEmpty
            ?? SchoolDirectoryService.extractPostalCode(from: areaHint ?? "")
        let primaryCity = (school?.city.nilIfEmpty ?? nearbySchools.first?.city.nilIfEmpty ?? "")

        if let postal, !postal.isEmpty {
            let cityPart = primaryCity.isEmpty ? "" : "\"\(primaryCity)\" OR "
            queries.append("menu cantine \(cityPart)\"\(postal)\" monbureaunumerique OR \"cuisine centrale\" OR pdf")
        } else if !primaryCity.isEmpty {
            queries.append("menu cantine lycee college \"\(primaryCity)\" monbureaunumerique OR pdf")
        }

        if let meal = cleanMeal, meal.count >= 3 {
            let place = !primaryCity.isEmpty ? primaryCity : (postal ?? school?.name ?? "")
            queries.append("menu cantine \"\(meal)\" \(place)")
        }

        return Array(queries.prefix(3))
    }

    private static func fetchDuckDuckGoResults(queries: [String]) async -> [(url: URL, title: String)] {
        var allHits: [(url: URL, title: String)] = []
        await withTaskGroup(of: [(URL, String)].self) { group in
            for q in queries {
                group.addTask {
                    await queryDuckDuckGoHTML(q)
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
              (200...299).contains(http.statusCode),
              let html = decodeHTML(data) else {
            return []
        }

        let links = extractAnchorLinks(in: html, baseURL: url)
        var results: [(URL, String)] = []
        for link in links {
            let resolved = unwrapDuckDuckGoURL(link.url)
            let host = resolved.host?.lowercased() ?? ""
            guard !host.isEmpty,
                  !host.contains("duckduckgo.com"),
                  let scheme = resolved.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                continue
            }
            results.append((resolved, link.text.isEmpty ? resolved.lastPathComponent : link.text))
        }
        return Array(results.prefix(10))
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

    // MARK: - Exploration HTML à 2 niveaux (y compris Mon Bureau Numérique)

    private static func fetchHTMLPageAndDiscoverResources(
        item: PageCandidate,
        lastMealHint: String?
    ) async -> (CantineExtractedDocument?, [PageCandidate], [FileCandidate]) {
        var req = URLRequest(url: item.url)
        req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await fastSession.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return (nil, [], [])
        }

        let schoolName = item.school?.name
        let locLabel = locationLabel(for: item.school)
        let resolvedTitle = extractFilename(from: http) ?? item.label

        if isPDFResponse(data: data, http: http, url: item.url) {
            let pdfDoc = buildDocumentFromPDFData(
                data: data,
                title: resolvedTitle,
                sourceURLString: item.url.absoluteString,
                sourceSchoolName: schoolName,
                sourceLocationLabel: locLabel,
                baseScore: item.score + 50
            )
            return (pdfDoc, [], [])
        }

        if isImageResponse(data: data, http: http), data.count >= 12_000,
           let img = UIImage(data: data),
           let jpeg = img.jpegData(compressionQuality: 0.72) {
            let doc = buildDocumentFromImageData(
                jpeg,
                title: resolvedTitle,
                sourceURLString: item.url.absoluteString,
                sourceSchoolName: schoolName,
                sourceLocationLabel: locLabel,
                baseScore: item.score + 35
            )
            return (doc, [], [])
        }

        guard data.count <= 2_500_000, let html = decodeHTML(data) else {
            return (nil, [], [])
        }

        let links = extractAnchorLinks(in: html, baseURL: item.url)
        var discoveredSubpages: [PageCandidate] = []
        var discoveredFiles: [FileCandidate] = []
        let pageHost = item.url.host?.lowercased()

        for link in links {
            let hrefLower = link.url.absoluteString.lowercased()
            let textLower = link.text.lowercased().folding(options: .diacriticInsensitive, locale: .current)
            let combined = hrefLower + " " + textLower

            if looksLikeNoiseLink(combined) { continue }

            let fileScore = scoreURLAndTitle(
                url: link.url,
                title: link.text,
                school: item.school,
                isPrimarySchool: item.isPrimarySchool,
                lastMealHint: lastMealHint
            )

            if looksLikeDirectFileURL(link.url) {
                let label = link.text.isEmpty ? link.url.lastPathComponent : link.text
                discoveredFiles.append(FileCandidate(
                    url: link.url,
                    score: fileScore + 55,
                    label: label,
                    school: item.school,
                    isPrimarySchool: item.isPrimarySchool
                ))
            } else if looksLikeMenuSubpage(combined: combined) {
                // Reste sur le même domaine scolaire ou ENT pour explorer la vraie rubrique restauration
                let linkHost = link.url.host?.lowercased()
                let sameDomain = (pageHost != nil && linkHost == pageHost) || (linkHost?.contains("monbureaunumerique") == true)
                if sameDomain || fileScore >= 70 {
                    let subTitle = link.text.isEmpty ? link.url.lastPathComponent : "\(item.school?.name ?? item.label) • \(link.text)"
                    discoveredSubpages.append(PageCandidate(
                        url: link.url,
                        score: fileScore + 25,
                        label: subTitle,
                        school: item.school,
                        isPrimarySchool: item.isPrimarySchool
                    ))
                }
            }
        }

        // Détecte aussi les images de menus directement intégrées dans l'article (fréquent sur Mon Bureau Numérique / Cuisine Centrale)
        let pageLooksMenu = looksLikeMenuSubpage(combined: (item.url.absoluteString + " " + item.label).lowercased().folding(options: .diacriticInsensitive, locale: .current))
        for img in extractImageURLs(in: html, baseURL: item.url) {
            let imgLower = (img.url.absoluteString + " " + img.alt).lowercased().folding(options: .diacriticInsensitive, locale: .current)
            if looksLikeImageAssetNoise(imgLower) { continue }
            let isMenuImg = (pageLooksMenu && imgLower.contains("lecturefichiergw"))
                || imgLower.contains("menu")
                || imgLower.contains("cantine")
                || imgLower.contains("cuisine")
                || imgLower.contains("repas")
                || imgLower.contains("semaine")
            if isMenuImg {
                let title = img.alt.isEmpty ? "Image menu (\(item.school?.name ?? item.label))" : img.alt
                let bonus = imgLower.contains("menu") || imgLower.contains("cuisine") ? 90 : 50
                discoveredFiles.append(FileCandidate(
                    url: img.url,
                    score: (item.isPrimarySchool ? 100 : 75) + bonus,
                    label: title,
                    school: item.school,
                    isPrimarySchool: item.isPrimarySchool
                ))
            }
        }

        let plainText = stripHTMLTags(html)
        let htmlDoc: CantineExtractedDocument?
        if plainText.count >= 120 {
            let looksRelevantHTML = pageLooksMenu || computeContentMatchScore(title: item.label, text: plainText, lastMealHint: lastMealHint, isPDFOrImage: false) > 0
            if looksRelevantHTML {
                htmlDoc = CantineExtractedDocument(
                    title: item.label,
                    sourceURLString: item.url.absoluteString,
                    isPDF: false,
                    content: .text(String(plainText.prefix(7500))),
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

        return (htmlDoc, discoveredSubpages, discoveredFiles)
    }

    private static func downloadAndExtractResource(
        item: FileCandidate,
        lastMealHint: String?
    ) async -> CantineExtractedDocument? {
        var req = URLRequest(url: item.url)
        req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await fastSession.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              data.count > 100 && data.count <= 10_000_000 else {
            return nil
        }

        let realName = extractFilename(from: http)
        let title = realName.map { clean -> String in
            if let sName = item.school?.name, !clean.localizedCaseInsensitiveContains(sName) {
                return "\(clean) (\(sName))"
            }
            return clean
        } ?? item.label

        // Pénalise fortement si le vrai nom téléchargé via lectureFichiergw est "Allergènes" ou "Tarifs"
        let lowerTitle = title.lowercased().folding(options: .diacriticInsensitive, locale: .current)
        var adjustedScore = item.score
        if lowerTitle.contains("allergen") || lowerTitle.contains("tarif") || lowerTitle.contains("reglement") {
            adjustedScore -= 140
        }
        if lowerTitle.contains("menu") || lowerTitle.contains("cuisine centrale") {
            adjustedScore += 60
        }

        let schoolName = item.school?.name
        let locLabel = locationLabel(for: item.school)

        if isPDFResponse(data: data, http: http, url: item.url) {
            return buildDocumentFromPDFData(
                data: data,
                title: title,
                sourceURLString: item.url.absoluteString,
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
           let jpeg = uiImg.jpegData(compressionQuality: 0.75) {
            return buildDocumentFromImageData(
                jpeg,
                title: title,
                sourceURLString: item.url.absoluteString,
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
        let textLimit = min(pdf.pageCount, 10)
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

        // PDF scanné / hybride / Canva -> rendu haute lisibilité + OCR natif Vision trié par lignes/colonnes (fr-FR)
        var images: [Data] = []
        let imageLimit = min(pdf.pageCount, 4)
        for idx in 0..<imageLimit {
            guard let page = pdf.page(at: idx) else { continue }
            let thumb = page.thumbnail(of: CGSize(width: 1650, height: 2330), for: .mediaBox)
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
        if lowerURL.contains("monbureaunumerique") { score += 50 }
        if lowerURL.contains("lecturefichiergw") { score += 45 }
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

        score += computeLastMealBonus(in: combined, lastMealHint: lastMealHint)
        return score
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

        // Bonus semaine / mois courant
        let monthFormatter = DateFormatter()
        monthFormatter.locale = Locale(identifier: "fr_FR")
        monthFormatter.dateFormat = "MMMM"
        let currentMonth = monthFormatter.string(from: Date()).lowercased().folding(options: .diacriticInsensitive, locale: .current)
        let shortMonth = String(currentMonth.prefix(4))
        let yearStr = String(Calendar.current.component(.year, from: Date()))

        if (normTitle.contains(currentMonth) || normTitle.contains(shortMonth)) && normTitle.contains(yearStr) {
            score += 55
        } else if normText.contains(currentMonth) && normText.contains(yearStr) {
            score += 35
        }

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
        return lower.contains("lecturefichiergw")
            || lower.contains("id_fichier=")
            || lower.contains(".pdf?")
    }

    private static func looksLikeMenuSubpage(combined: String) -> Bool {
        let keys = ["menu", "cantine", "restaur", "self", "cuisine", "repas", "semaine", "dejeuner", "intendance"]
        return keys.contains { combined.contains($0) }
    }

    private static func looksLikeNoiseLink(_ combined: String) -> Bool {
        let noise = ["mailto:", "tel:", "javascript:", "login", "cas/", "idp/", "connect", "facebook", "twitter", "instagram", "youtube", "mentions-legales", "cookies"]
        return noise.contains { combined.contains($0) }
    }

    private static func looksLikeImageAssetNoise(_ lower: String) -> Bool {
        let skip = ["logo", "favicon", "avatar", "bandeau", "header", "footer", "sprite", "icon", "region", "grandest", "academie", "ministere", "drapeau"]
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

    private static func canonicalURLKey(_ url: URL) -> String {
        var str = url.absoluteString
        if str.hasSuffix("/") && url.path.count > 1 {
            str.removeLast()
        }
        return str
    }

    private static func deduplicateAndSortPages(_ list: [PageCandidate]) -> [PageCandidate] {
        var bestByURL: [String: PageCandidate] = [:]
        for item in list {
            let key = canonicalURLKey(item.url)
            if let existing = bestByURL[key] {
                if item.score > existing.score { bestByURL[key] = item }
            } else {
                bestByURL[key] = item
            }
        }
        return bestByURL.values.sorted { $0.score > $1.score }
    }

    private static func deduplicateAndSortFiles(_ list: [FileCandidate]) -> [FileCandidate] {
        var bestByURL: [String: FileCandidate] = [:]
        for item in list {
            let key = canonicalURLKey(item.url)
            if let existing = bestByURL[key] {
                if item.score > existing.score { bestByURL[key] = item }
            } else {
                bestByURL[key] = item
            }
        }
        return bestByURL.values.sorted { $0.score > $1.score }
    }

    private static func normalizedHTTPURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let prefixed = (trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://"))
            ? trimmed
            : "https://\(trimmed)"
        return URL(string: prefixed)
    }

    private static func decodeHTML(_ data: Data) -> String? {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    private static func extractAnchorLinks(in html: String, baseURL: URL) -> [(url: URL, text: String)] {
        let pattern = "<a\\b[^>]*href=[\"']([^\"'#]+)[\"'][^>]*>(.*?)</a>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var out: [(URL, String)] = []
        for m in matches.prefix(160) {
            let href = ns.substring(with: m.range(at: 1))
                .replacingOccurrences(of: "&amp;", with: "&")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rawText = ns.substring(with: m.range(at: 2))
            let cleanText = stripHTMLTags(rawText)
            if let resolved = URL(string: href, relativeTo: baseURL)?.absoluteURL {
                out.append((resolved, cleanText))
            }
        }
        return out
    }

    private static func extractImageURLs(in html: String, baseURL: URL) -> [(url: URL, alt: String)] {
        let pattern = "<img\\b[^>]*src=[\"']([^\"']+)[\"'][^>]*>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let altRegex = try? NSRegularExpression(pattern: "alt=[\"']([^\"']*)[\"']", options: [.caseInsensitive])
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var out: [(URL, String)] = []
        for m in matches.prefix(50) {
            let fullTag = ns.substring(with: m.range(at: 0))
            let src = ns.substring(with: m.range(at: 1))
                .replacingOccurrences(of: "&amp;", with: "&")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var alt = ""
            if let altRegex,
               let am = altRegex.firstMatch(in: fullTag, range: NSRange(location: 0, length: (fullTag as NSString).length)) {
                alt = (fullTag as NSString).substring(with: am.range(at: 1))
            }
            if let resolved = URL(string: src, relativeTo: baseURL)?.absoluteURL {
                out.append((resolved, alt))
            }
        }
        return out
    }

    private static func stripHTMLTags(_ html: String) -> String {
        var cleaned = html
        let stripBlocks = ["<script[^>]*>[\\s\\S]*?</script>", "<style[^>]*>[\\s\\S]*?</style>"]
        for pat in stripBlocks {
            if let r = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) {
                cleaned = r.stringByReplacingMatches(in: cleaned, range: NSRange(location: 0, length: (cleaned as NSString).length), withTemplate: " ")
            }
        }
        if let tagRegex = try? NSRegularExpression(pattern: "<[^>]+>", options: []) {
            cleaned = tagRegex.stringByReplacingMatches(in: cleaned, range: NSRange(location: 0, length: (cleaned as NSString).length), withTemplate: " ")
        }
        let entities: [(String, String)] = [
            ("&nbsp;", " "), ("&amp;", "&"), ("&eacute;", "é"), ("&egrave;", "è"),
            ("&ecirc;", "ê"), ("&agrave;", "à"), ("&ccedil;", "ç"), ("&quot;", "\""),
            ("&#39;", "'"), ("&rsquo;", "'"), ("&laquo;", "\""), ("&raquo;", "\"")
        ]
        for (k, v) in entities {
            cleaned = cleaned.replacingOccurrences(of: k, with: v)
        }
        return cleaned
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
