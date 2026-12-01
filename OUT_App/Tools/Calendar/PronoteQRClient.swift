import CommonCrypto
import Compression
import CryptoKit
import Foundation
import Security

/// Données extraites d'un QR code Pronote officiel (`url`, `jeton`, `login`).
struct PronoteQRCodePayload: Codable, Equatable, Sendable {
    let url: String
    let jeton: String
    let login: String
}

/// Résultat typé de l'analyse d'un QR code scanné pour l'outil Calendrier.
enum ScannedCalendarQRKind: Equatable {
    case pronoteQR(PronoteQRCodePayload)
    case directICSFeed(url: URL, suggestedProvider: CalendarServiceProvider, suggestedName: String)
    case inlineICSCalendar(icsText: String)
    case webPortalURL(url: URL, suggestedProvider: CalendarServiceProvider)
}

/// Stockage sécurisé du jeton mobile Pronote dans le Trousseau iOS (Keychain).
enum PronoteTokenKeychainStore {
    private static let service = "com.out.app.pronote.qr"

    static func saveToken(_ token: String, for serviceID: UUID) {
        let clean = token.trimmingCharacters(in: .whitespacesAndNewlines)
        deleteToken(for: serviceID)
        guard !clean.isEmpty, let data = clean.data(using: .utf8) else { return }

        let attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: serviceID.uuidString,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: data
        ]
        _ = SecItemAdd(attrs as CFDictionary, nil)
    }

    static func loadToken(for serviceID: UUID) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: serviceID.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    static func deleteToken(for serviceID: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: serviceID.uuidString
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Parseur universel pour QR codes Pronote, flux iCal (.ics / webcal://), ENT et portails scolaires.
enum CalendarQRCodeParser {
    static func parseScannedString(_ raw: String) -> ScannedCalendarQRKind? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Bloc iCalendar brut encodé directement dans le QR code
        if trimmed.contains("BEGIN:VCALENDAR") || trimmed.contains("BEGIN:VEVENT") {
            return .inlineICSCalendar(icsText: trimmed)
        }

        // 2. JSON officiel Pronote (direct ou dans une sous-chaîne JSON)
        if let pronotePayload = decodePronoteQRJSON(from: trimmed) {
            return .pronoteQR(pronotePayload)
        }

        // 3. Chaîne URL (webcal://, https://, http://, ou encodée dans un schéma)
        if let url = extractURL(from: trimmed) {
            let lower = url.absoluteString.lowercased()
            let provider = inferProvider(for: url)
            let isICSFeed = lower.hasPrefix("webcal://")
                || lower.hasPrefix("webcals://")
                || url.pathExtension.lowercased() == "ics"
                || lower.contains(".ics?")
                || lower.contains("/ical/")
                || lower.contains("adecal.jsp")
                || lower.contains("export_ical")
                || lower.contains("icalsecurise=")

            if isICSFeed {
                let normalized: URL
                if lower.hasPrefix("webcal://") {
                    normalized = URL(string: "https://" + url.absoluteString.dropFirst("webcal://".count)) ?? url
                } else if lower.hasPrefix("webcals://") {
                    normalized = URL(string: "https://" + url.absoluteString.dropFirst("webcals://".count)) ?? url
                } else {
                    normalized = url
                }
                return .directICSFeed(
                    url: normalized,
                    suggestedProvider: provider,
                    suggestedName: provider.defaultServiceName
                )
            }

            return .webPortalURL(url: url, suggestedProvider: provider)
        }

        return nil
    }

    /// Tente de découvrir automatiquement un lien `.ics` / `webcal://` sur une page web ENT / Mon Bureau Numérique ouverte par QR code.
    static func discoverICalFeedOnWebpage(at url: URL) async -> URL? {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: cfg)

        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }

        let head = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if head.contains("BEGIN:VCALENDAR") || head.contains("BEGIN:VEVENT") {
            return url
        }

        let patterns = [
            "href=[\"']([^\"']*(?:\\.ics|webcal://|ical|calendrier\\.ics)[^\"']*)[\"']",
            "(https?://[^\\s\"'<>]+\\.ics[^\\s\"'<>]*)",
            "(webcals?://[^\\s\"'<>]+)"
        ]

        for pat in patterns {
            guard let regex = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) else { continue }
            let ns = text as NSString
            if let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                let rawLink = ns.substring(with: m.range(at: 1))
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if rawLink.lowercased().hasPrefix("webcal://") {
                    return URL(string: "https://" + rawLink.dropFirst("webcal://".count))
                }
                if rawLink.lowercased().hasPrefix("webcals://") {
                    return URL(string: "https://" + rawLink.dropFirst("webcals://".count))
                }
                if let resolved = URL(string: rawLink, relativeTo: url)?.absoluteURL {
                    return resolved
                }
            }
        }

        return nil
    }

    private static func decodePronoteQRJSON(from raw: String) -> PronoteQRCodePayload? {
        var candidates: [String] = [raw]
        if let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}") {
            candidates.append(String(raw[start...end]))
        }
        if let decoded = raw.removingPercentEncoding, decoded != raw {
            candidates.append(decoded)
            if let start = decoded.firstIndex(of: "{"), let end = decoded.lastIndex(of: "}") {
                candidates.append(String(decoded[start...end]))
            }
        }

        for candidate in candidates {
            guard let data = candidate.data(using: .utf8),
                  let obj = try? JSONDecoder().decode(PronoteQRCodePayload.self, from: data),
                  !obj.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !obj.jeton.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !obj.login.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            return obj
        }
        return nil
    }

    private static func extractURL(from raw: String) -> URL? {
        let lower = raw.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("webcal://") || lower.hasPrefix("webcals://") {
            return URL(string: raw)
        }
        return nil
    }

    private static func inferProvider(for url: URL) -> CalendarServiceProvider {
        let hostAndPath = (url.absoluteString).lowercased()
        if hostAndPath.contains("pronote") || hostAndPath.contains("index-education") {
            return .pronote
        }
        if hostAndPath.contains("monbureaunumerique") || hostAndPath.contains("skolengo") || hostAndPath.contains("kosmos") {
            return .monBureauNumerique
        }
        if hostAndPath.contains("ecoledirecte") {
            return .ecoleDirecte
        }
        if hostAndPath.contains("ade") || hostAndPath.contains("celcat") || hostAndPath.contains("univ") {
            return .university
        }
        return .custom
    }
}

