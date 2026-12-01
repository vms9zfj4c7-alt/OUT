import Foundation
import Security

/// Erreurs explicites liées au fournisseur d'API IA de l'outil Cantine.
enum CantineAIError: LocalizedError {
    case missingAPIKey
    case invalidEndpoint
    case httpError(Int, String)
    case emptyResponse
    case unreadableMenuJSON(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Aucune clé API IA configurée. Ajoute ta clé OpenAI, Gemini, Groq ou Mistral dans Réglages IA."
        case .invalidEndpoint:
            return "L'adresse URL de l'API IA est invalide."
        case .httpError(let code, let detail):
            if code == 401 || code == 403 {
                return "Clé API IA refusée (HTTP \(code)). Vérifie ta clé ou tes droits d'accès."
            }
            if code == 429 {
                return "Quota ou limite de requêtes de l'API IA dépassée (HTTP 429)."
            }
            return "Erreur API IA (HTTP \(code)) : \(detail)"
        case .emptyResponse:
            return "L'API IA a renvoyé une réponse vide."
        case .unreadableMenuJSON(let snippet):
            return "Impossible de structurer le menu retourné par l'IA (\(snippet))."
        }
    }
}

/// Stockage sécurisé de la clé API IA dans le Trousseau iOS (Keychain).
enum CantineKeychainStore {
    private static let service = "com.out.app.cantine"
    private static let account = "ai_api_key"

    static func loadAPIKey() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else {
            return ""
        }
        return key
    }

    static func saveAPIKey(_ key: String) {
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
        deleteAPIKey()
        guard !clean.isEmpty, let data = clean.data(using: .utf8) else { return }

        let attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: data
        ]
        _ = SecItemAdd(attrs as CFDictionary, nil)
    }

    static func deleteAPIKey() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Client IA multi-fournisseurs (Gemini, OpenAI, Groq, Mistral, API compatible) extrayant et calibrant les menus.
