import AppIntents
import Foundation

/// Erreurs localisées retournées dans l'app Raccourcis d'iOS.
enum OUTShortcutError: Error, CustomLocalizedStringResourceConvertible {
    case missingServer
    case invalidRemotePath
    case unreadableFile

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .missingServer:
            return "Aucun serveur FTP configuré. Indiquez une IP dans le raccourci ou enregistrez un serveur favori dans OUT."
        case .invalidRemotePath:
            return "Chemin distant FTP invalide."
        case .unreadableFile:
            return "Impossible de lire le fichier fourni au raccourci."
        }
    }
}

/// Entité sélectionnable dans Raccourcis pour choisir un serveur FTP favori enregistré dans OUT.
struct FTPServerShortcutEntity: AppEntity, Hashable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Serveur FTP"
    static var defaultQuery = FTPServerShortcutQuery()

    let id: String
    let title: String
    let subtitle: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(subtitle)")
    }
}

/// Requête d'entités lisant les serveurs favoris sauvegardés dans OUT.
struct FTPServerShortcutQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [FTPServerShortcutEntity] {
        let wanted = Set(identifiers)
        return FTPProfileStore.loadSavedProfiles()
            .filter { wanted.contains($0.id.uuidString) }
            .map(Self.makeEntity)
    }

    func suggestedEntities() async throws -> [FTPServerShortcutEntity] {
        FTPProfileStore.loadSavedProfiles().map(Self.makeEntity)
    }

    private static func makeEntity(_ profile: FTPServerProfile) -> FTPServerShortcutEntity {
        FTPServerShortcutEntity(
            id: profile.id.uuidString,
            title: profile.displayTitle,
            subtitle: profile.subtitle
        )
    }
}

private enum OUTShortcutHelper {
    static func resolveServerProfile(
        server: FTPServerShortcutEntity?,
        host: String?,
        port: Int?,
        username: String?,
        password: String?
    ) throws -> FTPServerProfile {
        guard let profile = FTPProfileStore.resolveProfile(
            savedProfileID: server?.id,
            host: host,
            port: port,
            username: username,
            password: password
        ) else {
            throw OUTShortcutError.missingServer
        }
        return profile
    }

    static func materializeTempFile(from file: IntentFile) throws -> (url: URL, filename: String) {
        let clean = LocalFilesService.sanitizeFilename(file.filename)
        let effectiveName = clean.isEmpty ? "fichier_raccourci.bin" : clean
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("out_sc_\(UUID().uuidString)_\(effectiveName)")

        if let sourceURL = file.fileURL {
            let accessed = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if accessed { sourceURL.stopAccessingSecurityScopedResource() }
            }
            if (try? FileManager.default.copyItem(at: sourceURL, to: tempURL)) != nil {
                return (tempURL, effectiveName)
            }
        }

        let rawData = file.data
        do {
            try rawData.write(to: tempURL, options: .atomic)
            return (tempURL, effectiveName)
        } catch {
            throw OUTShortcutError.unreadableFile
        }
    }

    static func documentsDirectory() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        return docs
    }
}

/// Action Raccourcis : envoyer n'importe quel fichier vers un serveur FTP OUT.
struct UploadFileToFTPIntent: AppIntent {
    static var title: LocalizedStringResource = "Envoyer un fichier sur FTP"
    static var description = IntentDescription("Envoie un fichier vers un dossier FTP via le serveur sélectionné ou le dernier utilisé dans OUT.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Fichier")
    var file: IntentFile

    @Parameter(title: "Dossier distant", default: "/")
    var remoteDirectory: String

    @Parameter(title: "Serveur favori")
    var server: FTPServerShortcutEntity?

    @Parameter(title: "IP / Hôte (optionnel)")
    var host: String?

    @Parameter(title: "Port (optionnel)")
    var port: Int?

    @Parameter(title: "Identifiant (optionnel)")
    var username: String?

    @Parameter(title: "Mot de passe (optionnel)")
    var password: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let profile = try OUTShortcutHelper.resolveServerProfile(
            server: server,
            host: host,
            port: port,
            username: username,
            password: password
        )
        let local = try OUTShortcutHelper.materializeTempFile(from: file)
        defer { try? FileManager.default.removeItem(at: local.url) }

        let targetDir = FTPListingParser.normalizePath(remoteDirectory.isEmpty ? "/" : remoteDirectory)
        let remoteDest = FTPListingParser.joinPath(targetDir, local.filename)
        let size = (try? local.url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)

        let client = FTPClient { _, _ in }
        _ = try await client.connect(profile: profile)
        do {
            try await client.uploadFile(
                localURL: local.url,
                remotePath: remoteDest,
                totalBytes: size,
                cancellationToken: FTPTransferCancellationToken(),
                onProgress: { _, _ in }
            )
            await client.disconnect()
        } catch {
            await client.disconnect()
            throw error
        }