/// Erreurs explicites lors de la connexion QR code ou token Pronote.
enum PronoteQRError: LocalizedError {
    case invalidQRCodeData
    case invalidPinCode
    case qrCodeExpired
    case sessionExpiredOrProtocolMismatch(usedModern: Bool, message: String)
    case unsupportedTwoFactor
    case networkError(String)
    case serverSuspendedOrUnavailable(String)
    case pronoteAPIError(String)
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case .invalidQRCodeData:
            return "Ce QR code Pronote est invalide ou incomplet."
        case .invalidPinCode:
            return "Code PIN a 4 chiffres incorrect pour ce QR code Pronote."
        case .qrCodeExpired:
            return "Le QR code Pronote a expire ou a ete refuse (valable 10 minutes). Genere un nouveau QR code depuis Pronote."
        case .sessionExpiredOrProtocolMismatch(_, let msg):
            return "La session Pronote a expire (\(msg)). Reessaie de scanner le QR code."
        case .unsupportedTwoFactor:
            return "Ce compte Pronote exige une validation double authentification (PIN de securite compte). Desactive temporairement ou utilise le lien iCal."
        case .networkError(let msg):
            return "Connexion Pronote impossible : \(msg)"
        case .serverSuspendedOrUnavailable(let msg):
            return msg
        case .pronoteAPIError(let msg):
            return "Pronote a refuse la connexion : \(msg)"
        case .invalidResponse(let msg):
            return "Reponse Pronote inattendue (\(msg))."
        }
    }
}

/// Résultat d'une authentification Pronote réussie par QR code.
struct PronoteQRAuthSessionResult {
    let rootURLString: String
    let accountTypeID: Int
    let studentName: String
    let schoolName: String?
    let username: String
    let nextTimeToken: String
    let deviceUUID: String
    let iCalFeedURLString: String?
    let initialEvents: [CalendarUnifiedEvent]
}

/// Client natif Pronote mobile (QR code + jeton permanent rotatif + emploi du temps / iCal).
enum PronoteQRClient {
    fileprivate static let mobileUserAgent = "iPhone"

    private static let defaultModulusHex = "B99B77A3D72D3A29B4271FC7B7300E2F791EB8948174BE7B8024667E915446D4EEA0C2424B8D1EBF7E2DDFF94691C6E994E839225C627D140A8F1146D1B0B5F18A09BBD3D8F421CA1E3E4796B301EEBCCF80D81A32A1580121B8294433C38377083C5517D5921E8A078CDC019B15775292EFDA2C30251B1CCABE812386C893E5"
    private static let defaultExponentHex = "010001"

    private struct AccountMapping {
        let id: Int
        let mobileFile: String
    }

    private static let accountMappings: [AccountMapping] = [
        AccountMapping(id: 6, mobileFile: "mobile.eleve.html"),
        AccountMapping(id: 7, mobileFile: "mobile.parent.html"),
        AccountMapping(id: 8, mobileFile: "mobile.professeur.html"),
        AccountMapping(id: 26, mobileFile: "mobile.accompagnant.html"),
        AccountMapping(id: 14, mobileFile: "mobile.viescolaire.html"),
        AccountMapping(id: 17, mobileFile: "mobile.direction.html"),
        AccountMapping(id: 4, mobileFile: "mobile.entreprise.html"),
        AccountMapping(id: 5, mobileFile: "mobile.academie.html")
    ]

    /// Authentifie l'élève ou le parent grâce au QR code Pronote et au code PIN à 4 chiffres.
    static func authenticateWithQRCode(
        payload: PronoteQRCodePayload,
        pin: String,
        serviceID: UUID,
        color: CalendarColorToken
    ) async throws -> PronoteQRAuthSessionResult {
        let cleanPin = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanPin.count == 4, let pinData = cleanPin.data(using: .utf8) else {
            throw PronoteQRError.invalidPinCode
        }

        guard let encryptedLogin = Data(hexString: payload.login),
              let encryptedJeton = Data(hexString: payload.jeton),
              let decLoginData = try? PronoteCrypto.aesCBCDecrypt(data: encryptedLogin, key: pinData, iv: Data()),
              let decJetonData = try? PronoteCrypto.aesCBCDecrypt(data: encryptedJeton, key: pinData, iv: Data()),
              let rawLogin = String(data: decLoginData, encoding: .utf8),
              let rawJeton = String(data: decJetonData, encoding: .utf8),
              !rawLogin.isEmpty,
              !rawJeton.isEmpty else {
            throw PronoteQRError.invalidPinCode
        }

        let resolvedTarget = try resolveMobilePageAndRoot(from: payload.url)
        let deviceUUID = UUID().uuidString

        let session = try await establishSessionAndFetch(
            pageURL: resolvedTarget.pageURL,
            rootURLString: resolvedTarget.rootURLString,
            accountTypeID: resolvedTarget.accountTypeID,
            username: rawLogin,
            secret: rawJeton,
            deviceUUID: deviceUUID,
            isQRCodeInitialAuth: true,
            serviceID: serviceID,
            customDisplayName: nil,
            color: color
        )

        return session
    }

    /// Rafraîchit l'emploi du temps grâce au jeton mobile rotatif déjà enregistré dans le Trousseau.
    static func refreshEventsWithSavedToken(
        rootURLString: String,
        accountTypeID: Int,
        username: String,
        token: String,
        deviceUUID: String,
        serviceID: UUID,
        serviceName: String,
        color: CalendarColorToken
    ) async throws -> (nextToken: String, iCalURL: String?, events: [CalendarUnifiedEvent]) {
        let mobileFile = accountMappings.first(where: { $0.id == accountTypeID })?.mobileFile ?? "mobile.eleve.html"
        guard let rootURL = URL(string: rootURLString) else {
            throw PronoteQRError.invalidQRCodeData
        }
        let pageURL = rootURL.appendingPathComponent(mobileFile)

        let res = try await establishSessionAndFetch(
            pageURL: pageURL,
            rootURLString: rootURLString,
            accountTypeID: accountTypeID,
            username: username,
            secret: token,
            deviceUUID: deviceUUID,
            isQRCodeInitialAuth: false,
            serviceID: serviceID,
            customDisplayName: serviceName,
            color: color
        )

        return (res.nextTimeToken, res.iCalFeedURLString, res.initialEvents)
    }

    // MARK: - Flux réseau complet Pronote