enum CantineAIService {
    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 35
        cfg.timeoutIntervalForResource = 55
        return URLSession(configuration: cfg)
    }()

    private struct RawAIResponsePayload: Decodable {
        let schoolName: String?
        let matchedViaSchool: String?
        let sourceTitle: String?
        let sourceURL: String?
        let weekSummary: String?
        let explanation: String?
        let days: [RawDayMenu]?

        enum CodingKeys: String, CodingKey {
            case schoolName = "etablissement"
            case matchedViaSchool = "etablissement_source"
            case sourceTitle = "source_titre"
            case sourceURL = "source_url"
            case weekSummary = "periode"
            case explanation = "explication_adaptation"
            case days = "jours"
        }
    }

    private struct RawDayMenu: Decodable {
        let isoDate: String?
        let dayLabel: String?
        let mealPeriod: String?
        let starter: String?
        let mainCourse: String?
        let sideDish: String?
        let dairyOrCheese: String?
        let dessert: String?
        let notes: String?
        let matchedLastMeal: Bool?

        enum CodingKeys: String, CodingKey {
            case isoDate = "date_iso"
            case dayLabel = "jour_affiche"
            case mealPeriod = "moment"
            case starter = "entree"
            case mainCourse = "plat"
            case sideDish = "accompagnement"
            case dairyOrCheese = "laitage"
            case dessert = "dessert"
            case notes = "notes"
            case matchedLastMeal = "correspond_dernier_repas"
        }
    }

    static func testConnection(config: CantineAIConfig, apiKey: String) async throws -> String {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw CantineAIError.missingAPIKey }

        let prompt = "Réponds uniquement par le mot OK."
        let text: String
        switch config.provider {
        case .gemini:
            text = try await callGemini(
                config: config,
                apiKey: cleanKey,
                prompt: prompt,
                images: [],
                allowSearchGrounding: false
            )
        case .openAI, .groq, .mistral, .custom:
            text = try await callOpenAICompatible(
                config: config,
                apiKey: cleanKey,
                prompt: prompt,
                images: []
            )
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func analyzeAndResolveMenu(
        school: SchoolSuggestion?,
        nearbySchools: [SchoolSuggestion] = [],
        areaLabel: String? = nil,
        customSchoolLabel: String,
        documents: [CantineExtractedDocument],
        lastMealText: String?,
        lastMealTimingHint: String?,
        config: CantineAIConfig,
        apiKey: String
    ) async throws -> CantineMenuResult {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw CantineAIError.missingAPIKey }

        let resolvedSchoolName = school?.name
            ?? (customSchoolLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Mon établissement" : customSchoolLabel)

        var textSections: [String] = []
        var imageDatas: [Data] = []

        for (index, doc) in documents.enumerated() {
            let schoolTag = doc.sourceSchoolName.map { " | Établissement : \($0)" } ?? ""
            let locTag = doc.sourceLocationLabel.map { " (\($0))" } ?? ""
            let urlLine = doc.sourceURLString.map { "\nURL : \($0)" } ?? ""

            switch doc.content {
            case .text(let content):
                textSections.append("=== DOCUMENT \(index + 1) : \(doc.title)\(doc.isPDF ? " [PDF]" : "")\(schoolTag)\(locTag) ===\(urlLine)\n\(String(content.prefix(8000)))")
            case .images(let imgs):
                let ocrNote: String
                if let ocr = doc.ocrOrExtractedText?.trimmingCharacters(in: .whitespacesAndNewlines), !ocr.isEmpty {
                    ocrNote = "\n[Texte OCR extrait du document scanné / image] :\n\(String(ocr.prefix(6000)))"
                } else {
                    ocrNote = "\n(Voir image(s) jointe(s))"
                }
                textSections.append("=== DOCUMENT VISUEL \(index + 1) : \(doc.title)\(doc.isPDF ? " [PDF scanné]" : " [Image]")\(schoolTag)\(locTag) ===\(urlLine)\(ocrNote)")
                // Attache les images uniquement pour les documents visuels les mieux classés (jusqu'à 4 images)
                if index < 3 {
                    for img in imgs where imageDatas.count < 4 {
                        imageDatas.append(img)
                    }
                }
            }
        }

        let prompt = buildPrompt(
            school: school,
            nearbySchools: nearbySchools,
            areaLabel: areaLabel,
            schoolName: resolvedSchoolName,
            lastMealText: lastMealText,
            lastMealTimingHint: lastMealTimingHint,
            documentsSummary: textSections.joined(separator: "\n\n")
        )

        let rawReply: String
        switch config.provider {
        case .gemini:
            rawReply = try await callGemini(
                config: config,
                apiKey: cleanKey,
                prompt: prompt,
                images: imageDatas,
                allowSearchGrounding: config.enableGeminiGoogleSearch && imageDatas.isEmpty
            )
        case .openAI, .groq, .mistral, .custom:
            let visionImages = config.provider.supportsImageVisionByDefault ? imageDatas : []
            rawReply = try await callOpenAICompatible(
                config: config,
                apiKey: cleanKey,
                prompt: prompt,
                images: visionImages
            )
        }

        let exploredCount = nearbySchools.count + ((school?.isSectorSearchAnchor == false && school != nil) ? 1 : 0)
        return try parseAIResultJSON(
            rawReply,
            fallbackSchoolName: resolvedSchoolName,
            lastMealReference: lastMealText,
            exploredSchoolsCount: exploredCount > 0 ? exploredCount : nil,
            documents: documents
        )
    }

    private static func buildPrompt(
        school: SchoolSuggestion?,
        nearbySchools: [SchoolSuggestion],
        areaLabel: String?,
        schoolName: String,
        lastMealText: String?,
        lastMealTimingHint: String?,
        documentsSummary: String
    ) -> String {
        let nowFormatter = DateFormatter()
        nowFormatter.locale = Locale(identifier: "fr_FR")
        nowFormatter.dateFormat = "EEEE d MMMM yyyy"
        let todayFrench = nowFormatter.string(from: Date())

        let isoFormatter = DateFormatter()
        isoFormatter.locale = Locale(identifier: "en_US_POSIX")
        isoFormatter.dateFormat = "yyyy-MM-dd"
        let todayISO = isoFormatter.string(from: Date())

        let schoolCity = school?.city ?? ""
        let schoolPostal = school?.postalCode ?? ""
        let schoolSite = school?.websiteURLString ?? "Inconnu"
        let sectorLine = areaLabel?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? [schoolPostal, schoolCity].filter { !$0.isEmpty }.joined(separator: " ").nilIfEmpty
            ?? "Secteur de l'établissement"

        let nearbyList = nearbySchools.prefix(10).map { s in
            let loc = [s.postalCode, s.city].filter { !$0.isEmpty }.joined(separator: " ")
            let dist = s.distanceKm.map { String(format: "à %.0f km", $0) } ?? ""
            return "  • \(s.name) (\(loc)\(dist.isEmpty ? "" : ", \(dist)"))"
        }.joined(separator: "\n")

        let mealInfo: String
        if let meal = lastMealText?.trimmingCharacters(in: .whitespacesAndNewlines), !meal.isEmpty {
            let timing = lastMealTimingHint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "récemment"
            mealInfo = "\(meal) (\(timing))"
        } else {
            mealInfo = "Non précisé par l'élève (utilise la date du jour pour trouver la bonne semaine)."
        }

        let docsPart = documentsSummary.isEmpty
            ? "Aucun document HTML, PDF ou image direct n'a pu être aspiré localement. Si tu disposes de la recherche Google Search, recherche le menu de la cantine dans cet établissement ET dans les lycées/collèges du même secteur (\(sectorLine)). Si aucun menu réel n'est trouvable, indique clairement que le menu est introuvable dans explication_adaptation et renvoie jours: []."
            : String(documentsSummary.prefix(26_000))

        return """
        Tu es un assistant scolaire français spécialisé dans la lecture et l'appariement exact des menus de cantine (lycées, collèges, cuisines centrales, Mon Bureau Numérique, sites d'établissements, PDFs et captures).

        CONTEXTE EXACT :
        - Date d'aujourd'hui : \(todayFrench) (ISO : \(todayISO))
        - Demande / Établissement cible : \(schoolName)\(schoolPostal.isEmpty && schoolCity.isEmpty ? "" : " (\(schoolPostal) \(schoolCity))")
        - Zone géographique / même secteur : \(sectorLine)
        - Site officiel connu : \(schoolSite)
        - DERNIER REPAS MANGÉ PAR L'ÉLÈVE : \(mealInfo)
        \(nearbyList.isEmpty ? "" : "- LYCÉES ET COLLÈGES DU MÊME ENDROIT EXPLORÉS :\n\(nearbyList)")

        MISSION DE RECHERCHE EXACTE ET D'ADAPTATION :
        1. Plusieurs lycées ou collèges d'un même secteur (ex. même code postal / commune / cuisine centrale) publient souvent EXACTEMENT le même menu, ou l'un d'eux publie en public le PDF/image que l'établissement principal ne montre pas.
        2. Compare TOUS les documents ci-dessous (HTML, PDFs et textes OCR extraits des PDF scannés / captures). Si un "DERNIER REPAS MANGÉ" est indiqué par l'élève, cherche EXACTEMENT le même menu dans lequel figure ce repas (ou la même grille/semaine) parmi l'établissement cible et les lycées/collèges du même endroit.
        3. RÈGLE STRICTE : Ne mélange JAMAIS les plats de deux établissements ayant des menus différents ! Sélectionne l'unique menu exact correspondant au dernier repas (ou à la semaine courante autour de \(todayISO) si le dernier repas n'est pas précisé), indique dans "etablissement_source" quel lycée, collège ou cuisine centrale du secteur a fourni exactement ce menu, et explique-le dans "explication_adaptation".
        4. Ne fabrique JAMAIS de plats fictifs s'il n'y a aucune donnée réelle : préfère renvoyer un tableau "jours" vide avec une explication honnête dans "explication_adaptation".
        5. Indique "correspond_dernier_repas": true sur le jour qui correspond au dernier repas mangé si tu le retrouves dans le menu retenu.

        RÉPONDS UNIQUEMENT AVEC UN OBJET JSON VALIDE (sans texte hors JSON) AU FORMAT EXACT :
        {
          "etablissement": "Nom de l'établissement ou secteur demandé",
          "etablissement_source": "Nom exact du lycée / collège / cuisine centrale qui a fourni ce menu identique",
          "source_titre": "Titre du PDF ou de la page utilisée",
          "source_url": "URL ou null",
          "periode": "ex: Semaine du 30 novembre au 4 décembre 2026",
          "explication_adaptation": "Courte explication précisant dans quel lycée/collège du même secteur tu as trouvé exactement le même menu et comment les dates ont été calées",
          "jours": [
            {
              "date_iso": "YYYY-MM-DD",
              "jour_affiche": "Mardi 1 décembre",
              "moment": "Déjeuner",
              "entree": "texte ou null",
              "plat": "Plat principal obligatoire",
              "accompagnement": "texte ou null",
              "laitage": "Fromage / yaourt ou null",
              "dessert": "texte ou null",
              "notes": "Végétarien / Bio / Sans porc ou null",
              "correspond_dernier_repas": false
            }
          ]
        }

        DOCUMENTS COLLECTÉS DANS LE SECTEUR :
        \(docsPart)
        """
    }

    // MARK: - Google Gemini REST

    private static func callGemini(
        config: CantineAIConfig,
        apiKey: String,
        prompt: String,
        images: [Data],
        allowSearchGrounding: Bool
    ) async throws -> String {
        var base = config.effectiveEndpointURL
        while base.hasSuffix("/") { base.removeLast() }
        let model = config.effectiveModelName

        var comps = URLComponents(string: "\(base)/models/\(model):generateContent")
        comps?.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        guard let url = comps?.url else {
            throw CantineAIError.invalidEndpoint
        }

        var parts: [[String: Any]] = [["text": prompt]]
        for imgData in images {
            parts.append([
                "inline_data": [
                    "mime_type": "image/jpeg",
                    "data": imgData.base64EncodedString()
                ]
            ])
        }

        var body: [String: Any] = [
            "contents": [
                ["parts": parts]
            ],
            "generationConfig": [
                "temperature": 0.15
            ]
        ]
        if allowSearchGrounding {
            body["tools"] = [["google_search": [String: Any]()]]
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw CantineAIError.emptyResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let errDetail = extractErrorMessage(from: data)
            throw CantineAIError.httpError(http.statusCode, errDetail)
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let firstCandidate = candidates.first,
              let content = firstCandidate["content"] as? [String: Any],
              let respParts = content["parts"] as? [[String: Any]] else {
            throw CantineAIError.emptyResponse
        }

        let joined = respParts.compactMap { $0["text"] as? String }.joined(separator: "\n")
        guard !joined.isEmpty else { throw CantineAIError.emptyResponse }
        return joined
    }

    // MARK: - OpenAI / Groq / Mistral / Custom REST

    private static func callOpenAICompatible(
        config: CantineAIConfig,
        apiKey: String,
        prompt: String,
        images: [Data]
    ) async throws -> String {
        var endpoint = config.effectiveEndpointURL
        if !endpoint.lowercased().contains("/chat/completions") && !endpoint.lowercased().contains("/responses") {
            while endpoint.hasSuffix("/") { endpoint.removeLast() }
            endpoint += "/chat/completions"
        }
        guard let url = URL(string: endpoint) else {
            throw CantineAIError.invalidEndpoint
        }

        let messageContent: Any
        if images.isEmpty {
            messageContent = prompt
        } else {
            var contentBlocks: [[String: Any]] = [
                ["type": "text", "text": prompt]
            ]
            for imgData in images {
                contentBlocks.append([
                    "type": "image_url",
                    "image_url": ["url": "data:image/jpeg;base64,\(imgData.base64EncodedString())"]
                ])
            }
            messageContent = contentBlocks
        }

        let body: [String: Any] = [
            "model": config.effectiveModelName,
            "temperature": 0.15,
            "messages": [
                [
                    "role": "system",
                    "content": "Tu extrais et calibres des menus scolaires en JSON strict."
                ],
                [
                    "role": "user",
                    "content": messageContent
                ]
            ]
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw CantineAIError.emptyResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let errDetail = extractErrorMessage(from: data)
            throw CantineAIError.httpError(http.statusCode, errDetail)
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any],
              let text = message["content"] as? String,
              !text.isEmpty else {
            throw CantineAIError.emptyResponse
        }
        return text
    }

    // MARK: - Décodage JSON tolérant

    private static func parseAIResultJSON(
        _ rawText: String,
        fallbackSchoolName: String,
        lastMealReference: String?,
        exploredSchoolsCount: Int?,
        documents: [CantineExtractedDocument]
    ) throws -> CantineMenuResult {
        let jsonString = extractCleanJSONObject(from: rawText)
        guard let data = jsonString.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(RawAIResponsePayload.self, from: data) else {
            throw CantineAIError.unreadableMenuJSON(String(rawText.prefix(120)))
        }

        let mappedDays: [CantineDayMenu] = (decoded.days ?? []).enumerated().compactMap { index, rawDay in
            let plat = rawDay.mainCourse?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !plat.isEmpty else { return nil }
            let iso = rawDay.isoDate?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = rawDay.dayLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? (iso ?? "Jour \(index + 1)")
            let period = rawDay.mealPeriod?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Déjeuner"

            return CantineDayMenu(
                id: "\(iso ?? "day_\(index)")_\(period)",
                isoDateString: (iso?.isEmpty == false) ? iso : nil,
                dayLabel: label,
                mealPeriod: period,
                starter: cleanOptional(rawDay.starter),
                mainCourse: plat,
                sideDish: cleanOptional(rawDay.sideDish),
                dairyOrCheese: cleanOptional(rawDay.dairyOrCheese),
                dessert: cleanOptional(rawDay.dessert),
                extraNotes: cleanOptional(rawDay.notes),
                matchedLastMeal: rawDay.matchedLastMeal ?? false
            )
        }

        let defaultSourceTitle = documents.first?.title ?? "Recherche IA"
        let defaultSourceURL = documents.compactMap(\.sourceURLString).first
        let defaultMatchedSchool = cleanOptional(decoded.matchedViaSchool) ?? documents.first?.sourceSchoolName

        return CantineMenuResult(
            schoolName: cleanOptional(decoded.schoolName) ?? fallbackSchoolName,
            sourceTitle: cleanOptional(decoded.sourceTitle) ?? defaultSourceTitle,
            sourceURLString: cleanOptional(decoded.sourceURL) ?? defaultSourceURL,
            weekSummary: cleanOptional(decoded.weekSummary),
            lastMealReference: cleanOptional(lastMealReference),
            aiExplanation: cleanOptional(decoded.explanation),
            matchedViaSchool: defaultMatchedSchool,
            exploredSchoolsCount: exploredSchoolsCount,
            days: mappedDays,
            updatedAt: Date()
        )
    }

    private static func cleanOptional(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.lowercased() != "null" else {
            return nil
        }
        return trimmed
    }

    private static func extractCleanJSONObject(from text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            if let firstNewline = s.firstIndex(of: "\n") {
                s = String(s[s.index(after: firstNewline)...])
            }
            if let endFence = s.range(of: "```", options: .backwards) {
                s = String(s[..<endFence.lowerBound])
            }
        }
        if let startBrace = s.firstIndex(of: "{"),
           let endBrace = s.lastIndex(of: "}") {
            return String(s[startBrace...endBrace])
        }
        return s
    }

    private static func extractErrorMessage(from data: Data) -> String {
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = root["error"] as? [String: Any],
           let msg = err["message"] as? String {
            return msg
        }
        if let raw = String(data: data, encoding: .utf8), !raw.isEmpty {
            return String(raw.prefix(160))
        }
        return "Réponse invalide"
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
