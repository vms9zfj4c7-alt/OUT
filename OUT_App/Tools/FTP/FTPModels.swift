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
struct FTPServerProfile: Identifiable, Codable, Equatable, Sendable {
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

/// Persistance partagée des serveurs FTP favoris entre l'interface et les actions Raccourcis iPhone.
enum FTPProfileStore {
    static let savedProfilesKey = "out_ftp_saved_profiles_v1"
    static let lastUsedProfileKey = "out_ftp_last_profile_v1"

    static func loadSavedProfiles() -> [FTPServerProfile] {
        guard let data = UserDefaults.standard.data(forKey: savedProfilesKey),
              let decoded = try? JSONDecoder().decode([FTPServerProfile].self, from: data) else {
            return []
        }
        return decoded.sorted { $0.lastUsedAt > $1.lastUsedAt }
    }

    static func saveProfiles(_ profiles: [FTPServerProfile]) {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: savedProfilesKey)
        }
    }

    static func loadLastUsedProfile() -> FTPServerProfile? {
        guard let data = UserDefaults.standard.data(forKey: lastUsedProfileKey),
              let decoded = try? JSONDecoder().decode(FTPServerProfile.self, from: data) else {
            return nil
        }
        return decoded
    }

    static func saveLastUsedProfile(_ profile: FTPServerProfile) {
        if let data = try? JSONEncoder().encode(profile) {
            UserDefaults.standard.set(data, forKey: lastUsedProfileKey)
        }
    }

    static func resolveProfile(
        savedProfileID: String?,
        host: String?,
        port: Int?,
        username: String?,
        password: String?
    ) -> FTPServerProfile? {
        let saved = loadSavedProfiles()
        var base: FTPServerProfile?
        if let savedProfileID, let uuid = UUID(uuidString: savedProfileID) {
            base = saved.first { $0.id == uuid }
        }
        if base == nil {
            base = loadLastUsedProfile() ?? saved.first
        }

        let cleanHost = host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedHost = cleanHost.isEmpty ? (base?.host.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") : cleanHost
        guard !resolvedHost.isEmpty else { return nil }

        let resolvedPortInt = port ?? Int(base?.port ?? 21)
        let clampedPort = UInt16(min(max(resolvedPortInt, 1), 65535))

        let cleanUser = username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedUser = cleanUser.isEmpty ? (base?.username ?? "anonymous") : cleanUser

        let resolvedPass = password ?? (base?.password ?? "")
        let resolvedInitial = base?.initialPath ?? "/"
        let forceNAT = base?.forceControlHostForPassive ?? false

        return FTPServerProfile(
            id: base?.id ?? UUID(),
            name: base?.name ?? "",
            host: resolvedHost,
            port: clampedPort,
            username: resolvedUser.isEmpty ? "anonymous" : resolvedUser,
            password: resolvedPass,
            initialPath: resolvedInitial,
            forceControlHostForPassive: forceNAT,
            lastUsedAt: Date()
        )
    }
}

/// Métadonnées d'un fichier stocké dans le Coffre local OUT (partagées avec Raccourcis iPhone).
struct OUTVaultFileRecord: Equatable, Identifiable {
    var id: String { relativePath }
    let relativePath: String
    let filename: String
    let folderPath: String
    let url: URL
    let size: Int64
    let modifiedAt: Date

    var relativeDisplayFolder: String {
        folderPath == "/" ? "Coffre OUT" : folderPath
    }
}

/// Suivi et indexation des fichiers du Coffre local OUT (dernier fichier téléchargé / enregistré).
enum OUTLocalFileStore {
    static let lastSavedPathKey = "out_last_saved_local_file_v1"
    static let lastDownloadedPathKey = "out_last_downloaded_local_file_v1"