    private static func establishSessionAndFetch(
        pageURL: URL,
        rootURLString: String,
        accountTypeID: Int,
        username: String,
        secret: String,
        deviceUUID: String,
        isQRCodeInitialAuth: Bool,
        serviceID: UUID,
        customDisplayName: String?,
        color: CalendarColorToken
    ) async throws -> PronoteQRAuthSessionResult {
        do {
            return try await performHandshakeAndFetch(
                pageURL: pageURL,
                rootURLString: rootURLString,
                accountTypeID: accountTypeID,
                username: username,
                secret: secret,
                deviceUUID: deviceUUID,
                isQRCodeInitialAuth: isQRCodeInitialAuth,
                serviceID: serviceID,
                customDisplayName: customDisplayName,
                color: color,
                forceModernProtocol: nil
            )
        } catch PronoteQRError.sessionExpiredOrProtocolMismatch(let usedModern, _) {
            // Repli unique vers le format protocolaire oppose si le serveur HTML/proxy omet les drapeaux attendus.
            return try await performHandshakeAndFetch(
                pageURL: pageURL,
                rootURLString: rootURLString,
                accountTypeID: accountTypeID,
                username: username,
                secret: secret,
                deviceUUID: deviceUUID,
                isQRCodeInitialAuth: isQRCodeInitialAuth,
                serviceID: serviceID,
                customDisplayName: customDisplayName,
                color: color,
                forceModernProtocol: !usedModern
            )
        }
    }