        return .result(
            value: remoteDest,
            dialog: "Envoyé « \(local.filename) » vers \(profile.host):\(profile.port)\(targetDir)"
        )
    }
}

/// Action Raccourcis : récupérer un fichier depuis un serveur FTP.
struct DownloadFileFromFTPIntent: AppIntent {
    static var title: LocalizedStringResource = "Télécharger depuis FTP"
    static var description = IntentDescription("Récupère un fichier distant depuis FTP et le retourne au raccourci (et optionnellement dans Fichiers OUT).")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Chemin distant")
    var remotePath: String

    @Parameter(title: "Enregistrer dans Coffre OUT", default: true)
    var saveToVault: Bool

    @Parameter(title: "Serveur favori")
    var server: FTPServerShortcutEntity?

    @Parameter(title: "IP / Hôte (optionnel)")
    var host: String?

    @Parameter(title: "Port (optionnel)")
    var port: Int?

    @Parameter(title: "Identifiant (optionnel)")
    var username: String?

    @Parameter(title: "Mot de passe (optionnel)")
    var password: String?

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog {
        let normalized = FTPListingParser.normalizePath(remotePath)
        guard normalized != "/" else {
            throw OUTShortcutError.invalidRemotePath
        }
        let rawName = (normalized as NSString).lastPathComponent
        let safeName = LocalFilesService.sanitizeFilename(rawName)
        let filename = safeName.isEmpty ? "fichier_ftp" : safeName

        let profile = try OUTShortcutHelper.resolveServerProfile(
            server: server,
            host: host,
            port: port,
            username: username,
            password: password
        )

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("out_sc_dl_\(UUID().uuidString)_\(filename)")

        let client = FTPClient { _, _ in }
        _ = try await client.connect(profile: profile)
        do {
            try await client.downloadFile(
                remotePath: normalized,
                expectedSize: nil,
                destinationTempURL: tempURL,
                cancellationToken: FTPTransferCancellationToken(),
                onProgress: { _, _ in }
            )
            await client.disconnect()
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            await client.disconnect()
            throw error
        }

        let finalURL: URL
        if saveToVault {
            let vaultRoot = OUTShortcutHelper.documentsDirectory()
            let dest = LocalFilesService.uniqueDestinationURL(in: vaultRoot, filename: filename)
            try FileManager.default.moveItem(at: tempURL, to: dest)
            finalURL = dest
        } else {
            finalURL = tempURL
        }

        let resultFile = IntentFile(fileURL: finalURL, filename: finalURL.lastPathComponent)
        return .result(
            value: resultFile,
            dialog: "Récupéré « \(finalURL.lastPathComponent) » depuis \(profile.host):\(profile.port)"
        )
    }
}

/// Action Raccourcis : lister les fichiers et dossiers d'un chemin FTP.
struct ListFTPDirectoryIntent: AppIntent {
    static var title: LocalizedStringResource = "Lister un dossier FTP"
    static var description = IntentDescription("Retourne la liste des chemins distants d'un dossier FTP.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Dossier distant", default: "/")
    var remotePath: String

    @Parameter(title: "Inclure les dossiers", default: true)
    var includeDirectories: Bool

    @Parameter(title: "Serveur favori")
    var server: FTPServerShortcutEntity?

    @Parameter(title: "IP / Hôte (optionnel)")
    var host: String?

    @Parameter(title: "Port (optionnel)")
    var port: Int?

    @Parameter(title: "Identifiant (optionnel)")
    var username: String?

    @Parameter(title: "Mot de passe (optionnel)")
    var password: String?

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> & ProvidesDialog {
        let profile = try OUTShortcutHelper.resolveServerProfile(
            server: server,
            host: host,
            port: port,
            username: username,
            password: password
        )
        let target = FTPListingParser.normalizePath(remotePath.isEmpty ? "/" : remotePath)

        let client = FTPClient { _, _ in }
        _ = try await client.connect(profile: profile)
        let listing: (resolvedPath: String, items: [FTPItem])
        do {
            listing = try await client.listDirectory(path: target)
            await client.disconnect()
        } catch {
            await client.disconnect()
            throw error
        }

        let filtered = listing.items
            .filter { includeDirectories || !$0.isDirectory }
            .map(\.fullPath)

        return .result(
            value: filtered,
            dialog: "\(filtered.count) élément(s) dans \(listing.resolvedPath)"
        )
    }
}

/// Action Raccourcis : supprimer un fichier ou dossier sur le serveur FTP.
struct DeleteRemoteFTPItemIntent: AppIntent {
    static var title: LocalizedStringResource = "Supprimer un élément FTP"
    static var description = IntentDescription("Supprime un fichier distant (ou récursivement un dossier) sur le serveur FTP.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Chemin distant")
    var remotePath: String