    static func rootDirectory(fileManager: FileManager = .default) -> URL {
        let dir = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory.appendingPathComponent("OUTDocuments", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static func recordSavedFile(
        url: URL,
        isDownload: Bool,
        rootDir: URL? = nil,
        defaults: UserDefaults = .standard
    ) {
        let resolvedRoot = (rootDir ?? rootDirectory()).standardizedFileURL
        let resolvedFile = url.standardizedFileURL
        let storedValue = relativePath(of: resolvedFile, inside: resolvedRoot) ?? resolvedFile.path

        defaults.set(storedValue, forKey: lastSavedPathKey)
        if isDownload {
            defaults.set(storedValue, forKey: lastDownloadedPathKey)
        }
    }

    static func listFiles(
        in rootDir: URL? = nil,
        fileManager: FileManager = .default
    ) -> [OUTVaultFileRecord] {
        let baseDir = (rootDir ?? rootDirectory(fileManager: fileManager)).standardizedFileURL
        guard fileManager.fileExists(atPath: baseDir.path),
              let enumerator = fileManager.enumerator(
                  at: baseDir,
                  includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        var records: [OUTVaultFileRecord] = []
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isDirectory != true,
                  values.isRegularFile == true else {
                continue
            }
            let relPath = relativePath(of: fileURL.standardizedFileURL, inside: baseDir) ?? fileURL.lastPathComponent
            let folderRaw = (relPath as NSString).deletingLastPathComponent
            let folderPath = folderRaw.isEmpty ? "/" : folderRaw
            let size = Int64(values.fileSize ?? 0)
            let modified = values.contentModificationDate ?? .distantPast

            records.append(OUTVaultFileRecord(
                relativePath: relPath,
                filename: fileURL.lastPathComponent,
                folderPath: folderPath,
                url: fileURL,
                size: size,
                modifiedAt: modified
            ))
        }

        return records.sorted { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            return lhs.filename.localizedCaseInsensitiveCompare(rhs.filename) == .orderedAscending
        }
    }

    static func resolveFileURL(
        identifier: String,
        in rootDir: URL? = nil,
        fileManager: FileManager = .default
    ) -> URL? {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let baseDir = (rootDir ?? rootDirectory(fileManager: fileManager)).standardizedFileURL

        if !trimmed.hasPrefix("/") {
            let components = (trimmed as NSString).pathComponents
            guard !components.contains("..") else { return nil }
            let candidate = baseDir.appendingPathComponent(trimmed).standardizedFileURL
            if fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }

        let direct = URL(fileURLWithPath: trimmed).standardizedFileURL
        if direct.path.hasPrefix(baseDir.path), fileManager.fileExists(atPath: direct.path) {
            return direct
        }
        return nil
    }

    static func latestFileURL(
        preferDownloaded: Bool = true,
        in rootDir: URL? = nil,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) -> URL? {
        let baseDir = rootDir ?? rootDirectory(fileManager: fileManager)

        if preferDownloaded,
           let downloadedID = defaults.string(forKey: lastDownloadedPathKey),
           let resolved = resolveFileURL(identifier: downloadedID, in: baseDir, fileManager: fileManager) {
            return resolved
        }

        if let savedID = defaults.string(forKey: lastSavedPathKey),
           let resolved = resolveFileURL(identifier: savedID, in: baseDir, fileManager: fileManager) {
            return resolved
        }

        return listFiles(in: baseDir, fileManager: fileManager).first?.url
    }

    private static func relativePath(of fileURL: URL, inside rootDir: URL) -> String? {
        let rootPath = rootDir.path.hasSuffix("/") ? rootDir.path : rootDir.path + "/"
        let filePath = fileURL.path
        guard filePath.hasPrefix(rootPath) else { return nil }
        let rel = String(filePath.dropFirst(rootPath.count))
        return rel.isEmpty ? nil : rel
    }
}

/// Mémorisation partagée des dossiers FTP visités dans OUT pour les proposer dans Raccourcis iPhone.
enum FTPFolderHistoryStore {
    static let visitedFoldersKey = "out_ftp_visited_folders_v1"
    private static let maxStoredFolders = 80

    static func recordFolder(
        _ path: String,
        subdirectories: [String] = [],
        defaults: UserDefaults = .standard
    ) {
        let existing = loadRawStored(defaults: defaults)
        let current = FTPListingParser.normalizePath(path)

        var ordered: [String] = [current]
        for sub in subdirectories {
            let normSub = FTPListingParser.normalizePath(sub)
            if !ordered.contains(normSub) {
                ordered.append(normSub)
            }
        }
        for item in existing where !ordered.contains(item) {
            ordered.append(item)
        }
        if !ordered.contains("/") {
            ordered.append("/")
        }
        if ordered.count > maxStoredFolders {
            ordered = Array(ordered.prefix(maxStoredFolders))
        }
        defaults.set(ordered, forKey: visitedFoldersKey)
    }

    static func loadFolders(defaults: UserDefaults = .standard) -> [String] {
        var result: [String] = ["/"]
        for raw in loadRawStored(defaults: defaults) {
            let norm = FTPListingParser.normalizePath(raw)
            if !result.contains(norm) {
                result.append(norm)
            }
        }
        return result
    }

    static func lastVisitedFolder(defaults: UserDefaults = .standard) -> String {
        loadRawStored(defaults: defaults).first ?? "/"
    }

    private static func loadRawStored(defaults: UserDefaults) -> [String] {
        (defaults.stringArray(forKey: visitedFoldersKey) ?? [])
            .map { FTPListingParser.normalizePath($0) }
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

/// Transfert FTP en cours (envoi ou récupération) avec vitesse et ETA adaptatives.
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
    var estimatedRemainingSeconds: Int? = nil

    var progress: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(max(Double(bytesTransferred) / Double(totalBytes), 0.0), 1.0)
    }

    var progressPercent: Int? {
        guard let progress else { return nil }
        return min(max(Int((progress * 100.0).rounded()), 0), 100)
    }

    var formattedRemainingTime: String? {
        guard let etaSec = estimatedRemainingSeconds,
              let totalBytes,
              totalBytes > bytesTransferred else {
            return nil
        }
        return Self.formatETA(seconds: etaSec)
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
            if let eta = formattedRemainingTime {
                parts.append(eta)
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
        if let eta = formattedRemainingTime {
            return "\(speedStr) • \(eta)"
        }
        return speedStr
    }

    var statusLine: String {
        let secondary = progressSecondaryText
        return secondary == direction.label ? progressPrimaryText : "\(progressPrimaryText) • \(secondary)"
    }

    private static func formatETA(seconds: Int) -> String {
        if seconds <= 2 {
            return "Quelques secondes"
        }
        if seconds < 20 {
            return "\(seconds)s"
        }
        if seconds < 60 {
            return "~\(seconds)s"
        }
        if seconds < 3600 {
            let mins = seconds / 60
            let rem = seconds % 60
            return rem == 0 ? "~\(mins) min" : "~\(mins)m \(rem)s"
        }
        let hrs = seconds / 3600
        let mins = (seconds % 3600) / 60
        return mins == 0 ? "~\(hrs)h" : "~\(hrs)h \(mins)m"
    }
}

/// Estimateur adaptatif de débit et de temps restant (ETA) : filtre le bruit Wi-Fi tout en s'adaptant aux vrais changements de régime.
struct FTPAdaptiveTransferEstimator {
    private struct Sample {
        let time: CFAbsoluteTime
        let bytes: Int64
    }

    private var samples: [Sample] = []
    private var transferStartTime: CFAbsoluteTime = 0
    private var lastSampleTime: CFAbsoluteTime = 0
    private var lastSampleBytes: Int64 = 0
    private var lastTickTime: CFAbsoluteTime = 0

    private var fastRate: Double = 0
    private var slowRate: Double = 0
    private var hasMeasuredWindow: Bool = false
    private var displayedRate: Double = 0
    private var lastRateDisplayUpdate: CFAbsoluteTime = 0

    private var volatilityScore: Double = 0
    private var regimeDirection: Int = 0
    private var regimeStartTime: CFAbsoluteTime = 0
    private var lastRegimeShiftEndTime: CFAbsoluteTime = 0

    private var smoothedETASeconds: Double?
    private var displayedETASeconds: Int?
    private var lastETAStep: Int = 0
    private var lastETADisplayUpdate: CFAbsoluteTime = 0

    mutating func reset(startedAt: CFAbsoluteTime) {
        samples.removeAll(keepingCapacity: true)
        transferStartTime = startedAt
        lastSampleTime = startedAt
        lastSampleBytes = 0
        lastTickTime = startedAt
        fastRate = 0
        slowRate = 0
        hasMeasuredWindow = false
        displayedRate = 0
        lastRateDisplayUpdate = 0
        volatilityScore = 0
        regimeDirection = 0
        regimeStartTime = 0
        lastRegimeShiftEndTime = 0
        smoothedETASeconds = nil
        displayedETASeconds = nil
        lastETAStep = 0
        lastETADisplayUpdate = 0
    }

    mutating func update(transferred: Int64, totalBytes: Int64?, now: CFAbsoluteTime) -> (bytesPerSecond: Double, etaSeconds: Int?) {
        guard transferred > 0 else {
            return (displayedRate, displayedETASeconds)
        }

        // Ancre la fenêtre réseau sur le premier jalon réel pour neutraliser le pic initial de remplissage buffer OS
        if samples.isEmpty {
            samples.append(Sample(time: now, bytes: transferred))
            lastSampleTime = now
            lastSampleBytes = transferred
            lastTickTime = now
            return (displayedRate, displayedETASeconds)
        }

        let tickDt = max(0.0, now - lastTickTime)
        lastTickTime = now
        if let curETA = smoothedETASeconds {
            smoothedETASeconds = max(0.0, curETA - tickDt)
        }

        let elapsedSinceStart = max(0.20, now - transferStartTime)
        let dt = now - lastSampleTime
        var isRegimeShifting = false

        if dt >= 0.45 && transferred >= lastSampleBytes {
            let dBytes = transferred - lastSampleBytes
            let instantRate = Double(dBytes) / dt

            samples.append(Sample(time: now, bytes: transferred))
            let windowCutoff = now - 14.0
            while samples.count > 2, let first = samples.first, first.time < windowCutoff {
                samples.removeFirst()
            }

            let windowRate: Double
            if let oldest = samples.first, (now - oldest.time) >= 0.45 {
                windowRate = Double(max(0, transferred - oldest.bytes)) / (now - oldest.time)
            } else {
                windowRate = instantRate
            }

            if !hasMeasuredWindow {
                hasMeasuredWindow = true
                fastRate = windowRate
                slowRate = windowRate
            } else if elapsedSinceStart < 2.2 && smoothedETASeconds == nil {
                // Calibre le débit de base sur la moyenne glissante complète des 2 premières secondes
                fastRate += (1.0 - exp(-dt / 1.5)) * (instantRate - fastRate)
                slowRate = windowRate
            } else {
                let fastAlpha = 1.0 - exp(-dt / 3.0)
                fastRate += fastAlpha * (instantRate - fastRate)

                let instantDeviation = abs(windowRate - slowRate) / max(slowRate, 1024.0)
                let volAlpha = 1.0 - exp(-dt / 6.0)
                volatilityScore = min(2.0, max(0.0, volatilityScore + volAlpha * (instantDeviation - volatilityScore)))

                let ratio = fastRate / max(slowRate, 1024.0)
                let dir: Int
                if ratio >= 1.24 {
                    dir = 1
                } else if ratio <= 0.78 {
                    dir = -1
                } else {
                    dir = 0
                }

                if dir != 0 {
                    if dir == regimeDirection {
                        isRegimeShifting = (now - regimeStartTime) >= 3.2
                    } else {
                        regimeDirection = dir
                        regimeStartTime = now
                    }
                } else {
                    regimeDirection = 0
                    regimeStartTime = 0
                }

                if isRegimeShifting {
                    let adaptAlpha = 1.0 - exp(-dt / 2.4)
                    slowRate += adaptAlpha * (fastRate - slowRate)
                    lastRegimeShiftEndTime = now
                    if abs(fastRate - slowRate) / max(slowRate, 1024.0) < 0.10 {
                        regimeDirection = 0
                        regimeStartTime = 0
                    }
                } else {
                    let tau = (volatilityScore > 0.25) ? 18.0 : 12.0
                    let slowAlpha = 1.0 - exp(-dt / tau)
                    slowRate += slowAlpha * (windowRate - slowRate)
                }
            }

            if displayedRate <= 0 {
                displayedRate = slowRate
                lastRateDisplayUpdate = now
            } else if isRegimeShifting || (now - lastRateDisplayUpdate) >= 0.85 {
                let targetDisp = isRegimeShifting ? (fastRate * 0.45 + slowRate * 0.55) : (fastRate * 0.25 + slowRate * 0.75)
                let relDisp = abs(targetDisp - displayedRate) / max(displayedRate, 1024.0)
                if isRegimeShifting || relDisp >= 0.04 {
                    displayedRate = targetDisp
                    lastRateDisplayUpdate = now
                }
            }

            lastSampleTime = now
            lastSampleBytes = transferred
        } else if !hasMeasuredWindow && elapsedSinceStart >= 0.55 {
            let earlyRate = Double(transferred) / max(0.35, elapsedSinceStart)
            displayedRate = earlyRate
            lastRateDisplayUpdate = now
        }

        // Calcul intelligent de l'ETA : attend ~2,2s d'échantillons pour analyser la vitesse réelle avant d'afficher l'ETA
        if let totalBytes {
            if transferred >= totalBytes {
                smoothedETASeconds = 0
                displayedETASeconds = 0
            } else if elapsedSinceStart >= 2.2 && hasMeasuredWindow && samples.count >= 4 {
                let firstAnchor = samples.first!
                let activeWindowDt = now - firstAnchor.time
                let activeWindowRate = activeWindowDt >= 0.45
                    ? Double(max(0, transferred - firstAnchor.bytes)) / activeWindowDt
                    : slowRate
                let inPostShiftWindow = lastRegimeShiftEndTime > 0 && (now - lastRegimeShiftEndTime) < 15.0
                let baselineRate: Double
                if isRegimeShifting || inPostShiftWindow {
                    baselineRate = slowRate
                } else {
                    baselineRate = slowRate * 0.65 + activeWindowRate * 0.35
                }

                if baselineRate > 512.0 {
                    let remaining = Double(totalBytes - transferred)
                    let rawTarget = min(remaining / baselineRate, 359_999.0)

                    if let cur = smoothedETASeconds {
                        let diff = rawTarget - cur
                        let relDiff = abs(diff) / max(cur, 1.0)
                        let etaAlpha: Double
                        if rawTarget < 15.0 {
                            etaAlpha = 0.42
                        } else if isRegimeShifting {
                            etaAlpha = 0.34
                        } else if relDiff < 0.06 {
                            etaAlpha = 0.05
                        } else if diff > 0 {
                            // Évite de faire grimper le temps restant brutalement sur un micro-ralentissement Wi-Fi
                            etaAlpha = (volatilityScore > 0.25) ? 0.08 : 0.14
                        } else {
                            etaAlpha = 0.18
                        }
                        smoothedETASeconds = max(0.0, cur + etaAlpha * diff)
                    } else {
                        smoothedETASeconds = rawTarget
                    }

                    if let smoothSec = smoothedETASeconds {
                        updateDisplayedETA(smoothSec: smoothSec, now: now, isRegimeShifting: isRegimeShifting)
                    }
                }
            }
        }

        return (displayedRate, displayedETASeconds)
    }

    private mutating func updateDisplayedETA(smoothSec: Double, now: CFAbsoluteTime, isRegimeShifting: Bool) {
        let step: Int
        if smoothSec >= 3600 {
            step = 300
        } else if smoothSec >= 900 {
            step = 60
        } else if smoothSec >= 180 {
            step = 30
        } else if smoothSec >= 60 {
            step = 10
        } else if smoothSec >= 20 {
            step = 5
        } else {
            step = 1
        }

        let candidate = max(0, Int((smoothSec / Double(step)).rounded()) * step)
        guard let prev = displayedETASeconds else {
            displayedETASeconds = candidate
            lastETAStep = step
            lastETADisplayUpdate = now
            return
        }

        let minCadence: CFAbsoluteTime = (smoothSec >= 60) ? 1.5 : 0.85
        guard isRegimeShifting || step == 1 || (now - lastETADisplayUpdate) >= minCadence else {
            return
        }

        if step != lastETAStep {
            displayedETASeconds = candidate
            lastETAStep = step
            lastETADisplayUpdate = now
            return
        }

        if step == 1 {
            // Compte à rebours fluide sous les 20s sans rebond de +1..2s
            if isRegimeShifting || candidate < prev || (smoothSec - Double(prev)) >= 2.5 {
                displayedETASeconds = candidate
                lastETADisplayUpdate = now
            }
            return
        }

        // Hystérésis 68 % sur le palier courant pour empêcher tout va-et-vient autour de la frontière
        if abs(smoothSec - Double(prev)) >= Double(step) * 0.68 {
            if !isRegimeShifting && candidate > prev && (smoothSec - Double(prev)) < Double(step) * 0.90 {
                return
            }
            displayedETASeconds = candidate
            lastETADisplayUpdate = now
        }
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