    private static func performHandshakeAndFetch(
        pageURL: URL,
        rootURLString: String,
        accountTypeID: Int,
        username: String,
        secret: String,
        deviceUUID: String,
        isQRCodeInitialAuth: Bool,
        serviceID: UUID,
        customDisplayName: String?,
        color: CalendarColorToken,
        forceModernProtocol: Bool?
    ) async throws -> PronoteQRAuthSessionResult {
        var comps = URLComponents(url: pageURL, resolvingAgainstBaseURL: false)
        comps?.queryItems = [
            URLQueryItem(name: "fd", value: "1"),
            URLQueryItem(name: "bydlg", value: "A6ABB224-12DD-4E31-AD3E-8A39A1C2C335"),
            URLQueryItem(name: "login", value: "true")
        ]
        guard let initURL = comps?.url else {
            throw PronoteQRError.invalidQRCodeData
        }

        let cookieStorage = HTTPCookieStorage()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 14
        cfg.timeoutIntervalForResource = 22
        cfg.httpCookieStorage = cookieStorage
        cfg.httpShouldSetCookies = true
        let urlSession = URLSession(configuration: cfg)

        // Force les cookies initiaux recommandés par Pronote mobile
        if let rootURL = URL(string: effectiveRootURLFromConfig(rootURLString: rootURLString)) {
            for (cName, cVal) in [("ielang", "fr"), ("appliMobile", "1")] {
                if let cookie = HTTPCookie(properties: [
                    .originURL: rootURL,
                    .domain: rootURL.host ?? "",
                    .path: "/",
                    .name: cName,
                    .value: cVal
                ]) {
                    cookieStorage.setCookie(cookie)
                }
            }
        }

        var pageReq = URLRequest(url: initURL)
        pageReq.setValue(mobileUserAgent, forHTTPHeaderField: "User-Agent")
        pageReq.setValue("fr-FR,fr;q=0.9", forHTTPHeaderField: "Accept-Language")

        let (pageData, pageResp): (Data, URLResponse)
        do {
            (pageData, pageResp) = try await urlSession.data(for: pageReq)
        } catch {
            throw PronoteQRError.networkError(error.localizedDescription)
        }
        guard let httpPage = pageResp as? HTTPURLResponse, (200...299).contains(httpPage.statusCode),
              let html = String(data: pageData, encoding: .utf8) ?? String(data: pageData, encoding: .isoLatin1) else {
            throw PronoteQRError.invalidResponse("Page HTML Pronote inaccessible")
        }

        let effectiveRootURL = resolveEffectiveRootURL(from: pageResp.url, fallback: rootURLString)
        let htmlAttrs = try extractStartAttributes(from: html)
        guard let sessionIDStr = htmlAttrs["h"], let sessionID = Int(sessionIDStr) else {
            throw PronoteQRError.invalidResponse("Paramètre de session absent")
        }
        let parsedAccountType = htmlAttrs["a"].flatMap(Int.init) ?? accountTypeID

        let hasExplicitModernFlags = (htmlAttrs["CrA"] != nil || htmlAttrs["CoA"] != nil)
        let hasExplicitLegacyFlags = (htmlAttrs["sCrA"] != nil || htmlAttrs["sCoA"] != nil || htmlAttrs["MR"] != nil || htmlAttrs["ER"] != nil)
        let useModernProtocol = forceModernProtocol ?? (hasExplicitModernFlags || !hasExplicitLegacyFlags)
        let skipEncryption = useModernProtocol ? !parseBoolAttr(htmlAttrs["CrA"]) : parseBoolAttr(htmlAttrs["sCrA"])
        let skipCompression = useModernProtocol ? !parseBoolAttr(htmlAttrs["CoA"]) : parseBoolAttr(htmlAttrs["sCoA"])

        let wire = PronoteWireState(
            rootURLString: effectiveRootURL,
            sessionID: sessionID,
            accountTypeID: parsedAccountType,
            useModernProtocol: useModernProtocol,
            skipEncryption: skipEncryption,
            skipCompression: skipCompression,
            useRSAForIV: parseBoolAttr(htmlAttrs["http"]),
            rsaModulusHex: htmlAttrs["MR"] ?? defaultModulusHex,
            rsaExponentHex: htmlAttrs["ER"] ?? defaultExponentHex,
            urlSession: urlSession
        )

        // 1. FonctionParametres
        let uuidValue: String
        if wire.useRSAForIV {
            let encIV = try PronoteCrypto.rsaEncryptPKCS1(
                modulusHex: wire.rsaModulusHex,
                exponentHex: wire.rsaExponentHex,
                plaintext: wire.aesIV
            )
            uuidValue = encIV.base64EncodedString()
        } else {
            uuidValue = wire.aesIV.base64EncodedString()
        }

        let infoResp = try await wire.call(
            functionName: "FonctionParametres",
            donnees: ["identifiantNav": NSNull(), "Uuid": uuidValue],
            onglet: nil
        )
        let infoData = extractDonnees(from: infoResp)
        let general = infoData["General"] as? [String: Any] ?? [:]
        let versionPN = (general["versionPN"] as? String)?.nilIfEmpty

        // 2. Identification
        var effectiveUsername = username
        var effectiveSecret = secret

        let identResp = try await wire.call(
            functionName: "Identification",
            donnees: [
                "genreConnexion": 0,
                "genreEspace": wire.accountTypeID,
                "identifiant": effectiveUsername,
                "pourENT": false,
                "enConnexionAuto": false,
                "demandeConnexionAuto": false,
                "demandeConnexionAppliMobile": isQRCodeInitialAuth,
                "demandeConnexionAppliMobileJeton": isQRCodeInitialAuth,
                "enConnexionAppliMobile": !isQRCodeInitialAuth,
                "uuidAppliMobile": deviceUUID,
                "loginTokenSAV": ""
            ],
            onglet: nil
        )
        let identData = extractDonnees(from: identResp)
        if asFlagBool(identData["modeCompLog"]) {
            effectiveUsername = effectiveUsername.lowercased()
        }
        if asFlagBool(identData["modeCompMdp"]) {
            effectiveSecret = effectiveSecret.lowercased()
        }
        let resolvedLogin = (identData["login"] as? String)?.nilIfEmpty ?? username

        guard let challengeRaw = (identData["challenge"] as? String)?.nilIfEmpty else {
            throw PronoteQRError.invalidResponse("Challenge d'authentification absent")
        }

        let alea = identData["alea"] as? String ?? ""
        let passwordHash = PronoteCrypto.sha256HexUpper(alea + effectiveSecret)
        let challengeKey = Data((effectiveUsername + passwordHash).utf8)

        let solvedChallengeHex = try solveAuthenticationChallenge(
            challengeRaw: challengeRaw,
            challengeKey: challengeKey,
            aesIV: wire.aesIV,
            versionPN: versionPN,
            useModernProtocol: useModernProtocol
        )

        // 3. Authentification
        let authResp = try await wire.call(
            functionName: "Authentification",
            donnees: [
                "connexion": 0,
                "challenge": solvedChallengeHex,
                "espace": wire.accountTypeID
            ],
            onglet: nil
        )
        let authData = extractDonnees(from: authResp)

        if let acces = authData["Acces"] as? Int, acces != 0 {
            if acces == 1 && isQRCodeInitialAuth {
                throw PronoteQRError.qrCodeExpired
            }
            throw PronoteQRError.pronoteAPIError(describeAccesError(acces))
        }

        guard let encryptedCleHex = authData["cle"] as? String,
              let encryptedCleBytes = Data(hexString: encryptedCleHex),
              let decryptedCleData = try? PronoteCrypto.aesCBCDecrypt(data: encryptedCleBytes, key: challengeKey, iv: wire.aesIV),
              let decryptedCleStr = String(data: decryptedCleData, encoding: .utf8) else {
            if isQRCodeInitialAuth {
                throw PronoteQRError.qrCodeExpired
            }
            throw PronoteQRError.invalidResponse("Cle de session non recue")
        }

        let newAESKeyBytes = decryptedCleStr
            .split(separator: ",")
            .compactMap { UInt8($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard !newAESKeyBytes.isEmpty else {
            throw PronoteQRError.invalidResponse("Cle AES de session invalide")
        }
        wire.aesKey = Data(newAESKeyBytes)

        if let actionsRaw = (authData["actionsDoubleAuth"] as? [String: Any])?["V"] as? String,
           let actionsData = actionsRaw.data(using: .utf8),
           let actions = try? JSONSerialization.jsonObject(with: actionsData) as? [Int],
           actions.contains(3) || actions.contains(5) {
            throw PronoteQRError.unsupportedTwoFactor
        }

        let nextToken = (authData["jetonConnexionAppliMobile"] as? String)?.nilIfEmpty ?? effectiveSecret

        // 4. ParametresUtilisateur -> infos élève & ressource principale
        let userResp = try await wire.call(functionName: "ParametresUtilisateur", donnees: [:], onglet: nil)
        let userData = extractDonnees(from: userResp)
        let rawRessource = userData["ressource"] as? [String: Any] ?? [:]
        let childList = (rawRessource["listeRessources"] as? [[String: Any]])
        let targetResource = childList?.first ?? rawRessource

        let studentName = (targetResource["L"] as? String)?.nilIfEmpty ?? "Élève Pronote"
        let schoolName = ((rawRessource["Etablissement"] as? [String: Any])?["V"] as? [String: Any])?["L"] as? String

        // 5. Récupère l'emploi du temps sur 6 semaines (semaine passée -> +4 semaines)
        let premierLundiStr = ((general["PremierLundi"] as? [String: Any])?["V"] as? String) ?? ""
        let startDay = parsePronoteDate(premierLundiStr) ?? Date()
        let endHoursList = ((general["ListeHeuresFin"] as? [String: Any])?["V"] as? [[String: Any]]) ?? []
        let placesPerDay = max(1, (general["PlacesParJour"] as? Int) ?? max(1, endHoursList.count - 1))

        let currentWeek = max(1, pronoteWeekNumber(for: Date(), startDay: startDay))
        let weekRange = max(1, currentWeek - 1)...(currentWeek + 4)

        let serviceLabel = customDisplayName ?? "Pronote (\(studentName))"
        let eventSource = CalendarEventSource.service(
            serviceID: serviceID,
            serviceName: serviceLabel,
            provider: .pronote,
            color: color
        )

        var collectedEvents: [CalendarUnifiedEvent] = []
        var seenEventKeys: Set<String> = []
        var discoveredICalURL: String?

        for week in weekRange {
            guard let ttResp = try? await wire.call(
                functionName: "PageEmploiDuTemps",
                donnees: [
                    "estEDTPermanence": false,
                    "avecAbsencesEleve": false,
                    "avecRessourcesLibrePiedHoraire": false,
                    "avecAbsencesRessource": true,
                    "avecInfosPrefsGrille": true,
                    "avecConseilDeClasse": true,
                    "avecCoursSortiePeda": true,
                    "avecDisponibilites": true,
                    "NumeroSemaine": week,
                    "numeroSemaine": week,
                    "Ressource": targetResource,
                    "ressource": targetResource
                ],
                onglet: 16
            ) else {
                continue
            }

            let ttData = extractDonnees(from: ttResp)
            if discoveredICalURL == nil,
               asFlagBool(ttData["avecExportICal"]),
               let paramICal = (ttData["ParametreExportiCal"] as? String)?.nilIfEmpty,
               let versionPN = (general["versionPN"] as? String)?.nilIfEmpty {
                // Reconstruit l'URL iCal quand l'export est activé sur le serveur
                if paramICal.contains("icalsecurise=") {
                    discoveredICalURL = "\(effectiveRootURL)/ical/mesinformations.ics?\(paramICal)&version=\(versionPN)"
                }
            }

            let lessons = ttData["ListeCours"] as? [[String: Any]] ?? []
            for lesson in lessons {
                guard let mapped = parseLesson(
                    lesson,
                    endHoursList: endHoursList,
                    placesPerDay: placesPerDay,
                    source: eventSource
                ) else {
                    continue
                }
                if seenEventKeys.insert(mapped.id).inserted {
                    collectedEvents.append(mapped)
                }
            }
        }

        // Tente aussi PageInfosPerso (onglet 16) si iCal direct existe
        if discoveredICalURL == nil,
           let persResp = try? await wire.call(functionName: "PageInfosPerso", donnees: [:], onglet: 16) {
            let persData = extractDonnees(from: persResp)
            if let icalObj = (persData["iCal"] as? [String: Any]),
               let liste = (icalObj["liste"] as? [String: Any]),
               let arr = liste["V"] as? [[String: Any]],
               let first = arr.first,
               let paramICal = first["paramICal"] as? String,
               let paramSuppl = first["paramSuppl"] as? String,
               let versionPN = general["versionPN"] as? String {
                discoveredICalURL = "\(effectiveRootURL)/ical/mesinformations.ics?icalsecurise=\(paramICal)&version=\(versionPN)&param=\(paramSuppl)"
            }
        }

        return PronoteQRAuthSessionResult(
            rootURLString: effectiveRootURL,
            accountTypeID: parsedAccountType,
            studentName: studentName,
            schoolName: schoolName,
            username: resolvedLogin,
            nextTimeToken: nextToken,
            deviceUUID: deviceUUID,
            iCalFeedURLString: discoveredICalURL,
            initialEvents: collectedEvents.sorted { $0.startDate < $1.startDate }
        )
    }

    private static func effectiveRootURLFromConfig(rootURLString: String) -> String {
        var cleaned = rootURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasSuffix("/") { cleaned.removeLast() }
        return cleaned
    }

    private static func resolveEffectiveRootURL(from responseURL: URL?, fallback: String) -> String {
        guard let url = responseURL,
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return fallback
        }
        comps.query = nil
        comps.fragment = nil
        guard comps.path.lowercased().hasSuffix(".html"),
              let cleanURL = comps.url else {
            return fallback
        }
        var root = cleanURL.deletingLastPathComponent().absoluteString
        while root.hasSuffix("/") { root.removeLast() }
        return root.isEmpty ? fallback : root
    }

    private static func solveAuthenticationChallenge(
        challengeRaw: String,
        challengeKey: Data,
        aesIV: Data,
        versionPN: String?,
        useModernProtocol: Bool
    ) throws -> String {
        let challengeInputData: Data
        if isPronoteVersionAtLeast(versionPN, target: [2026, 2, 5, 6]) {
            // PRONOTE 2026.2.5.6+ attend le chiffrement direct du challenge sans decrypter ni retirer d'alea.
            challengeInputData = Data(challengeRaw.utf8)
        } else if let challengeBytes = Data(hexString: challengeRaw),
                  challengeBytes.count % kCCBlockSizeAES128 == 0,
                  let decrypted = try? PronoteCrypto.aesCBCDecrypt(data: challengeBytes, key: challengeKey, iv: aesIV),
                  let decStr = String(data: decrypted, encoding: .utf8),
                  !decStr.isEmpty,
                  !decStr.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            let unscrambled = String(decStr.enumerated().compactMap { $0.offset % 2 == 0 ? $0.element : nil })
            challengeInputData = Data(unscrambled.utf8)
        } else {
            // Repli direct (instances 2026.2.5+ dont la versionPN n'est pas explicitee)
            challengeInputData = Data(challengeRaw.utf8)
        }

        let encrypted = try PronoteCrypto.aesCBCEncrypt(data: challengeInputData, key: challengeKey, iv: aesIV)
        let hex = encrypted.hexEncodedString()
        return useModernProtocol ? hex : hex.uppercased()
    }

