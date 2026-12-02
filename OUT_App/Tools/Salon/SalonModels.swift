import Foundation

/// Configuration Firebase Web utilisée par l'outil Salon de OUT (compatible avec le site web Salon).
struct SalonFirebaseConfig: Codable, Equatable {
    var apiKey: String
    var authDomain: String
    var projectId: String
    var appId: String?
    var webAppURL: String?
    var useEmulator: Bool = false
    var emulatorHost: String = "127.0.0.1"

    static let allowedKeys = [
        "apiKey",
        "authDomain",
        "projectId",
        "storageBucket",
        "messagingSenderId",
        "appId",
        "measurementId"
    ]

    static let defaultOUTSite = SalonFirebaseConfig(
        apiKey: "AIzaSyB5VBBoI7ITigfwfSVbE32YmE11x8wp5m4",
        authDomain: "out-salon-app.firebaseapp.com",
        projectId: "out-salon-app",
        appId: "1:357272611547:web:04c1886eb4fed2fcf07afe",
        webAppURL: "https://out-salon-app.web.app",
        useEmulator: false,
        emulatorHost: "127.0.0.1"
    )

    var normalizedWebAppBaseURL: URL? {
        guard let raw = webAppURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        let withScheme = raw.hasPrefix("http://") || raw.hasPrefix("https://") ? raw : "https://\(raw)"
        guard var comps = URLComponents(string: withScheme) else { return nil }
        comps.query = nil
        comps.fragment = nil
        return comps.url
    }

    static func parse(from rawInput: String, existingWebURL: String? = nil) throws -> SalonFirebaseConfig {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SalonError.invalidConfig("Collez l'objet firebaseConfig (JSON ou JavaScript) ou importez depuis l'URL du site.")
        }

        var map: [String: String] = [:]

        if let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in allowedKeys {
                if let val = json[key] as? String, !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    map[key] = val.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        } else {
            for key in allowedKeys {
                let pattern = "[\"']?\(key)[\"']?\\s*:\\s*[\"']([^\"']+)[\"']"
                if let regex = try? NSRegularExpression(pattern: pattern),
                   let match = regex.firstMatch(
                    in: trimmed,
                    range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
                   ),
                   let valueRange = Range(match.range(at: 1), in: trimmed) {
                    map[key] = String(trimmed[valueRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        guard let projectId = map["projectId"], !projectId.isEmpty else {
            throw SalonError.invalidConfig("Champ \"projectId\" introuvable dans la configuration Firebase.")
        }
        guard let apiKey = map["apiKey"], !apiKey.isEmpty else {
            throw SalonError.invalidConfig("Champ \"apiKey\" introuvable dans la configuration Firebase.")
        }

        let authDomain = map["authDomain"] ?? "\(projectId).firebaseapp.com"
        return SalonFirebaseConfig(
            apiKey: apiKey,
            authDomain: authDomain,
            projectId: projectId,
            appId: map["appId"],
            webAppURL: existingWebURL ?? "https://\(projectId).web.app",
            useEmulator: false,
            emulatorHost: "127.0.0.1"
        )
    }

    static func fetchFromHostingURL(_ urlString: String) async throws -> SalonFirebaseConfig {
        let clean = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            throw SalonError.invalidConfig("Saisissez l'URL de votre site Firebase Hosting (ex. https://mon-salon.web.app).")
        }
        let withScheme = clean.hasPrefix("http://") || clean.hasPrefix("https://") ? clean : "https://\(clean)"
        guard var comps = URLComponents(string: withScheme), comps.host != nil else {
            throw SalonError.invalidConfig("URL du site invalide.")
        }
        comps.query = nil
        comps.fragment = nil
        comps.path = "/__/firebase/init.json"

        guard let initURL = comps.url else {
            throw SalonError.invalidConfig("Impossible de construire l'URL /__/firebase/init.json.")
        }

        var req = URLRequest(url: initURL)
        req.timeoutInterval = 12
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SalonError.invalidConfig("Configuration Firebase introuvable sur \(initURL.absoluteString).")
        }
        let raw = String(decoding: data, as: UTF8.self)
        comps.path = ""
        return try parse(from: raw, existingWebURL: comps.url?.absoluteString)
    }
}

struct SalonAuthSession: Codable {
    var uid: String
    var idToken: String
    var refreshToken: String
    var expiresAtEpoch: TimeInterval
    var projectId: String

    var isExpiringSoon: Bool {
        Date().timeIntervalSince1970 >= (expiresAtEpoch - 90)
    }
}

enum SalonRole: String, Codable {
    case host
    case guest
}

enum SalonMemberStatus: String, Codable {
    case pending
    case approved
    case rejected
}

enum SalonTransferKind: String, Codable {
    case text
    case code
    case file

    var displayLabel: String {
        switch self {
        case .text: return "Texte"
        case .code: return "Code"
        case .file: return "Fichier"
        }
    }
}

struct SalonRoom: Equatable {
    let code: String
    let name: String
    let hostUid: String
    let status: String
    let approvedUids: [String]
    let createdAt: Date?
    let expiresAt: Date?
    let updateTime: String?
}

struct SalonMember: Identifiable, Equatable {
    var id: String { uid }
    let uid: String
    let displayName: String
    let role: SalonRole
    let status: SalonMemberStatus
    let joinedAt: Date?
    let lastSeen: Date?
    let reviewedAt: Date?
}

struct SalonTransfer: Identifiable, Equatable {
    let id: String
    let senderUid: String
    let senderName: String
    let kind: SalonTransferKind
    let title: String
    let fileName: String
    let mimeType: String
    let language: String
    let textBody: String
    let byteSize: Int64
    let chunkCount: Int
    let ready: Bool
    let recipientUids: [String]
    let ackedBy: [String]
    let createdAt: Date?
    let expiresAt: Date?
    let updateTime: String?
}

struct SalonChunk: Identifiable, Equatable {
    var id: Int { index }
    let index: Int
    let data: String
}

struct SalonCachedItem: Codable, Identifiable, Equatable {
    var id: String { cacheKey }
    let cacheKey: String
    let roomCode: String
    let transferId: String
    let kind: SalonTransferKind
    let title: String
    let fileName: String
    let mimeType: String
    let language: String
    let byteSize: Int64
    let senderUid: String
    let senderName: String
    let textBody: String
    let localFileName: String?
    let createdAtMs: TimeInterval
    let cachedAtMs: TimeInterval
    var purgedFromServer: Bool

    static func makeKey(roomCode: String, transferId: String) -> String {
        "\(roomCode):\(transferId)"
    }
}

enum SalonError: LocalizedError {
    case notConfigured
    case invalidConfig(String)
    case authFailed(String)
    case roomNotFound
    case roomClosedOrExpired
    case permissionDenied(String)
    case networkFailure(String)
    case invalidInput(String)
    case fileTooLarge(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Configurez d'abord votre projet Firebase."
        case .invalidConfig(let msg):
            return msg
        case .authFailed(let msg):
            return msg
        case .roomNotFound:
            return "Salon introuvable. Vérifiez le code."
        case .roomClosedOrExpired:
            return "Ce salon est fermé ou expiré."
        case .permissionDenied(let msg):
            return msg
        case .networkFailure(let msg):
            return msg
        case .invalidInput(let msg):
            return msg
        case .fileTooLarge(let msg):
            return msg
        }
    }
}
