import Foundation
import PDFKit
import UIKit

/// Extracteur web et PDFKit pour retrouver les menus de cantine sur les sites de lycée, Mon Bureau Numérique et DuckDuckGo.
enum CantineDocumentScraper {
    private static let fastSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 16
        cfg.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: cfg)
    }()

    private static let browserUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    /// Recherche automatiquement des menus (pages HTML + fichiers PDF) sur Internet et le site de l'établissement.
    static func discoverMenuDocuments(
        for school: SchoolSuggestion?,
        customURLString: String?,
        lastMealHint: String?,
        onProgress: @MainActor @Sendable (String) -> Void
    ) async -> [CantineExtractedDocument] {
        var collectedDocs: [CantineExtractedDocument] = []
        var visitedURLs: Set<String> = []
        var candidateSubpages: [(url: URL, score: Int, label: String)] = []
        var candidatePDFs: [(url: URL, score: Int, label: String)] = []

        if let rawCustom = customURLString?.trimmingCharacters(in: .whitespacesAndNewlines),
           let customURL = normalizedHTTPURL(from: rawCustom) {
            await onProgress("Analyse du lien personnalisé / Mon Bureau Numérique...")
            if customURL.pathExtension.lowercased() == "pdf" {
                candidatePDFs.append((customURL, 200, customURL.lastPathComponent))
            } else {
                candidateSubpages.append((customURL, 200, "Lien personnalisé"))
            }
        }

        if let school {
            if let siteURL = school.normalizedWebsiteURL {
                candidateSubpages.append((siteURL, 90, school.name))
                let commonSlugs = ["/restauration", "/cantine", "/menus", "/la-restauration", "/self"]
                for slug in commonSlugs {
                    if let sub = URL(string: slug, relativeTo: siteURL)?.absoluteURL {
                        candidateSubpages.append((sub, 75, slug))
                    }
                }
            }

            await onProgress("Recherche en ligne pour \(school.name)...")
            let searchQueries = buildSearchQueries(for: school, lastMealHint: lastMealHint)
            let webHits = await fetchDuckDuckGoResults(queries: searchQueries)
            for hit in webHits {
                let s = scoreURLAndTitle(url: hit.url, title: hit.title, school: school)
                if hit.url.pathExtension.lowercased() == "pdf" {
                    candidatePDFs.append((hit.url, s + 50, hit.title))
                } else {
                    candidateSubpages.append((hit.url, s, hit.title))
                }
            }
        }

        // 1. Explore les meilleures pages web (jusqu'à 5 pages en parallèle) pour extraire texte + liens PDF
        let sortedPages = deduplicateAndSort(candidateSubpages).prefix(5)
        if !sortedPages.isEmpty {
            await onProgress("Exploration des pages lycée et Mon Bureau Numérique...")
            await withTaskGroup(of: (CantineExtractedDocument?, [(URL, Int, String)]).self) { group in
                for item in sortedPages where visitedURLs.insert(item.url.absoluteString).inserted {
                    group.addTask {
                        await fetchHTMLPageAndDiscoverLinks(url: item.url, title: item.label, school: school)
                    }
                }
                for await (doc, discoveredPDFs) in group {
                    if let doc {
                        collectedDocs.append(doc)
                    }
                    candidatePDFs.append(contentsOf: discoveredPDFs)
                }
            }
        }

        // 2. Télécharge et extrait via PDFKit les meilleurs PDFs découverts (jusqu'à 4 PDFs en parallèle)
        let sortedPDFs = deduplicateAndSort(candidatePDFs).prefix(4)
        if !sortedPDFs.isEmpty {
            await onProgress("Lecture PDFKit des menus PDF trouvés (\(sortedPDFs.count))...")
            await withTaskGroup(of: CantineExtractedDocument?.self) { group in
                for item in sortedPDFs where visitedURLs.insert(item.url.absoluteString).inserted {
                    group.addTask {
                        await downloadAndExtractPDF(url: item.url, title: item.label)
                    }
                }
                for await pdfDoc in group {
                    if let pdfDoc {
                        collectedDocs.insert(pdfDoc, at: 0)
                    }
                }
            }
        }

        return collectedDocs
    }

    static func extractLocalPDF(at url: URL) throws -> CantineExtractedDocument {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        let data = try Data(contentsOf: url)
        guard let doc = buildDocumentFromPDFData(data: data, title: url.lastPathComponent, sourceURLString: nil) else {
            throw NSError(
                domain: "CantinePDF",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Impossible de lire ce fichier PDF."]
            )
        }
        return doc
    }

    static func buildDocumentFromImageData(_ imageData: Data, title: String) -> CantineExtractedDocument {
        CantineExtractedDocument(
            title: title,
            sourceURLString: nil,
            isPDF: false,
            content: .images([imageData])
        )
    }

    // MARK: - Helpers internes

    private static func buildSearchQueries(for school: SchoolSuggestion, lastMealHint: String?) -> [String] {
        var queries = [
            "menu cantine restauration \"\(school.name)\" \(school.city)",
            "menu self \(school.name) \(school.city) monbureaunumerique OR pdf"
        ]
        if let meal = lastMealHint?.trimmingCharacters(in: .whitespacesAndNewlines), meal.count >= 3 {
            queries.append("menu cantine \(school.name) \"\(meal)\"")
        }
        return Array(queries.prefix(2))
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

    private static func fetchHTMLPageAndDiscoverLinks(
        url: URL,
        title: String,
        school: SchoolSuggestion?
    ) async -> (CantineExtractedDocument?, [(URL, Int, String)]) {
        var req = URLRequest(url: url)
        req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await fastSession.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return (nil, [])
        }

        // Si le lien redirige directement vers un PDF, on l'extrait tout de suite
        let mime = http.mimeType?.lowercased() ?? ""
        if mime.contains("pdf") || url.pathExtension.lowercased() == "pdf" {
            let pdfDoc = buildDocumentFromPDFData(data: data, title: title, sourceURLString: url.absoluteString)
            return (pdfDoc, [])
        }

        guard data.count <= 2_500_000, let html = decodeHTML(data) else {
            return (nil, [])
        }

        let links = extractAnchorLinks(in: html, baseURL: url)
        var discoveredPDFs: [(URL, Int, String)] = []
        for link in links {
            let hrefLower = link.url.absoluteString.lowercased()
            let textLower = link.text.lowercased()
            let looksMenu = hrefLower.contains("menu") || hrefLower.contains("cantine")
                || hrefLower.contains("restauration") || hrefLower.contains("self")
                || textLower.contains("menu") || textLower.contains("cantine")
                || textLower.contains("restauration") || textLower.contains("semaine")
            if hrefLower.hasSuffix(".pdf") || hrefLower.contains(".pdf?") || (looksMenu && link.url.pathExtension.lowercased() == "pdf") {
                let s = scoreURLAndTitle(url: link.url, title: link.text, school: school) + (looksMenu ? 60 : 15)
                discoveredPDFs.append((link.url, s, link.text.isEmpty ? link.url.lastPathComponent : link.text))
            }
        }

        let plainText = stripHTMLTags(html)
        guard plainText.count >= 80 else {
            return (nil, discoveredPDFs)
        }

        let doc = CantineExtractedDocument(
            title: title,
            sourceURLString: url.absoluteString,
            isPDF: false,
            content: .text(String(plainText.prefix(7500)))
        )
        return (doc, discoveredPDFs)
    }

    private static func downloadAndExtractPDF(url: URL, title: String) async -> CantineExtractedDocument? {
        var req = URLRequest(url: url)
        req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await fastSession.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              data.count > 100 && data.count <= 10_000_000 else {
            return nil
        }

        return buildDocumentFromPDFData(data: data, title: title, sourceURLString: url.absoluteString)
    }

    private static func buildDocumentFromPDFData(data: Data, title: String, sourceURLString: String?) -> CantineExtractedDocument? {
        guard let pdf = PDFDocument(data: data), pdf.pageCount > 0 else {
            return nil
        }

        var pageTexts: [String] = []
        let textLimit = min(pdf.pageCount, 8)
        for idx in 0..<textLimit {
            if let pageStr = pdf.page(at: idx)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
               !pageStr.isEmpty {
                pageTexts.append("--- Page \(idx + 1) ---\n\(pageStr)")
            }
        }

        let combinedText = pageTexts.joined(separator: "\n\n")
        if combinedText.count >= 60 {
            return CantineExtractedDocument(
                title: title,
                sourceURLString: sourceURLString,
                isPDF: true,
                content: .text(String(combinedText.prefix(12_000)))
            )
        }

        // PDF scanné / Canva sans couche texte -> rendu en images JPEG pour l'IA Vision
        var images: [Data] = []
        let imageLimit = min(pdf.pageCount, 3)
        for idx in 0..<imageLimit {
            guard let page = pdf.page(at: idx) else { continue }
            let thumb = page.thumbnail(of: CGSize(width: 1100, height: 1550), for: .mediaBox)
            if let jpeg = thumb.jpegData(compressionQuality: 0.72) {
                images.append(jpeg)
            }
        }
        guard !images.isEmpty else { return nil }

        return CantineExtractedDocument(
            title: title,
            sourceURLString: sourceURLString,
            isPDF: true,
            content: .images(images)
        )
    }

    private static func scoreURLAndTitle(url: URL, title: String, school: SchoolSuggestion?) -> Int {
        let lowerURL = url.absoluteString.lowercased()
        let lowerTitle = title.lowercased()
        var score = 0
        if lowerURL.contains("monbureaunumerique") { score += 55 }
        if let host = school?.normalizedWebsiteURL?.host?.lowercased(), lowerURL.contains(host) { score += 50 }
        if lowerURL.contains(".pdf") { score += 35 }
        for kw in ["menu", "cantine", "restauration", "self", "semaine", "repas"] {
            if lowerURL.contains(kw) { score += 25 }
            if lowerTitle.contains(kw) { score += 20 }
        }
        if let city = school?.city.lowercased(), !city.isEmpty, (lowerURL.contains(city) || lowerTitle.contains(city)) {
            score += 20
        }
        return score
    }

    private static func deduplicateAndSort(_ list: [(url: URL, score: Int, label: String)]) -> [(url: URL, score: Int, label: String)] {
        var bestByURL: [String: (url: URL, score: Int, label: String)] = [:]
        for item in list {
            let key = item.url.absoluteString
            if let existing = bestByURL[key] {
                if item.score > existing.score {
                    bestByURL[key] = item
                }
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
        for m in matches.prefix(120) {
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