    private static func isPronoteVersionAtLeast(_ version: String?, target: [Int]) -> Bool {
        guard let version = version?.trimmingCharacters(in: .whitespacesAndNewlines),
              !version.isEmpty else {
            return false
        }
        let parts = version.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty else { return false }
        let count = max(parts.count, target.count)
        for idx in 0..<count {
            let lhs = idx < parts.count ? parts[idx] : 0
            let rhs = idx < target.count ? target[idx] : 0
            if lhs != rhs {
                return lhs > rhs
            }
        }
        return true
    }

    // MARK: - Parseurs Pronote HTML / Leçons / Dates

    private static func resolveMobilePageAndRoot(from rawURL: String) throws -> (pageURL: URL, rootURLString: String, accountTypeID: Int) {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host else {
            throw PronoteQRError.invalidQRCodeData
        }

        var pathParts = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var last = pathParts.last ?? ""
        let lowerLast = last.lowercased()

        if lowerLast.hasSuffix(".html") {
            if !lowerLast.hasPrefix("mobile.") {
                last = "mobile." + last
                pathParts[pathParts.count - 1] = last
            }
        } else {
            last = "mobile.eleve.html"
            pathParts.append(last)
        }

        let accountTypeID = accountMappings.first(where: { $0.mobileFile == last.lowercased() })?.id ?? 6
        let rootParts = pathParts.dropLast()
        let rootPath = rootParts.isEmpty ? "" : "/" + rootParts.joined(separator: "/")
        let portPart = url.port.map { ":\($0)" } ?? ""
        let rootURLString = "\(scheme)://\(host)\(portPart)\(rootPath)"

        var finalComps = URLComponents()
        finalComps.scheme = scheme
        finalComps.host = host
        finalComps.port = url.port
        finalComps.path = "/" + pathParts.joined(separator: "/")

        guard let pageURL = finalComps.url else {
            throw PronoteQRError.invalidQRCodeData
        }
        return (pageURL, rootURLString, accountTypeID)
    }

