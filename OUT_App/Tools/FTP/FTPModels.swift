import Foundation

/// Erreurs réseau et protocole FTP traduites en français.
enum FTPError: LocalizedError, Equatable {
    case invalidHost
    case invalidPort
    case notConnected
    case connectionTimeout
    case localNetworkDenied
    case connectionRefused(String, UInt16)
    case hostUnreachable(String)
    case passivePortTimeout(String, UInt16)
    case connectionFailed(String)
    case authenticationFailed(String)
    case passiveModeFailed(String)
    case serverError(Int, String)
    case fileAccessFailed(String)
    case transferCancelled
    case unexpectedDisconnect

    var errorDescription: String? {
        switch self {
        case .invalidHost:
            return "Adresse IP ou nom d'hôte FTP invalide."
        case .invalidPort:
            return "Port FTP invalide (1 à 65535)."
        case .notConnected:
            return "Aucune connexion FTP active."
        case .connectionTimeout:
            return "Délai de connexion dépassé. Vérifiez l'IP, le port, le même Wi-Fi et que le serveur FTP est actif."
        case .localNetworkDenied:
            return "Accès au réseau local refusé par iOS. Ouvrez Réglages > Confidentialité et sécurité > Réseau local et activez OUT."
        case .connectionRefused(let host, let port):
            return "Connexion refusée par \(host):\(port). Vérifiez que le serveur FTP est lancé sur ce port et non bloqué par un pare-feu."
        case .hostUnreachable(let host):
            return "Appareil \(host) injoignable. Vérifiez que l'iPhone est sur le même Wi-Fi et désactivez tout VPN."
        case .passivePortTimeout(let host, let port):
            return "Serveur joint, mais le canal de données passif (\(host):\(port)) ne répond pas. Activez l'option NAT ou vérifiez le pare-feu."
        case .connectionFailed(let msg):
            return "Connexion FTP impossible : \(msg)"
        case .authenticationFailed(let msg):
            return "Identifiant ou mot de passe refusé : \(msg)"
        case .passiveModeFailed(let msg):
            return "Impossible d'ouvrir le canal de données passif : \(msg)"
        case .serverError(let code, let msg):
            return "Erreur FTP \(code) : \(msg)"
        case .fileAccessFailed(let msg):
            return "Accès au fichier impossible : \(msg)"
        case .transferCancelled:
            return "Transfert annulé."
        case .unexpectedDisconnect:
            return "Le serveur FTP a fermé la connexion."
        }
    }
}

/// Profil de serveur FTP sauvegardé localement.
struct FTPServerProfile: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var host: String
    var port: UInt16
    var username: String
    var password: String
    var initialPath: String
    var forceControlHostForPassive: Bool
    var lastUsedAt: Date

    init(
        id: UUID = UUID(),
        name: String = "",
        host: String,
        port: UInt16 = 21,
        username: String = "anonymous",
        password: String = "",
        initialPath: String = "/",
        forceControlHostForPassive: Bool = false,
        lastUsedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.initialPath = initialPath
        self.forceControlHostForPassive = forceControlHostForPassive
        self.lastUsedAt = lastUsedAt
    }

    var displayTitle: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "\(host):\(port)" : trimmed
    }

    var subtitle: String {
        let userLabel = username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "anonymous" : username
        return "\(userLabel)@\(host):\(port)"
    }
}

/// État courant du client FTP.
enum FTPConnectionState: Equatable {
    case disconnected
    case connecting(String)
    case authenticating(String)
    case connected(host: String, path: String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var isBusy: Bool {
        switch self {
        case .connecting, .authenticating:
            return true
        case .disconnected, .connected:
            return false
        }
    }

    var statusText: String {
        switch self {
        case .disconnected:
            return "Déconnecté"
        case .connecting(let host):
            return "Connexion à \(host)..."
        case .authenticating(let host):
            return "Authentification (\(host))..."
        case .connected(let host, _):
            return host
        }
    }
}

/// Élément fichier ou dossier distant sur un serveur FTP.
struct FTPItem: Identifiable, Equatable, Hashable {
    var id: String { fullPath }
    let name: String
    let fullPath: String
    let isDirectory: Bool
    let size: Int64?
    let modifiedDate: Date?
    let permissions: String?

    var fileExtension: String {
        guard !isDirectory else { return "" }
        return (name as NSString).pathExtension.lowercased()
    }

    var formattedSize: String {
        if isDirectory {
            return "Dossier"
        }
        guard let size else { return "Taille inconnue" }
        return OUTFormatters.formatSize(size)
    }

