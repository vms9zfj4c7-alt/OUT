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
                let clean = detail.trimmingCharacters(in: .whitespacesAndNewlines)
                let shortDetail = clean.isEmpty ? "" : " Détail : \(String(clean.prefix(160)))"
                let lower = clean.lowercased()
                if lower.contains("insufficient_quota")
                    || lower.contains("billing")
                    || lower.contains("exceeded your current quota")
                    || lower.contains("credit balance") {
                    return "Crédit ou quota du compte API épuisé (HTTP 429). Vérifie la facturation chez ton fournisseur ou passe sur Groq / Mistral dans Réglages IA.\(shortDetail)"
                }
                return "Quota ou limite de requêtes de l'API IA dépassée (HTTP 429). Réessaie dans 1 minute, désactive Google Search ou change de modèle/fournisseur dans Réglages IA.\(shortDetail)"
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

        let rawReply = try await runMenuAnalysisWith429Resilience(
            school: school,
            nearbySchools: nearbySchools,
            areaLabel: areaLabel,
            schoolName: resolvedSchoolName,
            documents: documents,
            lastMealText: lastMealText,
            lastMealTimingHint: lastMealTimingHint,
            config: config,
            apiKey: cleanKey
        )

        let exploredCount = nearbySchools.count + ((school?.isSectorSearchAnchor == false && school != nil) ? 1 : 0)
        return try parseAIResultJSON(
            rawReply,
            fallbackSchoolName: resolvedSchoolName,
            lastMealReference: lastMealText,
            exploredSchoolsCount: exploredCount > 0 ? exploredCount : nil,
            documents: documents
        )
    }

    private struct PreparedAIPayload {
        let prompt: String
        let images: [Data]
    }

    private static func preparePayload(
        school: SchoolSuggestion?,
        nearbySchools: [SchoolSuggestion],
        areaLabel: String?,
        schoolName: String,
        documents: [CantineExtractedDocument],
        lastMealText: String?,
        lastMealTimingHint: String?,
        maxDocuments: Int,
        perDocCharLimit: Int,
        totalSummaryCharLimit: Int,
        allowImages: Bool
    ) -> PreparedAIPayload {
        var textSections: [String] = []
        var imageDatas: [Data] = []
        let selectedDocs = Array(documents.prefix(maxDocuments))

        for (index, doc) in selectedDocs.enumerated() {
            let schoolTag = doc.sourceSchoolName.map { " | Établissement : \($0)" } ?? ""
            let locTag = doc.sourceLocationLabel.map { " (\($0))" } ?? ""
            let urlLine = doc.sourceURLString.map { "\nURL : \($0)" } ?? ""

            switch doc.content {
            case .text(let content):
                textSections.append("=== DOCUMENT \(index + 1) : \(doc.title)\(doc.isPDF ? " [PDF]" : "")\(schoolTag)\(locTag) ===\(urlLine)\n\(String(content.prefix(perDocCharLimit)))")
            case .images(let imgs):
                let trimmedOCR = doc.ocrOrExtractedText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let ocrNote: String
                if !trimmedOCR.isEmpty {
                    ocrNote = "\n[Texte OCR extrait du document scanné / image] :\n\(String(trimmedOCR.prefix(perDocCharLimit)))"
                } else {
                    ocrNote = "\n(Voir image(s) jointe(s))"
                }
                textSections.append("=== DOCUMENT VISUEL \(index + 1) : \(doc.title)\(doc.isPDF ? " [PDF scanné]" : " [Image]")\(schoolTag)\(locTag) ===\(urlLine)\(ocrNote)")

                // N'attache des images brutes que si l'OCR est pauvre ou s'il s'agit d'un import visuel unique.
                let singleDocumentMode = (documents.count == 1)
                let maxVisualDocs = singleDocumentMode ? 3 : 2
                let maxImagesTotal = singleDocumentMode ? 3 : 2
                let needsVision = (trimmedOCR.count < 180) || singleDocumentMode
                if allowImages && needsVision && index < maxVisualDocs {
                    for img in imgs where imageDatas.count < maxImagesTotal {
                        imageDatas.append(img)
                    }
                }
            }
        }

        let summaryJoined = String(textSections.joined(separator: "\n\n").prefix(totalSummaryCharLimit))
        let prompt = buildPrompt(
            school: school,
            nearbySchools: nearbySchools,
            areaLabel: areaLabel,
            schoolName: schoolName,
            lastMealText: lastMealText,
            lastMealTimingHint: lastMealTimingHint,
            documentsSummary: summaryJoined
        )
        return PreparedAIPayload(prompt: prompt, images: imageDatas)
    }

    private static func runMenuAnalysisWith429Resilience(
        school: SchoolSuggestion?,
        nearbySchools: [SchoolSuggestion],
        areaLabel: String?,
        schoolName: String,
        documents: [CantineExtractedDocument],
        lastMealText: String?,
        lastMealTimingHint: String?,
        config: CantineAIConfig,
        apiKey: String
    ) async throws -> String {
        let singleDocumentMode = (documents.count == 1)
        let initialAllowImages = (config.provider == .gemini || config.provider.supportsImageVisionByDefault)
        let primaryPayload = preparePayload(
            school: school,
            nearbySchools: nearbySchools,
            areaLabel: areaLabel,
            schoolName: schoolName,
            documents: documents,
            lastMealText: lastMealText,
            lastMealTimingHint: lastMealTimingHint,
            maxDocuments: 5,
            perDocCharLimit: singleDocumentMode ? 14_000 : 5_000,
            totalSummaryCharLimit: singleDocumentMode ? 16_000 : 15_000,
            allowImages: initialAllowImages
        )
        // Active Google Search Grounding si aucun document local ou si les documents trouvés n'ont pas assez d'indices de menus.
        let initialAllowGrounding = (config.provider == .gemini)
            && config.enableGeminiGoogleSearch
            && (documents.isEmpty || (!hasStrongMenuTextEvidence(in: documents) && primaryPayload.images.isEmpty))

        do {
            return try await invokeConfiguredProvider(
                config: config,
                apiKey: apiKey,
                payload: primaryPayload,
                allowSearchGrounding: initialAllowGrounding
            )
        } catch let firstError as CantineAIError {
            guard case .httpError(let code, let detail) = firstError, code == 429 else {
                throw firstError
            }
            if isHardBillingQuotaError(detail) {
                throw firstError
            }

            // Repli 1 : si Gemini utilisait Google Search Grounding, réessaie sans grounding.
            if config.provider == .gemini && initialAllowGrounding {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if let reply = try? await invokeConfiguredProvider(
                    config: config,
                    apiKey: apiKey,
                    payload: primaryPayload,
                    allowSearchGrounding: false
                ) {
                    return reply
                }
            }

            // Repli 2 : réduit fortement les tokens (texte/OCR compact sans images) après une courte pause pour contourner les limites TPM/RPM.
            if !documents.isEmpty && (!primaryPayload.images.isEmpty || primaryPayload.prompt.count > 7500) {
                let compactPayload = preparePayload(
                    school: school,
                    nearbySchools: nearbySchools,
                    areaLabel: areaLabel,
                    schoolName: schoolName,
                    documents: documents,
                    lastMealText: lastMealText,
                    lastMealTimingHint: lastMealTimingHint,
                    maxDocuments: singleDocumentMode ? 1 : 3,
                    perDocCharLimit: singleDocumentMode ? 9_000 : 2_400,
                    totalSummaryCharLimit: singleDocumentMode ? 9_000 : 6_200,
                    allowImages: false
                )
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                do {
                    return try await invokeConfiguredProvider(
                        config: config,
                        apiKey: apiKey,
                        payload: compactPayload,
                        allowSearchGrounding: false
                    )
                } catch let retryErr as CantineAIError {
                    if case .httpError(let retryCode, let retryDetail) = retryErr,
                       retryCode == 429,
                       let fallbackReply = try await tryGeminiLightFallbackIfNeeded(
                        config: config,
                        apiKey: apiKey,
                        payload: compactPayload,
                        detail: retryDetail
                       ) {
                        return fallbackReply
                    }
                    if case .httpError(let retryCode, _) = retryErr, retryCode != 429 {
                        throw retryErr
                    }
                }
            } else if let fallbackReply = try await tryGeminiLightFallbackIfNeeded(
                config: config,
                apiKey: apiKey,
                payload: primaryPayload,
                detail: detail
            ) {
                return fallbackReply
            }

            throw firstError
        }
    }

    private static func tryGeminiLightFallbackIfNeeded(
        config: CantineAIConfig,
        apiKey: String,
        payload: PreparedAIPayload,
        detail: String
    ) async throws -> String? {
        guard config.provider == .gemini, !isHardBillingQuotaError(detail) else {
            return nil
        }
        let current = config.effectiveModelName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard current == "gemini-2.5-flash" else {
            return nil
        }
        var fallbackConfig = config
        fallbackConfig.modelName = "gemini-2.5-flash-lite"
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        return try? await invokeConfiguredProvider(
            config: fallbackConfig,
            apiKey: apiKey,
            payload: payload,
            allowSearchGrounding: false
        )
    }

    private static func hasStrongMenuTextEvidence(in documents: [CantineExtractedDocument]) -> Bool {
        let weekdays = ["lundi", "mardi", "mercredi", "jeudi", "vendredi"]
        for doc in documents {
            let text = (doc.ocrOrExtractedText ?? "").lowercased().folding(options: .diacriticInsensitive, locale: .current)
            let dayHits = weekdays.reduce(0) { $0 + (text.contains($1) ? 1 : 0) }
            if dayHits >= 2 { return true }
        }
        return false
    }

    private static func invokeConfiguredProvider(
        config: CantineAIConfig,
        apiKey: String,
        payload: PreparedAIPayload,
        allowSearchGrounding: Bool
    ) async throws -> String {
        switch config.provider {
        case .gemini:
            return try await callGemini(
                config: config,
                apiKey: apiKey,
                prompt: payload.prompt,
                images: payload.images,
                allowSearchGrounding: allowSearchGrounding
            )
        case .openAI, .groq, .mistral, .custom:
            let visionImages = config.provider.supportsImageVisionByDefault ? payload.images : []
            return try await callOpenAICompatible(
                config: config,
                apiKey: apiKey,
                prompt: payload.prompt,
                images: visionImages
            )
        }
    }

    private static func isHardBillingQuotaError(_ detail: String) -> Bool {
        let lower = detail.lowercased()
        return lower.contains("insufficient_quota")
            || lower.contains("check your plan and billing")
            || lower.contains("credit balance")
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
        6. EXHAUSTIVITÉ STRICTE : Ne résume et n'omets AUCUN aliment présent dans le document ou l'OCR (entrées multiples, plats du jour, option végétarienne ou grill, accompagnements, légumes, féculents, pain, fromages, laitages, desserts, fruits, salad bar, mentions Bio/Local). Liste toutes les options d'une rubrique en les séparant par " • ".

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
              "entree": "Toutes les entrées / crudités séparées par ' • ' ou null",
              "plat": "Tous les plats et options (ex: plat 1 • option végétarienne) séparés par ' • '",
              "accompagnement": "Tous les légumes, féculents et sauces séparés par ' • ' ou null",
              "laitage": "Tous les fromages et yaourts séparés par ' • ' ou null",
              "dessert": "Tous les desserts et fruits séparés par ' • ' ou null",
              "notes": "Végétarien / Bio / Sans porc / Pain / Remarques ou null",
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
            let starter = cleanOptional(rawDay.starter)
            let sideDish = cleanOptional(rawDay.sideDish)
            let dairyOrCheese = cleanOptional(rawDay.dairyOrCheese)
            let dessert = cleanOptional(rawDay.dessert)
            var extraNotes = cleanOptional(rawDay.notes)

            let plat: String
            if let rawPlat = cleanOptional(rawDay.mainCourse) {
                plat = rawPlat
            } else if starter != nil || sideDish != nil || dairyOrCheese != nil || dessert != nil {
                plat = "Plat principal non précisé"
            } else if let notesFallback = extraNotes {
                plat = notesFallback
                extraNotes = nil
            } else {
                return nil
            }

            let iso = rawDay.isoDate?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = cleanOptional(rawDay.dayLabel) ?? (iso ?? "Jour \(index + 1)")
            let period = cleanOptional(rawDay.mealPeriod) ?? "Déjeuner"

            return CantineDayMenu(
                id: "\(iso ?? "day_\(index)")_\(period)",
                isoDateString: (iso?.isEmpty == false) ? iso : nil,
                dayLabel: label,
                mealPeriod: period,
                starter: starter,
                mainCourse: plat,
                sideDish: sideDish,
                dairyOrCheese: dairyOrCheese,
                dessert: dessert,
                extraNotes: extraNotes,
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