    private static func extractStartAttributes(from html: String) throws -> [String: String] {
        if html.contains("Votre adresse IP est provisoirement suspendue") {
            throw PronoteQRError.serverSuspendedOrUnavailable("Adresse IP temporairement suspendue par le serveur Pronote.")
        }
        if html.contains("Le site n'est pas disponible") {
            throw PronoteQRError.serverSuspendedOrUnavailable("Le serveur Pronote est momentanement indisponible.")
        }

        let compact = html
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")

        guard let regex = try? NSRegularExpression(pattern: "Start\\(\\{([^}]*)\\}\\)"),
              let match = regex.firstMatch(in: compact, range: NSRange(location: 0, length: (compact as NSString).length)) else {
            throw PronoteQRError.invalidResponse("Bloc Start({...}) introuvable dans la page Pronote")
        }

        let inner = (compact as NSString).substring(with: match.range(at: 1))
        var result: [String: String] = [:]
        for entry in inner.split(separator: ",") {
            let pair = entry.split(separator: ":", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let key = pair[0].trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            let val = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            result[key] = val
        }
        return result
    }

    private static func parseLesson(
        _ dict: [String: Any],
        endHoursList: [[String: Any]],
        placesPerDay: Int,
        source: CalendarEventSource
    ) -> CalendarUnifiedEvent? {
        guard let lessonID = (dict["N"] as? String)?.nilIfEmpty,
              let startStr = ((dict["DateDuCours"] as? [String: Any])?["V"] as? String),
              let startDate = parsePronoteDate(startStr) else {
            return nil
        }

        let endDate: Date
        if let endStr = (dict["DateDuCoursFin"] as? [String: Any])?["V"] as? String,
           let explicitEnd = parsePronoteDate(endStr),
           explicitEnd > startDate {
            endDate = explicitEnd
        } else if let place = dict["place"] as? Int, let duree = dict["duree"] as? Int, !endHoursList.isEmpty {
            let endPos = (place % placesPerDay) + duree - 1
            if let timeObj = endHoursList.first(where: { ($0["G"] as? Int) == endPos }),
               let hhmm = timeObj["L"] as? String,
               let parsedEnd = applyHourLabel(hhmm, to: startDate),
               parsedEnd > startDate {
                endDate = parsedEnd
            } else {
                endDate = startDate.addingTimeInterval(TimeInterval(max(1, duree) * 1800))
            }
        } else {
            endDate = startDate.addingTimeInterval(3600)
        }

        var subjectName: String?
        var teachers: [String] = []
        var classrooms: [String] = []
        var groups: [String] = []

        let contents = ((dict["ListeContenus"] as? [String: Any])?["V"] as? [[String: Any]]) ?? []
        for item in contents {
            guard let g = item["G"] as? Int, let label = (item["L"] as? String)?.nilIfEmpty else { continue }
            switch g {
            case 16:
                subjectName = label
            case 3:
                teachers.append(label)
            case 17:
                classrooms.append(label)
            case 2:
                groups.append(label)
            default:
                break
            }
        }

        let title = subjectName ?? groups.first ?? (dict["Statut"] as? String)?.nilIfEmpty ?? "Cours Pronote"
        let location = classrooms.isEmpty ? nil : classrooms.joined(separator: ", ")
        let status = (dict["Statut"] as? String)?.nilIfEmpty
        let memo = (dict["memo"] as? String)?.nilIfEmpty
        let isOuting = asFlagBool(dict["estSortiePedagogique"])
        let isCancelledFlag = asFlagBool(dict["estAnnule"])

        var noteLines: [String] = []
        if !teachers.isEmpty { noteLines.append("Professeur : \(teachers.joined(separator: ", "))") }
        if !groups.isEmpty { noteLines.append("Groupe : \(groups.joined(separator: ", "))") }
        if let status { noteLines.append("Statut : \(status)") }
        if isOuting { noteLines.append("Sortie pédagogique") }
        if let memo { noteLines.append(memo) }
        let notesText = noteLines.isEmpty ? nil : noteLines.joined(separator: "\n")

        let classified = CalendarStatusClassifier.classify(
            statusRaw: isCancelledFlag ? "CANCELLED" : nil,
            categoriesRaw: status,
            title: title,
            notes: [status, notesText].compactMap { $0 }.joined(separator: " "),
            location: location
        )

        let isCancelled = isCancelledFlag || classified.isCancelled
        let modKind: CalendarModificationKind = isCancelled ? classified.kind : (classified.kind == .none && status != nil ? .modifiedOrRoomChanged : classified.kind)
        let reason = classified.reason ?? (isCancelledFlag ? (status ?? "Cours annulé") : status)

        let sourceIDPrefix: String
        if case .service(let sID, _, _, _) = source {
            sourceIDPrefix = sID.uuidString
        } else {
            sourceIDPrefix = "pronote"
        }
        return CalendarUnifiedEvent(
            id: "\(sourceIDPrefix)::\(lessonID)::\(Int(startDate.timeIntervalSince1970))",
            uid: lessonID,
            title: title,
            startDate: startDate,
            endDate: endDate,
            isAllDay: false,
            location: location,
            notes: notesText,
            isCancelled: isCancelled,
            modificationKind: modKind,
            absenceReason: reason,
            mergedSources: [],
            source: source
        )
    }

    private static func extractDonnees(from response: [String: Any]) -> [String: Any] {
        if let inner = response["donnees"] as? [String: Any] { return inner }
        if let inner = response["data"] as? [String: Any] { return inner }
        return response
    }

    private static func parseBoolAttr(_ val: String?) -> Bool {
        guard let v = val?.lowercased() else { return false }
        return v == "true" || v == "1"
    }

    private static func asFlagBool(_ anyVal: Any?) -> Bool {
        if let b = anyVal as? Bool { return b }
        if let n = anyVal as? Int { return n != 0 }
        if let s = anyVal as? String { return s == "1" || s.lowercased() == "true" }
        return false
    }

    private static func describeAccesError(_ code: Int) -> String {
        switch code {
        case 1: return "Identifiant ou jeton QR code invalide."
        case 2: return "Acces refuse : compte mobile non autorise."
        case 5: return "Connexion suspendue temporairement."
        default: return "Code d'erreur Pronote \(code)."
        }
    }

    private static func pronoteWeekNumber(for date: Date, startDay: Date) -> Int {
        var parisCal = Calendar(identifier: .gregorian)
        parisCal.timeZone = TimeZone(identifier: "Europe/Paris") ?? .current
        let dComp = parisCal.dateComponents([.year, .month, .day], from: date)
        let sComp = parisCal.dateComponents([.year, .month, .day], from: startDay)

        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let utcD = utcCal.date(from: dComp),
              let utcS = utcCal.date(from: sComp) else {
            return 1
        }
        let days = Int(floor(utcD.timeIntervalSince(utcS) / 86_400))
        return 1 + (days >= 0 ? days / 7 : (days - 6) / 7)
    }

    private static func parsePronoteDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for fmt in ["dd/MM/yyyy HH:mm:ss", "dd/MM/yy HH'h'mm", "dd/MM/yyyy"] {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "Europe/Paris") ?? .current
            f.dateFormat = fmt
            if let d = f.date(from: trimmed) {
                return d
            }
        }
        return nil
    }

    private static func applyHourLabel(_ hhmm: String, to date: Date) -> Date? {
        let cleaned = hhmm.replacingOccurrences(of: "h", with: ":")
        let parts = cleaned.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Paris") ?? .current
        var comps = cal.dateComponents([.year, .month, .day], from: date)
        comps.hour = parts[0]
        comps.minute = parts[1]
        comps.second = 0
        return cal.date(from: comps)
    }
}