    @Parameter(title: "C'est un dossier", default: false)
    var isDirectory: Bool

    @Parameter(title: "Serveur favori")
    var server: FTPServerShortcutEntity?

    @Parameter(title: "IP / Hôte (optionnel)")
    var host: String?

    @Parameter(title: "Port (optionnel)")
    var port: Int?

    @Parameter(title: "Identifiant (optionnel)")
    var username: String?

    @Parameter(title: "Mot de passe (optionnel)")
    var password: String?

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let normalized = FTPListingParser.normalizePath(remotePath)
        guard normalized != "/" else {
            throw OUTShortcutError.invalidRemotePath
        }
        let profile = try OUTShortcutHelper.resolveServerProfile(
            server: server,
            host: host,
            port: port,
            username: username,
            password: password
        )

        let name = (normalized as NSString).lastPathComponent
        let item = FTPItem(
            name: name,
            fullPath: normalized,
            isDirectory: isDirectory,
            size: nil,
            modifiedDate: nil,
            permissions: nil
        )

        let client = FTPClient { _, _ in }
        _ = try await client.connect(profile: profile)
        do {
            try await client.deleteItem(item)
            await client.disconnect()
        } catch {
            await client.disconnect()
            throw error
        }

        return .result(
            value: true,
            dialog: "Supprimé « \(normalized) » sur \(profile.host):\(profile.port)"
        )
    }
}

/// Action Raccourcis : tester si une adresse IP et un port TCP répondent sur le réseau.
struct TestTCPPortIntent: AppIntent {
    static var title: LocalizedStringResource = "Tester un serveur IP & Port"
    static var description = IntentDescription("Vérifie si un port TCP répond et retourne vrai ou faux pour vos conditions Raccourcis.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Serveur favori")
    var server: FTPServerShortcutEntity?

    @Parameter(title: "IP / Hôte (optionnel)")
    var host: String?

    @Parameter(title: "Port (optionnel)")
    var port: Int?

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let profile = try OUTShortcutHelper.resolveServerProfile(
            server: server,
            host: host,
            port: port,
            username: nil,
            password: nil
        )
        let status = await NetworkDiagnostics.testTCPPort(host: profile.host, port: profile.port, timeout: 4.5)
        switch status {
        case .reachable(let ms):
            return .result(
                value: true,
                dialog: "\(profile.host):\(profile.port) accessible (\(ms) ms)"
            )
        case .unreachable(let reason):
            return .result(
                value: false,
                dialog: IntentDialog("\(reason)")
            )
        }
    }
}

/// Action Raccourcis : enregistrer un fichier directement dans le Coffre local OUT (Documents).
struct SaveToOUTVaultIntent: AppIntent {
    static var title: LocalizedStringResource = "Enregistrer dans Coffre OUT"
    static var description = IntentDescription("Copie un fichier dans le dossier local OUT visible dans l'app Fichiers.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Fichier")
    var file: IntentFile

    @Parameter(title: "Sous-dossier (optionnel)")
    var subfolder: String?

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog {
        let local = try OUTShortcutHelper.materializeTempFile(from: file)
        var targetDir = OUTShortcutHelper.documentsDirectory()
        if let cleanSub = subfolder?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanSub.isEmpty {
            for comp in cleanSub.split(separator: "/") {
                let sanitized = LocalFilesService.sanitizeFilename(String(comp))
                if !sanitized.isEmpty {
                    targetDir = targetDir.appendingPathComponent(sanitized, isDirectory: true)
                }
            }
            try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        }

        let dest = LocalFilesService.uniqueDestinationURL(in: targetDir, filename: local.filename)
        try FileManager.default.moveItem(at: local.url, to: dest)
        let saved = IntentFile(fileURL: dest, filename: dest.lastPathComponent)
        return .result(
            value: saved,
            dialog: "Enregistré dans OUT : « \(dest.lastPathComponent) »"
        )
    }
}

/// Déclare les raccourcis prédéfinis d'OUT dans l'app Raccourcis iOS.
struct OUTAppShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: UploadFileToFTPIntent(),
            phrases: ["Envoyer un fichier sur FTP avec \(.applicationName)"]
        )
        AppShortcut(
            intent: DownloadFileFromFTPIntent(),
            phrases: ["Télécharger depuis FTP avec \(.applicationName)"]
        )
        AppShortcut(
            intent: ListFTPDirectoryIntent(),
            phrases: ["Lister un dossier FTP avec \(.applicationName)"]
        )
        AppShortcut(
            intent: TestTCPPortIntent(),
            phrases: ["Tester un serveur avec \(.applicationName)"]
        )
        AppShortcut(
            intent: SaveToOUTVaultIntent(),
            phrases: ["Enregistrer dans \(.applicationName)"]
        )
    }
}