    var formattedDate: String? {
        guard let modifiedDate else { return nil }
        return OUTFormatters.formatDate(modifiedDate)
    }
}

/// Critère de tri dans l'explorateur FTP.
enum FTPSortOption: Int, CaseIterable, Identifiable {
    case name
    case size
    case date

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .name: return "Nom"
        case .size: return "Taille"
        case .date: return "Date"
        }
    }
}

/// Portée de recherche de la barre de recherche FTP.
enum FTPSearchScope: Int, CaseIterable, Identifiable {
    case currentFolder
    case recursive

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .currentFolder: return "Dossier actuel"
        case .recursive: return "Sous-dossiers"
        }
    }
}

/// État observable isolé pour la barre de progression afin d'éviter de recalculer toute la liste pendant les transferts.
@MainActor
final class FTPTransferState: ObservableObject {
    @Published var task: FTPTransferTask?
}

/// Transfert FTP en cours (envoi ou récupération) avec vitesse instantanée.
struct FTPTransferTask: Identifiable, Equatable {
    enum Direction: Equatable {
        case upload
        case download

        var label: String {
            switch self {
            case .upload: return "Envoi"
            case .download: return "Récupération"
            }
        }
    }

    let id: UUID
    let filename: String
    let direction: Direction
    var bytesTransferred: Int64
    var totalBytes: Int64?
    var queueSummary: String?
    let startedAt: CFAbsoluteTime
    var bytesPerSecond: Double

    var progress: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(max(Double(bytesTransferred) / Double(totalBytes), 0.0), 1.0)
    }

    var progressPercent: Int? {
        guard let progress else { return nil }
        return min(max(Int((progress * 100.0).rounded()), 0), 100)
    }

    var compactMetricsText: String {
        if totalBytes == nil && filename.hasPrefix("Préparation") {
            return "Extraction depuis la photothèque..."
        }
        var parts: [String] = []
        if let totalBytes, totalBytes > 0 {
            parts.append("\(OUTFormatters.formatSize(bytesTransferred)) / \(OUTFormatters.formatSize(totalBytes))")
        } else {
            parts.append("\(direction.label) • \(OUTFormatters.formatSize(bytesTransferred))")
        }

        let speedStr = OUTFormatters.formatSpeed(bytesPerSecond)
        if !speedStr.isEmpty {
            parts.append(speedStr)
            if let totalBytes, totalBytes > bytesTransferred, bytesPerSecond > 1024 {
                let etaSec = Int((Double(totalBytes - bytesTransferred) / bytesPerSecond).rounded())
                if etaSec >= 60 {
                    parts.append("\(etaSec / 60)m \(etaSec % 60)s")
                } else if etaSec > 0 {
                    parts.append("\(etaSec)s")
                }
            }
        } else if totalBytes != nil {
            parts.insert(direction.label, at: 0)
        }
        return parts.joined(separator: " • ")
    }

    var progressPrimaryText: String {
        if let totalBytes, totalBytes > 0 {
            let pct = progressPercent ?? 0
            return "\(OUTFormatters.formatSize(bytesTransferred)) / \(OUTFormatters.formatSize(totalBytes)) (\(pct)%)"
        }
        return "\(direction.label) • \(OUTFormatters.formatSize(bytesTransferred))"
    }

    var progressSecondaryText: String {
        let speedStr = OUTFormatters.formatSpeed(bytesPerSecond)
        guard !speedStr.isEmpty else { return direction.label }
        if let totalBytes, totalBytes > bytesTransferred, bytesPerSecond > 1024 {
            let etaSec = Int((Double(totalBytes - bytesTransferred) / bytesPerSecond).rounded())
            if etaSec >= 60 {
                return "\(speedStr) • ~\(etaSec / 60)m \(etaSec % 60)s"
            } else if etaSec > 0 {
                return "\(speedStr) • ~\(etaSec)s"
            }
        }
        return speedStr
    }

    var statusLine: String {
        let secondary = progressSecondaryText
        return secondary == direction.label ? progressPrimaryText : "\(progressPrimaryText) • \(secondary)"
    }
}

/// Entrée du journal protocole FTP.
struct FTPLogEntry: Identifiable, Equatable {
    enum Direction: String {
        case cmd = "CMD"
        case rsp = "RSP"
        case info = "INFO"
        case err = "ERR"
    }

    let id = UUID()
    let timestamp = Date()
    let direction: Direction
    let message: String
}