// MARK: - Transport chiffré Pronote (AES-CBC-128 / MD5 / raw Deflate)

private final class PronoteWireState {
    let rootURLString: String
    let sessionID: Int
    let accountTypeID: Int
    let useModernProtocol: Bool
    let skipEncryption: Bool
    let skipCompression: Bool
    let useRSAForIV: Bool
    let rsaModulusHex: String
    let rsaExponentHex: String
    let urlSession: URLSession

    var aesIV: Data
    var aesKey: Data = Data()
    var order: Int = 0

    init(
        rootURLString: String,
        sessionID: Int,
        accountTypeID: Int,
        useModernProtocol: Bool,
        skipEncryption: Bool,
        skipCompression: Bool,
        useRSAForIV: Bool,
        rsaModulusHex: String,
        rsaExponentHex: String,
        urlSession: URLSession
    ) {
        self.rootURLString = rootURLString
        self.sessionID = sessionID
        self.accountTypeID = accountTypeID
        self.useModernProtocol = useModernProtocol
        self.skipEncryption = skipEncryption
        self.skipCompression = skipCompression
        self.useRSAForIV = useRSAForIV
        self.rsaModulusHex = rsaModulusHex
        self.rsaExponentHex = rsaExponentHex
        self.urlSession = urlSession
        self.aesIV = PronoteCrypto.randomBytes(count: 16)
    }

    func call(functionName: String, donnees: [String: Any], onglet: Int?) async throws -> [String: Any] {
        order += 1
        let activeIV = (order == 1) ? Data() : aesIV

        let dataKey = useModernProtocol ? "data" : "donnees"
        let sigKey = useModernProtocol ? "Signature" : "_Signature_"
        var innerDict: [String: Any] = [dataKey: donnees]
        if let onglet {
            innerDict[sigKey] = ["onglet": onglet]
        }

        let jsonData = try JSONSerialization.data(withJSONObject: innerDict)
        var payloadObj: Any

        if !skipCompression {
            let hexOfJSON = jsonData.hexEncodedString().lowercased()
            let deflated = try PronoteCrypto.deflateRaw(Data(hexOfJSON.utf8))
            if !skipEncryption {
                let encrypted = try PronoteCrypto.aesCBCEncrypt(data: deflated, key: aesKey, iv: activeIV)
                payloadObj = encrypted.hexEncodedString().uppercased()
            } else {
                payloadObj = deflated.hexEncodedString().uppercased()
            }
        } else if !skipEncryption {
            let encrypted = try PronoteCrypto.aesCBCEncrypt(data: jsonData, key: aesKey, iv: activeIV)
            payloadObj = encrypted.hexEncodedString().uppercased()
        } else {
            payloadObj = innerDict
        }

        let orderRawHex = try PronoteCrypto.aesCBCEncrypt(
            data: Data("\(order)".utf8),
            key: aesKey,
            iv: activeIV
        ).hexEncodedString()
        let orderEncHex = useModernProtocol ? orderRawHex : orderRawHex.uppercased()

        let endpointString = "\(rootURLString)/appelfonction/\(accountTypeID)/\(sessionID)/\(orderEncHex)"
        guard let url = URL(string: endpointString) else {
            throw PronoteQRError.invalidQRCodeData
        }

        let envelope: [String: Any]
        if useModernProtocol {
            envelope = [
                "session": sessionID,
                "no": orderEncHex,
                "id": functionName,
                "dataSec": payloadObj
            ]
        } else {
            envelope = [
                "session": sessionID,
                "numeroOrdre": orderEncHex,
                "nom": functionName,
                "donneesSec": payloadObj
            ]
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(PronoteQRClient.mobileUserAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: envelope)

        let (respData, response): (Data, URLResponse)
        do {
            (respData, response) = try await urlSession.data(for: req)
        } catch {
            throw PronoteQRError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw PronoteQRError.pronoteAPIError("HTTP \(status)")
        }

        guard let rootJSON = try? JSONSerialization.jsonObject(with: respData) as? [String: Any] else {
            if let rawText = String(data: respData, encoding: .utf8) {
                if rawText.contains("adresse IP a") || rawText.contains("adresse IP est") {
                    throw PronoteQRError.serverSuspendedOrUnavailable("Adresse IP bloquee par Pronote.")
                }
                if rawText.contains("La page a expir") {
                    throw PronoteQRError.sessionExpiredOrProtocolMismatch(
                        usedModern: useModernProtocol,
                        message: "Session Pronote expiree"
                    )
                }
            }
            throw PronoteQRError.invalidResponse("JSON non valide")
        }

        if let errObj = rootJSON["Erreur"] as? [String: Any] {
            let errCode = errObj["G"] as? Int
            let titre = errObj["Titre"] as? String ?? "Erreur serveur Pronote"
            if errCode == 11 || titre.contains("La page a expir") {
                throw PronoteQRError.sessionExpiredOrProtocolMismatch(usedModern: useModernProtocol, message: titre)
            }
            throw PronoteQRError.pronoteAPIError(titre)
        }

        order += 1
        let responseIV = (order == 1) ? Data() : aesIV

        let rawSec = rootJSON["dataSec"] ?? rootJSON["donneesSec"]
        if let dictSec = rawSec as? [String: Any] {
            return dictSec
        }

        guard let hexSec = rawSec as? String else {
            throw PronoteQRError.invalidResponse("donneesSec absent")
        }

        var workingBytes: Data
        if !skipEncryption {
            guard let encBytes = Data(hexString: hexSec) else {
                throw PronoteQRError.invalidResponse("donneesSec hex invalide")
            }
            workingBytes = try PronoteCrypto.aesCBCDecrypt(data: encBytes, key: aesKey, iv: responseIV)
        } else {
            if let rawBytes = Data(hexString: hexSec) {
                workingBytes = rawBytes
            } else {
                workingBytes = Data(hexSec.utf8)
            }
        }

        if !skipCompression {
            workingBytes = try PronoteCrypto.inflateRaw(workingBytes)
        }

        guard let decodedDict = try JSONSerialization.jsonObject(with: workingBytes) as? [String: Any] else {
            throw PronoteQRError.invalidResponse("Payload JSON dechiffre invalide")
        }
        return decodedDict
    }
}

private enum PronoteCrypto {
    static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    static func md5(_ data: Data) -> Data {
        Data(Insecure.MD5.hash(data: data))
    }

    static func sha256HexUpper(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return Data(digest).hexEncodedString().uppercased()
    }

    static func aesCBCEncrypt(data: Data, key: Data, iv: Data) throws -> Data {
        try crypt(operation: CCOperation(kCCEncrypt), data: data, key: key, iv: iv)
    }

    static func aesCBCDecrypt(data: Data, key: Data, iv: Data) throws -> Data {
        try crypt(operation: CCOperation(kCCDecrypt), data: data, key: key, iv: iv)
    }

    private static func crypt(operation: CCOperation, data: Data, key: Data, iv: Data) throws -> Data {
        let md5Key = md5(key)
        let md5IV = iv.isEmpty ? Data(repeating: 0, count: kCCBlockSizeAES128) : md5(iv)

        let outCapacity = data.count + kCCBlockSizeAES128
        var outBytes = [UInt8](repeating: 0, count: outCapacity)
        var outLength: size_t = 0

        let status = md5Key.withUnsafeBytes { keyPtr in
            md5IV.withUnsafeBytes { ivPtr in
                data.withUnsafeBytes { dataPtr in
                    outBytes.withUnsafeMutableBytes { outPtr in
                        CCCrypt(
                            operation,
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, kCCKeySizeAES128,
                            ivPtr.baseAddress,
                            dataPtr.baseAddress, data.count,
                            outPtr.baseAddress, outCapacity,
                            &outLength
                        )
                    }
                }
            }
        }

        guard status == kCCSuccess else {
            throw PronoteQRError.invalidPinCode
        }
        return Data(outBytes.prefix(outLength))
    }

    static func rsaEncryptPKCS1(modulusHex: String, exponentHex: String, plaintext: Data) throws -> Data {
        guard let modData = Data(hexString: modulusHex),
              let expData = Data(hexString: exponentHex) else {
            throw PronoteQRError.invalidResponse("Cle RSA Pronote invalide")
        }

        let derKey = encodeDERPublicKey(modulus: modData, exponent: expData)
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits as String: modData.count * 8
        ]
        var error: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(derKey as CFData, attrs as CFDictionary, &error) else {
            throw PronoteQRError.invalidResponse("Impossible de charger la cle RSA")
        }
        guard let cipher = SecKeyCreateEncryptedData(secKey, .rsaEncryptionPKCS1, plaintext as CFData, &error) as Data? else {
            throw PronoteQRError.invalidResponse("Echec chiffrement RSA")
        }
        return cipher
    }

    private static func encodeDERPublicKey(modulus: Data, exponent: Data) -> Data {
        let modPart = derInteger(modulus)
        let expPart = derInteger(exponent)
        var body = Data()
        body.append(modPart)
        body.append(expPart)
        var seq = Data([0x30])
        seq.append(derLength(body.count))
        seq.append(body)
        return seq
    }

    private static func derInteger(_ raw: Data) -> Data {
        var bytes = [UInt8](raw)
        while bytes.count > 1 && bytes.first == 0 {
            bytes.removeFirst()
        }
        if let first = bytes.first, first & 0x80 != 0 {
            bytes.insert(0x00, at: 0)
        }
        var out = Data([0x02])
        out.append(derLength(bytes.count))
        out.append(contentsOf: bytes)
        return out
    }

    private static func derLength(_ count: Int) -> Data {
        if count < 0x80 {
            return Data([UInt8(count)])
        }
        var n = count
        var lenBytes: [UInt8] = []
        while n > 0 {
            lenBytes.insert(UInt8(n & 0xFF), at: 0)
            n >>= 8
        }
        return Data([0x80 | UInt8(lenBytes.count)] + lenBytes)
    }

    static func deflateRaw(_ input: Data) throws -> Data {
        guard !input.isEmpty else { return Data() }
        let cap = max(input.count * 2 + 128, 1024)
        var out = [UInt8](repeating: 0, count: cap)
        let written = input.withUnsafeBytes { srcPtr -> Int in
            guard let base = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return out.withUnsafeMutableBufferPointer { dstBuf -> Int in
                guard let dstBase = dstBuf.baseAddress else { return 0 }
                return compression_encode_buffer(dstBase, cap, base, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else {
            throw PronoteQRError.invalidResponse("Echec compression requete")
        }
        return Data(out.prefix(written))
    }

    static func inflateRaw(_ input: Data) throws -> Data {
        guard !input.isEmpty else { return Data() }
        let capacities = [max(input.count * 8, 32_768), 262_144, 1_048_576, 4_194_304]
        for cap in capacities {
            var out = [UInt8](repeating: 0, count: cap)
            let written = input.withUnsafeBytes { srcPtr -> Int in
                guard let base = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return out.withUnsafeMutableBufferPointer { dstBuf -> Int in
                    guard let dstBase = dstBuf.baseAddress else { return 0 }
                    return compression_decode_buffer(dstBase, cap, base, input.count, nil, COMPRESSION_ZLIB)
                }
            }
            if written > 0 && written < cap {
                return Data(out.prefix(written))
            }
        }
        throw PronoteQRError.invalidResponse("Echec decompression reponse")
    }
}

private extension Data {
    init?(hexString: String) {
        let clean = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(clean.count / 2)
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let nextIdx = clean.index(idx, offsetBy: 2)
            guard let b = UInt8(clean[idx..<nextIdx], radix: 16) else { return nil }
            bytes.append(b)
            idx = nextIdx
        }
        self.init(bytes)
    }

    func hexEncodedString() -> String {
        map { String(format: "%02x", $0) }.joined()
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
