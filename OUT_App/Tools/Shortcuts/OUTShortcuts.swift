import Foundation
import AppIntents
import UniformTypeIdentifiers

// MARK: - Erreurs localisées pour Raccourcis iPhone

enum OUTShortcutError: Error, CustomLocalizedStringResourceConvertible {
    case missingServerHost
    case missingInput
    case missingRemotePath
    case unreadableFile
    case vaultFileNotFound
    case noRemoteFoldersFound
    case urlDownloadFailed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .missingServerHost:
            return "Aucun serveur FTP configuré. Choisis un favori enregistré dans OUT ou renseigne le champ Hôte."
        case .missingInput:
            return "Aucune entrée fournie. Choisis Fichiers, passe Source sur « Variable / Texte / Action », « Contenu d'une URL », « Coffre OUT » ou « Dernier fichier téléchargé »."
        case .missingRemotePath:
            return "Le chemin du fichier ou dossier distant est requis."
        case .unreadableFile:
            return "Impossible de lire le fichier ou texte fourni."
        case .vaultFileNotFound:
            return "Ce fichier est introuvable dans le Coffre local OUT."
        case .noRemoteFoldersFound:
            return "Aucun dossier trouvé à cet emplacement sur le serveur FTP."
        case .urlDownloadFailed(let detail):
            return "Téléchargement depuis l'URL impossible : \(detail)"
        }
    }
}

// MARK: - Entité Serveur FTP favori

struct FTPServerShortcutEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Serveur FTP"
    static var defaultQuery = FTPServerShortcutQuery()

    let id: String
    let label: String
    let detail: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(label)",
            subtitle: "\(detail)"
        )
    }

    init(profile: FTPServerProfile) {
        self.id = profile.id.uuidString
        self.label = profile.displayTitle
        self.detail = "\(profile.host):\(profile.port) • \(profile.username)"
    }
}

struct FTPServerShortcutQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [FTPServerShortcutEntity] {
        let profiles = FTPProfileStore.loadSavedProfiles()
        return profiles
            .filter { identifiers.contains($0.id.uuidString) }
            .map { FTPServerShortcutEntity(profile: $0) }
    }

    func entities(matching string: String) async throws -> [FTPServerShortcutEntity] {
        let needle = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let profiles = FTPProfileStore.loadSavedProfiles()
        guard !needle.isEmpty else {
            return profiles.map { FTPServerShortcutEntity(profile: $0) }
        }
        return profiles
            .filter {
                $0.displayTitle.localizedCaseInsensitiveContains(needle)
                    || $0.host.localizedCaseInsensitiveContains(needle)
                    || $0.username.localizedCaseInsensitiveContains(needle)
            }
            .map { FTPServerShortcutEntity(profile: $0) }
    }

    func suggestedEntities() async throws -> [FTPServerShortcutEntity] {
        var combined = FTPProfileStore.loadSavedProfiles()
        if let last = FTPProfileStore.loadLastUsedProfile(),
           !combined.contains(where: { $0.id == last.id }) {
            combined.insert(last, at: 0)
        }
        return combined.map { FTPServerShortcutEntity(profile: $0) }
    }
}

// MARK: - Entité Fichier du Coffre OUT

struct OUTVaultFileEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Fichier du Coffre OUT"
    static var defaultQuery = OUTVaultFileQuery()

    let id: String
    let filename: String
    let subtitleText: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(filename)",
            subtitle: "\(subtitleText)"
        )
    }

    init(record: OUTVaultFileRecord) {
        self.id = record.relativePath
        self.filename = record.filename
        self.subtitleText = "\(OUTFormatters.formatSize(record.size)) • \(record.relativeDisplayFolder)"
    }
}

struct OUTVaultFileQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [OUTVaultFileEntity] {
        let wanted = Set(identifiers)
        let records = OUTLocalFileStore.listFiles()
        return records
            .filter { wanted.contains($0.relativePath) }
            .map { OUTVaultFileEntity(record: $0) }
    }

    func entities(matching string: String) async throws -> [OUTVaultFileEntity] {
        let needle = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let records = OUTLocalFileStore.listFiles()
        guard !needle.isEmpty else {
            return Array(records.prefix(50)).map { OUTVaultFileEntity(record: $0) }
        }
        return Array(
            records
                .filter {
                    $0.filename.localizedCaseInsensitiveContains(needle)
                        || $0.relativePath.localizedCaseInsensitiveContains(needle)
                }
                .prefix(50)
        ).map { OUTVaultFileEntity(record: $0) }
    }

    func suggestedEntities() async throws -> [OUTVaultFileEntity] {
        Array(OUTLocalFileStore.listFiles().prefix(50)).map { OUTVaultFileEntity(record: $0) }
    }
}

// MARK: - Liste dynamique des dossiers FTP (serveur live + historique OUT)

struct FTPRemoteDirectoryOptionsProvider: DynamicOptionsProvider {
    func results() async throws -> [String] {
        var collected = FTPFolderHistoryStore.loadFolders()
        guard let profile = FTPProfileStore.loadLastUsedProfile() ?? FTPProfileStore.loadSavedProfiles().first else {
            return collected
        }

        // Pré-vérification rapide (< 1,5 s) pour ne pas bloquer Raccourcis hors Wi-Fi / serveur éteint
        let probe = await NetworkDiagnostics.testTCPPort(host: profile.host, port: profile.port, timeout: 1.5)
        guard case .reachable = probe else {
            return collected
        }

        if let liveFolders = try? await OUTShortcutHelper.discoverRemoteFolders(
            profile: profile,
            baseDirectory: "/",
            includeSubfolders: true,
            maxSubfolderScans: 6
        ) {
            FTPFolderHistoryStore.recordFolder("/", subdirectories: liveFolders)
            for path in liveFolders where !collected.contains(path) {
                collected.append(path)
            }
        }
        return collected
    }

    func defaultResult() async -> String? {
        "/"
    }
}

// MARK: - Modes de sélection d'entrée

enum OUTUploadInputSource: String, AppEnum {
    case auto
    case actionOrVariable
    case directURL
    case latestDownloaded
    case latestVaultFile
    case vaultFile

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Source"

    static var caseDisplayRepresentations: [OUTUploadInputSource: DisplayRepresentation] = [
        .auto: DisplayRepresentation(
            title: "Fichiers / auto",
            subtitle: "Choisir dans Fichiers ou recevoir l'action précédente automatiquement"
        ),
        .actionOrVariable: DisplayRepresentation(
            title: "Variable / Texte / Action",
            subtitle: "Touchez pour brancher le résultat d'une action, une URL ou du texte"
        ),
        .directURL: DisplayRepresentation(
            title: "Contenu d'une URL",
            subtitle: "Télécharge un lien HTTP/HTTPS puis l'envoie en FTP"
        ),
        .latestDownloaded: DisplayRepresentation(
            title: "Dernier fichier téléchargé",
            subtitle: "Envoie directement le dernier téléchargement enregistré dans OUT"
        ),
        .latestVaultFile: DisplayRepresentation(
            title: "Dernier fichier du Coffre OUT",
            subtitle: "Envoie le fichier le plus récent dans Coffre local"
        ),
        .vaultFile: DisplayRepresentation(
            title: "Choisir dans le Coffre OUT",
            subtitle: "Sélectionne un fichier déjà présent dans OUT"
        )
    ]
}

enum OUTVaultFetchSource: String, AppEnum {
    case latestDownloaded
    case latestVaultFile
    case chosenFile

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Source dans OUT"

    static var caseDisplayRepresentations: [OUTVaultFetchSource: DisplayRepresentation] = [
        .latestDownloaded: DisplayRepresentation(
            title: "Dernier fichier téléchargé",
            subtitle: "Dernier fichier récupéré via FTP ou URL dans OUT"
        ),
        .latestVaultFile: DisplayRepresentation(
            title: "Dernier fichier ajouté dans OUT",
            subtitle: "Fichier le plus récent présent dans Coffre local"
        ),
        .chosenFile: DisplayRepresentation(
            title: "Fichier précis du Coffre OUT",
            subtitle: "Choisir un fichier dans la liste OUT"
        )
    ]
}

// MARK: - Helpers partagés

private enum OUTShortcutHelper {
    struct ResolvedUploadFile {
        let localURL: URL
        let remoteFilename: String
        let shouldCleanup: Bool
    }

    static func resolveServerProfile(
        server: FTPServerShortcutEntity?,
        host: String?,
        port: Int?,
        username: String?,
        password: String?
    ) throws -> FTPServerProfile {
        guard let resolved = FTPProfileStore.resolveProfile(
            savedProfileID: server?.id,
            host: host,
            port: port,
            username: username,
            password: password
        ) else {
            throw OUTShortcutError.missingServerHost
        }
        return resolved
    }

    static func resolveDestinationDirectory(primary: String, customOverride: String?) -> String {
        let overrideTrimmed = customOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let chosen = overrideTrimmed.isEmpty ? primary : overrideTrimmed
        return FTPListingParser.normalizePath(chosen.isEmpty ? "/" : chosen)
    }

    static func discoverRemoteFolders(
        profile: FTPServerProfile,
        baseDirectory: String,
        includeSubfolders: Bool,
        maxSubfolderScans: Int
    ) async throws -> [String] {
        let rootPath = FTPListingParser.normalizePath(baseDirectory.isEmpty ? "/" : baseDirectory)
        let client = FTPClient { _, _ in }
        _ = try await client.connect(profile: profile)

        var discovered: [String] = [rootPath]
        do {
            let rootListing = try await client.listDirectory(path: rootPath)
            let directDirs = rootListing.items.filter(\.isDirectory)
            for dir in directDirs {
                let norm = FTPListingParser.normalizePath(dir.fullPath)
                if !discovered.contains(norm) {
                    discovered.append(norm)
                }
            }

            if includeSubfolders {
                for dir in directDirs.prefix(maxSubfolderScans) {
                    if let sub = try? await client.listDirectory(path: dir.fullPath) {
                        for child in sub.items where child.isDirectory {
                            let childPath = FTPListingParser.normalizePath(child.fullPath)
                            if !discovered.contains(childPath) {
                                discovered.append(childPath)
                            }
                        }
                    }
                }
            }
            await client.disconnect()
        } catch {
            await client.disconnect()
            throw error
        }

        return discovered
    }

    static func sanitizeUploadFilename(_ preferred: String?, fallback: String) -> String {
        let trimmed = preferred?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let raw = trimmed.isEmpty ? fallback : trimmed
        let clean = LocalFilesService.sanitizeFilename(raw)
        return clean.isEmpty ? "fichier_out.bin" : clean
    }

    static func materializeTempFile(from intentFile: IntentFile, customFilename: String?) throws -> ResolvedUploadFile {
        let fallbackName = intentFile.filename.isEmpty ? "fichier_raccourci.bin" : intentFile.filename
        let targetName = sanitizeUploadFilename(customFilename, fallback: fallbackName)
        let tempDir = FileManager.default.temporaryDirectory
        let tempURL = tempDir.appendingPathComponent("out-sc-\(UUID().uuidString)-\(targetName)")

        if let existingURL = intentFile.fileURL {
            let accessed = existingURL.startAccessingSecurityScopedResource()
            defer {
                if accessed { existingURL.stopAccessingSecurityScopedResource() }
            }
            if FileManager.default.fileExists(atPath: existingURL.path) {
                try FileManager.default.copyItem(at: existingURL, to: tempURL)
                return ResolvedUploadFile(localURL: tempURL, remoteFilename: targetName, shouldCleanup: true)
            }
        }

        let rawData = intentFile.data
        guard !rawData.isEmpty || !intentFile.filename.isEmpty else {
            throw OUTShortcutError.unreadableFile
        }
        try rawData.write(to: tempURL, options: .atomic)
        return ResolvedUploadFile(localURL: tempURL, remoteFilename: targetName, shouldCleanup: true)
    }

    static func materializeFromURL(_ url: URL, customFilename: String?) async throws -> ResolvedUploadFile {
        let tempDir = FileManager.default.temporaryDirectory

        if url.isFileURL {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw OUTShortcutError.unreadableFile
            }
            let targetName = sanitizeUploadFilename(customFilename, fallback: url.lastPathComponent)
            let tempURL = tempDir.appendingPathComponent("out-url-\(UUID().uuidString)-\(targetName)")
            try FileManager.default.copyItem(at: url, to: tempURL)
            return ResolvedUploadFile(localURL: tempURL, remoteFilename: targetName, shouldCleanup: true)
        }

        let downloadedURL: URL
        let response: URLResponse
        do {
            (downloadedURL, response) = try await URLSession.shared.download(from: url)
        } catch {
            throw OUTShortcutError.urlDownloadFailed(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: downloadedURL)
            throw OUTShortcutError.urlDownloadFailed("HTTP \(http.statusCode)")
        }

        let suggested = response.suggestedFilename
        let urlName = url.lastPathComponent.isEmpty || url.lastPathComponent == "/" ? "contenu_url.bin" : url.lastPathComponent
        let defaultName = (suggested?.isEmpty == false && suggested != "Unknown") ? suggested! : urlName
        let targetName = sanitizeUploadFilename(customFilename, fallback: defaultName)
        let tempURL = tempDir.appendingPathComponent("out-http-\(UUID().uuidString)-\(targetName)")

        do {
            try FileManager.default.moveItem(at: downloadedURL, to: tempURL)
        } catch {
            try? FileManager.default.removeItem(at: downloadedURL)
            throw OUTShortcutError.urlDownloadFailed(error.localizedDescription)
        }
        return ResolvedUploadFile(localURL: tempURL, remoteFilename: targetName, shouldCleanup: true)
    }

    static func materializeFromActionText(_ raw: String, customFilename: String?) async throws -> ResolvedUploadFile {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw OUTShortcutError.missingInput
        }

        // Si le texte / résultat précédent est une URL web ou locale, récupère son contenu directement
        if (trimmed.lowercased().hasPrefix("https://")
            || trimmed.lowercased().hasPrefix("http://")
            || trimmed.lowercased().hasPrefix("file://")),
           let parsedURL = URL(string: trimmed) {
            return try await materializeFromURL(parsedURL, customFilename: customFilename)
        }

        // Sinon, si c'est un chemin local valide du Coffre OUT
        if let vaultURL = OUTLocalFileStore.resolveFileURL(identifier: trimmed) {
            let name = sanitizeUploadFilename(customFilename, fallback: vaultURL.lastPathComponent)
            return ResolvedUploadFile(localURL: vaultURL, remoteFilename: name, shouldCleanup: false)
        }

        // Sinon, écrit le contenu texte/JSON/HTML dans un fichier prêt à l'envoi
        let lower = trimmed.lowercased()
        let defaultExt: String
        if (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")),
           let jsonData = trimmed.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: jsonData)) != nil {
            defaultExt = "json"
        } else if lower.hasPrefix("<!doctype html") || lower.hasPrefix("<html") {
            defaultExt = "html"
        } else {
            defaultExt = "txt"
        }

        let targetName = sanitizeUploadFilename(customFilename, fallback: "raccourci.\(defaultExt)")
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("out-txt-\(UUID().uuidString)-\(targetName)")
        guard let data = raw.data(using: .utf8) else {
            throw OUTShortcutError.unreadableFile
        }
        try data.write(to: tempURL, options: .atomic)
        return ResolvedUploadFile(localURL: tempURL, remoteFilename: targetName, shouldCleanup: true)
    }

    static func resolveUploadInput(
        mode: OUTUploadInputSource,
        file: IntentFile?,
        directInputText: String?,
        vaultFile: OUTVaultFileEntity?,
        sourceURL: URL?,
        customFilename: String?
    ) async throws -> ResolvedUploadFile {
        func resolveVault(_ entity: OUTVaultFileEntity?) throws -> ResolvedUploadFile? {
            guard let entity else { return nil }
            guard let localURL = OUTLocalFileStore.resolveFileURL(identifier: entity.id) else {
                throw OUTShortcutError.vaultFileNotFound
            }
            let targetName = sanitizeUploadFilename(customFilename, fallback: localURL.lastPathComponent)
            return ResolvedUploadFile(localURL: localURL, remoteFilename: targetName, shouldCleanup: false)
        }

        func resolveLatest(preferDownloaded: Bool) throws -> ResolvedUploadFile {
            guard let latestURL = OUTLocalFileStore.latestFileURL(preferDownloaded: preferDownloaded) else {
                throw OUTShortcutError.vaultFileNotFound
            }
            let targetName = sanitizeUploadFilename(customFilename, fallback: latestURL.lastPathComponent)
            return ResolvedUploadFile(localURL: latestURL, remoteFilename: targetName, shouldCleanup: false)
        }

        switch mode {
        case .actionOrVariable:
            if let directInputText, !directInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return try await materializeFromActionText(directInputText, customFilename: customFilename)
            }
            if let sourceURL {
                return try await materializeFromURL(sourceURL, customFilename: customFilename)
            }
            if let file {
                return try materializeTempFile(from: file, customFilename: customFilename)
            }
            throw OUTShortcutError.missingInput

        case .latestDownloaded:
            return try resolveLatest(preferDownloaded: true)

        case .latestVaultFile:
            return try resolveLatest(preferDownloaded: false)

        case .vaultFile:
            if let resolved = try resolveVault(vaultFile) {
                return resolved
            }
            if let file {
                return try materializeTempFile(from: file, customFilename: customFilename)
            }
            throw OUTShortcutError.missingInput

        case .directURL:
            if let sourceURL {
                return try await materializeFromURL(sourceURL, customFilename: customFilename)
            }
            if let directInputText, !directInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return try await materializeFromActionText(directInputText, customFilename: customFilename)
            }
            if let file {
                return try materializeTempFile(from: file, customFilename: customFilename)
            }
            throw OUTShortcutError.missingInput

        case .auto:
            if let file {
                return try materializeTempFile(from: file, customFilename: customFilename)
            }
            if let directInputText, !directInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return try await materializeFromActionText(directInputText, customFilename: customFilename)
            }
            if let resolved = try resolveVault(vaultFile) {
                return resolved
            }
            if let sourceURL {
                return try await materializeFromURL(sourceURL, customFilename: customFilename)
            }
            throw OUTShortcutError.missingInput
        }
    }

    static func documentsDirectory() -> URL {
        OUTLocalFileStore.rootDirectory()
    }
}

// MARK: - 1. Envoyer un fichier en FTP

struct UploadFileToFTPIntent: AppIntent {
    static var title: LocalizedStringResource = "Envoyer un fichier en FTP"
    static var description = IntentDescription(
        "Envoie vers un serveur FTP un fichier depuis Fichiers iPhone, une variable / action précédente (Contenu de l'URL, Texte, Photo), le Coffre OUT ou le dernier téléchargement.",
        categoryName: "FTP"
    )
    static var openAppWhenRun: Bool = false

    @Parameter(
        title: "Fichier (Fichiers / action auto)",
        description: "Sélectionner dans Fichiers iPhone, ou recevoir l'action précédente (ou bascule Source sur Variable / Texte / Action).",
        supportedTypeIdentifiers: ["public.item", "public.data", "public.content"],
        inputConnectionBehavior: .connectToPreviousIntentResult
    )
    var file: IntentFile?

    @Parameter(
        title: "Source",
        description: "Choisis entre Fichiers, Variable / Texte / Action, Contenu d'une URL, Coffre OUT ou Dernier fichier téléchargé.",
        default: .auto
    )
    var inputMode: OUTUploadInputSource

    @Parameter(
        title: "Variable / Texte / Lien d'action",
        description: "Touchez pour choisir directement une variable Raccourcis, du texte/JSON ou coller un lien HTTP/HTTPS."
    )
    var directInputText: String?

    @Parameter(
        title: "Fichier du Coffre OUT",
        description: "Choisir un fichier déjà stocké dans l'application OUT."
    )
    var vaultFile: OUTVaultFileEntity?

    @Parameter(
        title: "URL source",
        description: "Lien HTTP/HTTPS ou fichier local à télécharger puis envoyer sur le serveur FTP."
    )
    var sourceURL: URL?

    @Parameter(
        title: "Dossier FTP cible",
        description: "Liste les dossiers du serveur FTP et ceux visités dans OUT (ou relie l'action « Choisir un dossier FTP »).",
        inputOptions: String.IntentInputOptions(
            keyboardType: .asciiCapable,
            capitalizationType: .none,
            autocorrect: false,
            smartQuotes: false,
            smartDashes: false
        ),
        inputConnectionBehavior: .connectToPreviousIntentResult,
        optionsProvider: FTPRemoteDirectoryOptionsProvider()
    )
    var remoteDirectory: String

    @Parameter(
        title: "Chemin FTP personnalisé (optionnel)",
        description: "Si rempli, remplace « Dossier FTP cible » (ex. /nouveau_dossier/sous_dossier)."
    )
    var customRemoteDirectory: String?

    @Parameter(
        title: "Nom du fichier sur le serveur (optionnel)",
        description: "Permet de renommer le fichier envoyé (utile après Contenu de l'URL ou Texte)."
    )
    var customFilename: String?

    @Parameter(
        title: "Serveur FTP favori",
        description: "Serveur enregistré dans OUT (sinon le dernier serveur utilisé)."
    )
    var server: FTPServerShortcutEntity?

    @Parameter(title: "Hôte (optionnel)")
    var host: String?

    @Parameter(title: "Port (optionnel)")
    var port: Int?

    @Parameter(title: "Utilisateur (optionnel)")
    var username: String?

    @Parameter(title: "Mot de passe (optionnel)")
    var password: String?

    static var parameterSummary: some ParameterSummary {
        Switch(\.$inputMode) {
            Case(.actionOrVariable) {
                Summary("Envoyer \(\.$directInputText) via \(\.$inputMode) vers \(\.$remoteDirectory)") {
                    \.$customRemoteDirectory
                    \.$customFilename
                    \.$server
                    \.$host
                    \.$port
                    \.$username
                    \.$password
                }
            }
            Case(.directURL) {
                Summary("Envoyer \(\.$sourceURL) via \(\.$inputMode) vers \(\.$remoteDirectory)") {
                    \.$customRemoteDirectory
                    \.$customFilename
                    \.$server
                    \.$host
                    \.$port
                    \.$username
                    \.$password
                }
            }
            Case(.latestDownloaded) {
                Summary("Envoyer \(\.$inputMode) vers \(\.$remoteDirectory)") {
                    \.$customRemoteDirectory
                    \.$customFilename
                    \.$server
                    \.$host
                    \.$port
                    \.$username
                    \.$password
                }
            }
            Case(.latestVaultFile) {
                Summary("Envoyer \(\.$inputMode) vers \(\.$remoteDirectory)") {
                    \.$customRemoteDirectory
                    \.$customFilename
                    \.$server
                    \.$host
                    \.$port
                    \.$username
                    \.$password
                }
            }
            Case(.vaultFile) {
                Summary("Envoyer \(\.$vaultFile) via \(\.$inputMode) vers \(\.$remoteDirectory)") {
                    \.$customRemoteDirectory
                    \.$customFilename
                    \.$server
                    \.$host
                    \.$port
                    \.$username
                    \.$password
                }
            }
            DefaultCase {
                Summary("Envoyer \(\.$file) via \(\.$inputMode) vers \(\.$remoteDirectory)") {
                    \.$customRemoteDirectory
                    \.$directInputText
                    \.$vaultFile
                    \.$sourceURL
                    \.$customFilename
                    \.$server
                    \.$host
                    \.$port
                    \.$username
                    \.$password
                }
            }
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let profile = try OUTShortcutHelper.resolveServerProfile(
            server: server,
            host: host,
            port: port,
            username: username,
            password: password
        )

        let prepared = try await OUTShortcutHelper.resolveUploadInput(
            mode: inputMode,
            file: file,
            directInputText: directInputText,
            vaultFile: vaultFile,
            sourceURL: sourceURL,
            customFilename: customFilename
        )
        defer {
            if prepared.shouldCleanup {
                try? FileManager.default.removeItem(at: prepared.localURL)
            }
        }

        let targetDir = OUTShortcutHelper.resolveDestinationDirectory(
            primary: remoteDirectory,
            customOverride: customRemoteDirectory
        )
        FTPFolderHistoryStore.recordFolder(targetDir)

        let remoteDest = FTPListingParser.joinPath(targetDir, prepared.remoteFilename)
        let totalSize = (try? prepared.localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)

        let client = FTPClient { _, _ in }
        _ = try await client.connect(profile: profile)
        do {
            try await client.uploadFile(
                localURL: prepared.localURL,
                remotePath: remoteDest,
                totalBytes: totalSize,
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
            dialog: IntentDialog("\(prepared.remoteFilename) envoyé vers \(remoteDest) sur \(profile.host).")
        )
    }
}

// MARK: - 2. Choisir un dossier FTP (récupère le chemin exact du serveur)

struct PickFTPFolderIntent: AppIntent {
    static var title: LocalizedStringResource = "Choisir un dossier FTP"
    static var description = IntentDescription(
        "Parcourt les dossiers réels de votre serveur FTP et retourne le chemin exact du dossier choisi (ex. /jeux/3ds) pour le brancher dans « vers ».",
        categoryName: "FTP"
    )
    static var openAppWhenRun: Bool = false

    @Parameter(
        title: "Dossier de départ",
        description: "Racine ou dossier parent à explorer.",
        inputOptions: String.IntentInputOptions(
            keyboardType: .asciiCapable,
            capitalizationType: .none,
            autocorrect: false,
            smartQuotes: false,
            smartDashes: false
        ),
        optionsProvider: FTPRemoteDirectoryOptionsProvider()
    )
    var baseDirectory: String

    @Parameter(
        title: "Inclure les sous-dossiers",
        default: true
    )
    var includeSubfolders: Bool

    @Parameter(
        title: "Dossier choisi",
        description: "Laissez vide pour afficher le menu interactif des dossiers du serveur."
    )
    var selectedFolder: String?

    @Parameter(title: "Serveur favori")
    var server: FTPServerShortcutEntity?

    @Parameter(title: "Hôte (optionnel)")
    var host: String?

    @Parameter(title: "Port (optionnel)")
    var port: Int?

    @Parameter(title: "Utilisateur (optionnel)")
    var username: String?

    @Parameter(title: "Mot de passe (optionnel)")
    var password: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Choisir un dossier FTP dans \(\.$baseDirectory)") {
            \.$includeSubfolders
            \.$selectedFolder
            \.$server
            \.$host
            \.$port
            \.$username
            \.$password
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        if let manual = selectedFolder?.trimmingCharacters(in: .whitespacesAndNewlines), !manual.isEmpty {
            let norm = FTPListingParser.normalizePath(manual)
            FTPFolderHistoryStore.recordFolder(norm)
            return .result(value: norm, dialog: IntentDialog("Dossier sélectionné : \(norm)"))
        }

        let profile = try OUTShortcutHelper.resolveServerProfile(
            server: server,
            host: host,
            port: port,
            username: username,
            password: password
        )

        let discovered = try await OUTShortcutHelper.discoverRemoteFolders(
            profile: profile,
            baseDirectory: baseDirectory,
            includeSubfolders: includeSubfolders,
            maxSubfolderScans: 12
        )
        guard !discovered.isEmpty else {
            throw OUTShortcutError.noRemoteFoldersFound
        }

        FTPFolderHistoryStore.recordFolder(baseDirectory, subdirectories: discovered)

        let chosen: String
        if discovered.count == 1 {
            chosen = discovered[0]
        } else {
            chosen = try await $selectedFolder.requestDisambiguation(
                among: discovered,
                dialog: IntentDialog("Choisis le dossier FTP sur \(profile.host)")
            )
        }

        let finalPath = FTPListingParser.normalizePath(chosen)
        FTPFolderHistoryStore.recordFolder(finalPath)
        return .result(
            value: finalPath,
            dialog: IntentDialog("Dossier sélectionné : \(finalPath)")
        )
    }
}

// MARK: - 3. Télécharger depuis FTP

struct DownloadFileFromFTPIntent: AppIntent {
    static var title: LocalizedStringResource = "Télécharger depuis FTP"
    static var description = IntentDescription(
        "Télécharge un fichier distant depuis FTP, l'enregistre dans Coffre local OUT (dernier téléchargement) et le transmet à l'action Raccourcis suivante.",
        categoryName: "FTP"
    )
    static var openAppWhenRun: Bool = false

    @Parameter(
        title: "Chemin distant",
        description: "Exemple : /uploads/rapport.pdf"
    )
    var remotePath: String

    @Parameter(
        title: "Enregistrer dans Coffre OUT",
        default: true
    )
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

    static var parameterSummary: some ParameterSummary {
        Summary("Télécharger \(\.$remotePath) en FTP") {
            \.$saveToVault
            \.$server
            \.$host
            \.$port
            \.$username
            \.$password
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog {
        let normalized = FTPListingParser.normalizePath(remotePath)
        guard normalized != "/" else {
            throw OUTShortcutError.missingRemotePath
        }

        let rawName = (normalized as NSString).lastPathComponent
        let cleanName = LocalFilesService.sanitizeFilename(rawName)
        let filename = cleanName.isEmpty ? "fichier_ftp" : cleanName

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

        if saveToVault {
            let docs = OUTShortcutHelper.documentsDirectory()
            let dest = LocalFilesService.uniqueDestinationURL(in: docs, filename: filename)
            try FileManager.default.moveItem(at: tempURL, to: dest)
            OUTLocalFileStore.recordSavedFile(url: dest, isDownload: true, rootDir: docs)
            var outputFile = IntentFile(fileURL: dest, filename: dest.lastPathComponent)
            outputFile.removedOnCompletion = false
            return .result(
                value: outputFile,
                dialog: IntentDialog("\(dest.lastPathComponent) téléchargé dans Coffre local OUT.")
            )
        } else {
            var outputFile = IntentFile(fileURL: tempURL, filename: filename)
            outputFile.removedOnCompletion = true
            return .result(
                value: outputFile,
                dialog: IntentDialog("\(filename) téléchargé depuis \(profile.host).")
            )
        }
    }
}

// MARK: - 4. Obtenir un fichier du Coffre OUT (ou dernier téléchargement)

struct GetOUTVaultFileIntent: AppIntent {
    static var title: LocalizedStringResource = "Obtenir un fichier OUT"
    static var description = IntentDescription(
        "Récupère le dernier fichier téléchargé, le dernier fichier ajouté dans OUT ou un fichier choisi du Coffre local pour le transmettre au raccourci.",
        categoryName: "Coffre local"
    )
    static var openAppWhenRun: Bool = false

    @Parameter(
        title: "Fichier à récupérer",
        default: .latestDownloaded
    )
    var source: OUTVaultFetchSource

    @Parameter(
        title: "Fichier du Coffre OUT",
        description: "Utilisé lorsque la source est « Fichier précis du Coffre OUT »."
    )
    var vaultFile: OUTVaultFileEntity?

    static var parameterSummary: some ParameterSummary {
        Switch(\.$source) {
            Case(.chosenFile) {
                Summary("Obtenir \(\.$vaultFile) (\(\.$source))")
            }
            DefaultCase {
                Summary("Obtenir \(\.$source) dans OUT")
            }
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog {
        let targetURL: URL
        switch source {
        case .latestDownloaded:
            guard let url = OUTLocalFileStore.latestFileURL(preferDownloaded: true) else {
                throw OUTShortcutError.vaultFileNotFound
            }
            targetURL = url
        case .latestVaultFile:
            guard let url = OUTLocalFileStore.latestFileURL(preferDownloaded: false) else {
                throw OUTShortcutError.vaultFileNotFound
            }
            targetURL = url
        case .chosenFile:
            if let vaultFile,
               let url = OUTLocalFileStore.resolveFileURL(identifier: vaultFile.id) {
                targetURL = url
            } else if let url = OUTLocalFileStore.latestFileURL(preferDownloaded: false), vaultFile == nil {
                targetURL = url
            } else {
                throw OUTShortcutError.vaultFileNotFound
            }
        }

        var intentFile = IntentFile(fileURL: targetURL, filename: targetURL.lastPathComponent)
        intentFile.removedOnCompletion = false
        return .result(
            value: intentFile,
            dialog: IntentDialog("\(targetURL.lastPathComponent) prêt.")
        )
    }
}

// MARK: - 5. Lister un dossier FTP

struct ListFTPDirectoryIntent: AppIntent {
    static var title: LocalizedStringResource = "Lister un dossier FTP"
    static var description = IntentDescription(
        "Retourne les fichiers ou les chemins des sous-dossiers présents dans un répertoire FTP.",
        categoryName: "FTP"
    )
    static var openAppWhenRun: Bool = false

    @Parameter(
        title: "Dossier FTP",
        inputOptions: String.IntentInputOptions(
            keyboardType: .asciiCapable,
            capitalizationType: .none,
            autocorrect: false,
            smartQuotes: false,
            smartDashes: false
        ),
        optionsProvider: FTPRemoteDirectoryOptionsProvider()
    )
    var remoteDirectory: String

    @Parameter(
        title: "Fichiers uniquement",
        default: false
    )
    var filesOnly: Bool

    @Parameter(
        title: "Dossiers uniquement",
        default: false
    )
    var foldersOnly: Bool

    @Parameter(
        title: "Chemins complets (/...)",
        default: false
    )
    var fullPaths: Bool

    @Parameter(title: "Serveur favori")
    var server: FTPServerShortcutEntity?

    @Parameter(title: "Hôte (optionnel)")
    var host: String?

    @Parameter(title: "Port (optionnel)")
    var port: Int?

    @Parameter(title: "Utilisateur (optionnel)")
    var username: String?

    @Parameter(title: "Mot de passe (optionnel)")
    var password: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Lister \(\.$remoteDirectory) en FTP") {
            \.$foldersOnly
            \.$filesOnly
            \.$fullPaths
            \.$server
            \.$host
            \.$port
            \.$username
            \.$password
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> & ProvidesDialog {
        let profile = try OUTShortcutHelper.resolveServerProfile(
            server: server,
            host: host,
            port: port,
            username: username,
            password: password
        )

        let targetDir = FTPListingParser.normalizePath(remoteDirectory.isEmpty ? "/" : remoteDirectory)

        let client = FTPClient { _, _ in }
        _ = try await client.connect(profile: profile)

        let listing: (resolvedPath: String, items: [FTPItem])
        do {
            listing = try await client.listDirectory(path: targetDir)
            await client.disconnect()
        } catch {
            await client.disconnect()
            throw error
        }

        FTPFolderHistoryStore.recordFolder(
            listing.resolvedPath,
            subdirectories: listing.items.filter(\.isDirectory).map(\.fullPath)
        )

        let filtered = listing.items.filter { item in
            if foldersOnly { return item.isDirectory }
            if filesOnly { return !item.isDirectory }
            return true
        }
        let results = filtered.map { item in
            if fullPaths {
                return FTPListingParser.normalizePath(item.fullPath)
            }
            return item.isDirectory ? "\(item.name)/" : item.name
        }

        return .result(
            value: results,
            dialog: IntentDialog("\(results.count) élément(s) dans \(listing.resolvedPath).")
        )
    }
}

// MARK: - 6. Supprimer un élément FTP

struct DeleteRemoteFTPItemIntent: AppIntent {
    static var title: LocalizedStringResource = "Supprimer un élément FTP"
    static var description = IntentDescription(
        "Supprime un fichier ou un dossier vide sur un serveur FTP.",
        categoryName: "FTP"
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Chemin FTP à supprimer")
    var remotePath: String

    @Parameter(title: "Est un dossier", default: false)
    var isDirectory: Bool

    @Parameter(title: "Serveur favori")
    var server: FTPServerShortcutEntity?

    @Parameter(title: "Hôte (optionnel)")
    var host: String?

    @Parameter(title: "Port (optionnel)")
    var port: Int?

    @Parameter(title: "Utilisateur (optionnel)")
    var username: String?

    @Parameter(title: "Mot de passe (optionnel)")
    var password: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Supprimer \(\.$remotePath) en FTP") {
            \.$isDirectory
            \.$server
            \.$host
            \.$port
            \.$username
            \.$password
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let normalized = FTPListingParser.normalizePath(remotePath)
        guard normalized != "/" else {
            throw OUTShortcutError.missingRemotePath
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
            dialog: IntentDialog("\(normalized) supprimé sur \(profile.host).")
        )
    }
}

// MARK: - 7. Tester un serveur IP & Port

struct TestTCPPortIntent: AppIntent {
    static var title: LocalizedStringResource = "Tester un serveur IP & Port"
    static var description = IntentDescription(
        "Vérifie si une adresse IP et un port TCP répondent sur le réseau (utile avant un transfert FTP).",
        categoryName: "Réseau"
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Serveur favori")
    var server: FTPServerShortcutEntity?

    @Parameter(title: "IP / Hôte (optionnel)")
    var host: String?

    @Parameter(title: "Port (optionnel)")
    var port: Int?

    @Parameter(
        title: "Délai max (secondes)",
        default: 4.5
    )
    var timeoutSeconds: Double

    static var parameterSummary: some ParameterSummary {
        Summary("Tester \(\.$host) port \(\.$port)") {
            \.$server
            \.$timeoutSeconds
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let profile = try OUTShortcutHelper.resolveServerProfile(
            server: server,
            host: host,
            port: port,
            username: nil,
            password: nil
        )

        let clampedTimeout = min(max(timeoutSeconds, 0.5), 20.0)
        let status = await NetworkDiagnostics.testTCPPort(host: profile.host, port: profile.port, timeout: clampedTimeout)

        switch status {
        case .reachable(let ms):
            return .result(
                value: true,
                dialog: IntentDialog("\(profile.host):\(profile.port) accessible en \(ms) ms.")
            )
        case .unreachable(let reason):
            return .result(
                value: false,
                dialog: IntentDialog("\(reason)")
            )
        }
    }
}

// MARK: - 8. Enregistrer dans Coffre OUT

struct SaveToOUTVaultIntent: AppIntent {
    static var title: LocalizedStringResource = "Enregistrer dans Coffre OUT"
    static var description = IntentDescription(
        "Enregistre dans le Coffre local OUT un fichier issu de Fichiers iPhone, de l'action précédente (ex. Obtenir le contenu de l'URL) ou d'une URL directe.",
        categoryName: "Coffre local"
    )
    static var openAppWhenRun: Bool = false

    @Parameter(
        title: "Fichier (Fichiers / action précédente)",
        description: "Choisir dans Fichiers ou recevoir automatiquement Contenu de l'URL / variable.",
        supportedTypeIdentifiers: ["public.item", "public.data", "public.content"],
        inputConnectionBehavior: .connectToPreviousIntentResult
    )
    var file: IntentFile?

    @Parameter(
        title: "URL source (optionnel)",
        description: "Télécharge directement ce lien dans le Coffre local OUT."
    )
    var sourceURL: URL?

    @Parameter(title: "Nom du fichier (optionnel)")
    var customFilename: String?

    @Parameter(
        title: "Sous-dossier (optionnel)",
        default: ""
    )
    var subfolder: String

    static var parameterSummary: some ParameterSummary {
        Summary("Enregistrer \(\.$file) dans OUT") {
            \.$subfolder
            \.$sourceURL
            \.$customFilename
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let docs = OUTShortcutHelper.documentsDirectory()
        let cleanSub = subfolder
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "/")
            .map { LocalFilesService.sanitizeFilename(String($0)) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
            .joined(separator: "/")

        let targetDir = cleanSub.isEmpty ? docs : docs.appendingPathComponent(cleanSub, isDirectory: true)
        if !FileManager.default.fileExists(atPath: targetDir.path) {
            try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        }

        let dest: URL
        let fromURL: Bool

        if let sourceURL {
            let prepared = try await OUTShortcutHelper.materializeFromURL(sourceURL, customFilename: customFilename)
            defer { try? FileManager.default.removeItem(at: prepared.localURL) }
            dest = LocalFilesService.uniqueDestinationURL(in: targetDir, filename: prepared.remoteFilename)
            try FileManager.default.moveItem(at: prepared.localURL, to: dest)
            fromURL = true
        } else if let file {
            let prepared = try OUTShortcutHelper.materializeTempFile(from: file, customFilename: customFilename)
            defer { try? FileManager.default.removeItem(at: prepared.localURL) }
            dest = LocalFilesService.uniqueDestinationURL(in: targetDir, filename: prepared.remoteFilename)
            try FileManager.default.moveItem(at: prepared.localURL, to: dest)
            fromURL = false
        } else {
            throw OUTShortcutError.missingInput
        }

        OUTLocalFileStore.recordSavedFile(url: dest, isDownload: fromURL, rootDir: docs)

        return .result(
            value: dest.lastPathComponent,
            dialog: IntentDialog("\(dest.lastPathComponent) enregistré dans OUT.")
        )
    }
}

// MARK: - Actions Calendrier & Emploi du temps (Pronote, MBN, iPhone)

enum OUTCalendarCheckScope: String, AppEnum {
    case now
    case nextHour
    case today
    case tomorrow
    case customRange

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Période à vérifier"

    static var caseDisplayRepresentations: [OUTCalendarCheckScope: DisplayRepresentation] = [
        .now: DisplayRepresentation(
            title: "En ce moment",
            subtitle: "Vérifie si un cours ou événement est en cours maintenant"
        ),
        .nextHour: DisplayRepresentation(
            title: "Dans l'heure qui vient",
            subtitle: "Vérifie maintenant et les 60 prochaines minutes"
        ),
        .today: DisplayRepresentation(
            title: "Aujourd'hui",
            subtitle: "Vérifie toute la journée d'aujourd'hui"
        ),
        .tomorrow: DisplayRepresentation(
            title: "Demain",
            subtitle: "Vérifie toute la journée de demain"
        ),
        .customRange: DisplayRepresentation(
            title: "Plage horaire personnalisée (De... à...)",
            subtitle: "Utilise les champs Heure de début et Heure de fin"
        )
    ]
}

enum OUTCalendarAbsenceDayScope: String, AppEnum {
    case today
    case tomorrow
    case nextSevenDays

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Période d'absence"

    static var caseDisplayRepresentations: [OUTCalendarAbsenceDayScope: DisplayRepresentation] = [
        .today: DisplayRepresentation(title: "Aujourd'hui"),
        .tomorrow: DisplayRepresentation(title: "Demain"),
        .nextSevenDays: DisplayRepresentation(title: "Les 7 prochains jours")
    ]
}

struct OUTCalendarScheduleEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Analyse emploi du temps"
    static var defaultQuery = OUTCalendarScheduleQuery()

    let id: String

    @Property(title: "J'ai cours (Oui/Non)")
    var hasClass: Bool

    @Property(title: "Professeur absent détecté (Oui/Non)")
    var hasTeacherAbsence: Bool

    @Property(title: "Cours / événement principal")
    var mainTitle: String

    @Property(title: "Horaire")
    var timeRange: String

    @Property(title: "Salle / lieu")
    var location: String

    @Property(title: "Premier cours réel du jour")
    var firstClassSummary: String

    @Property(title: "Fin des cours")
    var lastClassSummary: String

    @Property(title: "Nombre de cours maintenus")
    var activeCount: Int

    @Property(title: "Absences détectées")
    var absenceDetails: String

    @Property(title: "Résumé complet")
    var fullSummary: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(mainTitle)",
            subtitle: "\(timeRange)"
        )
    }

    init(
        id: String,
        hasClass: Bool,
        hasTeacherAbsence: Bool,
        mainTitle: String,
        timeRange: String,
        location: String,
        firstClassSummary: String,
        lastClassSummary: String,
        activeCount: Int,
        absenceDetails: String,
        fullSummary: String
    ) {
        self.id = id
        self.hasClass = hasClass
        self.hasTeacherAbsence = hasTeacherAbsence
        self.mainTitle = mainTitle
        self.timeRange = timeRange
        self.location = location
        self.firstClassSummary = firstClassSummary
        self.lastClassSummary = lastClassSummary
        self.activeCount = activeCount
        self.absenceDetails = absenceDetails
        self.fullSummary = fullSummary
    }
}

struct OUTCalendarScheduleQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [OUTCalendarScheduleEntity] {
        let entity = await OUTCalendarIntentHelper.buildCurrentEntity()
        return [entity]
    }

    func suggestedEntities() async throws -> [OUTCalendarScheduleEntity] {
        let entity = await OUTCalendarIntentHelper.buildCurrentEntity()
        return [entity]
    }
}

private enum OUTCalendarIntentHelper {
    static func resolveWindow(
        scope: OUTCalendarCheckScope,
        startDate: Date?,
        endDate: Date?
    ) -> (start: Date, end: Date) {
        let now = Date()
        let cal = Calendar.current

        // Si l'utilisateur fournit explicitement Début et Fin dans Raccourcis, on privilégie sa plage
        if let startDate, let endDate {
            let safeEnd = endDate > startDate ? endDate : startDate.addingTimeInterval(3600)
            return (startDate, safeEnd)
        }

        switch scope {
        case .now:
            if let startDate {
                return (startDate, startDate.addingTimeInterval(3600))
            }
            return (now, now.addingTimeInterval(60))
        case .nextHour:
            let base = startDate ?? now
            return (base, base.addingTimeInterval(3600))
        case .today:
            let s = cal.startOfDay(for: startDate ?? now)
            let e = cal.date(byAdding: .day, value: 1, to: s) ?? s.addingTimeInterval(86400)
            return (s, e)
        case .tomorrow:
            let tomorrow = cal.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86400)
            let s = cal.startOfDay(for: startDate ?? tomorrow)
            let e = cal.date(byAdding: .day, value: 1, to: s) ?? s.addingTimeInterval(86400)
            return (s, e)
        case .customRange:
            let s = startDate ?? now
            let e = endDate.flatMap { $0 > s ? $0 : nil } ?? s.addingTimeInterval(3600)
            return (s, e)
        }
    }

    static func buildCurrentEntity() async -> OUTCalendarScheduleEntity {
        let events = await CalendarShortcutsDataStore.loadDeduplicatedEvents(refreshRemote: false)
        let now = Date()
        let analysis = CalendarScheduleAnalyzer.evaluateRange(
            start: now,
            end: now.addingTimeInterval(60),
            in: events
        )
        let insight = CalendarScheduleAnalyzer.evaluateDay(now, in: events, now: now)
        let nextOrCurrent = analysis.firstActiveEvent
            ?? events.first(where: { !$0.isCancelled && $0.endDate >= now })

        return makeEntity(
            analysis: analysis,
            dayInsight: insight,
            highlight: nextOrCurrent
        )
    }

    static func makeEntity(
        analysis: ScheduleRangeAnalysis,
        dayInsight: DayScheduleInsight,
        highlight: CalendarUnifiedEvent?
    ) -> OUTCalendarScheduleEntity {
        let absenceList = analysis.cancelledOrAbsentEvents
            .map { "\($0.title) (\($0.formattedTimeRange) • \($0.absenceReason ?? "Annulé"))" }
            .joined(separator: ", ")

        return OUTCalendarScheduleEntity(
            id: UUID().uuidString,
            hasClass: analysis.hasClass,
            hasTeacherAbsence: analysis.hasTeacherAbsence,
            mainTitle: highlight?.title ?? (analysis.hasTeacherAbsence ? "Cours annulé" : "Libre"),
            timeRange: highlight?.formattedTimeRange ?? "",
            location: highlight?.location ?? "",
            firstClassSummary: dayInsight.firstActiveCourseText ?? "Aucun cours",
            lastClassSummary: dayInsight.lastActiveCourseText ?? "",
            activeCount: analysis.activeEvents.count,
            absenceDetails: absenceList.isEmpty ? "Aucune absence" : absenceList,
            fullSummary: analysis.humanSummary
        )
    }
}

struct CheckHasClassIntent: AppIntent {
    static var title: LocalizedStringResource = "Vérifier si j'ai cours (Oui / Non)"
    static var description = IntentDescription(
        "Renvoie Oui ou Non pour savoir si tu as cours (en tenant compte de Pronote, Mon Bureau Numérique, du calendrier iPhone, des doublons et des absences professeurs).",
        categoryName: "Calendrier"
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Quand vérifier", default: .now)
    var scope: OUTCalendarCheckScope

    @Parameter(title: "De (heure ou date personnalisée)")
    var startDate: Date?

    @Parameter(title: "À (heure ou date personnalisée)")
    var endDate: Date?

    @Parameter(title: "Compter un prof absent comme Libre (Non)", default: true)
    var ignoreAbsentTeachers: Bool

    @Parameter(title: "Actualiser Pronote / MBN avant", default: true)
    var refreshRemote: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Ai-je cours \(\.$scope)") {
            \.$startDate
            \.$endDate
            \.$ignoreAbsentTeachers
            \.$refreshRemote
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let window = OUTCalendarIntentHelper.resolveWindow(
            scope: scope,
            startDate: startDate,
            endDate: endDate
        )
        let events = await CalendarShortcutsDataStore.loadDeduplicatedEvents(refreshRemote: refreshRemote)
        let analysis = CalendarScheduleAnalyzer.evaluateRange(start: window.start, end: window.end, in: events)

        let hasClassResult = ignoreAbsentTeachers ? analysis.hasClass : !analysis.allMatchingEvents.isEmpty

        let dialogMessage: String
        if hasClassResult {
            dialogMessage = "Oui : \(analysis.humanSummary)"
        } else if analysis.hasTeacherAbsence {
            let names = analysis.cancelledOrAbsentEvents
                .map { "\($0.title) (\($0.absenceReason ?? "Annulé"))" }
                .joined(separator: ", ")
            dialogMessage = "Non, tu es libre : \(names)."
        } else {
            dialogMessage = "Non, aucun cours ni événement prévu."
        }

        return .result(
            value: hasClassResult,
            dialog: IntentDialog("\(dialogMessage)")
        )
    }
}

struct AnalyzeScheduleIntent: AppIntent {
    static var title: LocalizedStringResource = "Savoir ce que j'ai à l'agenda"
    static var description = IntentDescription(
        "Analyse ton emploi du temps sur un créneau ou une journée et retourne les champs détaillés (Oui/Non, matière, salle, premier cours réel, absences).",
        categoryName: "Calendrier"
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Période", default: .today)
    var scope: OUTCalendarCheckScope

    @Parameter(title: "De (début du créneau)")
    var startDate: Date?

    @Parameter(title: "À (fin du créneau)")
    var endDate: Date?

    @Parameter(title: "Actualiser les agendas en ligne", default: true)
    var refreshRemote: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Analyser l'agenda \(\.$scope)") {
            \.$startDate
            \.$endDate
            \.$refreshRemote
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<OUTCalendarScheduleEntity> & ProvidesDialog {
        let window = OUTCalendarIntentHelper.resolveWindow(
            scope: scope,
            startDate: startDate,
            endDate: endDate
        )
        let events = await CalendarShortcutsDataStore.loadDeduplicatedEvents(refreshRemote: refreshRemote)
        let analysis = CalendarScheduleAnalyzer.evaluateRange(start: window.start, end: window.end, in: events)
        let dayInsight = CalendarScheduleAnalyzer.evaluateDay(window.start, in: events)

        let highlight = analysis.firstActiveEvent
            ?? analysis.cancelledOrAbsentEvents.first
        let entity = OUTCalendarIntentHelper.makeEntity(
            analysis: analysis,
            dayInsight: dayInsight,
            highlight: highlight
        )

        return .result(
            value: entity,
            dialog: IntentDialog("\(analysis.humanSummary)")
        )
    }
}

struct CheckAbsentTeachersIntent: AppIntent {
    static var title: LocalizedStringResource = "Vérifier les professeurs absents (Oui / Non)"
    static var description = IntentDescription(
        "Vérifie Pronote, Mon Bureau Numérique et tes calendriers pour détecter si un professeur est absent ou si un cours est annulé.",
        categoryName: "Calendrier"
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Période", default: .today)
    var dayScope: OUTCalendarAbsenceDayScope

    @Parameter(title: "Actualiser avant vérification", default: true)
    var refreshRemote: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Professeurs absents \(\.$dayScope)") {
            \.$refreshRemote
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let cal = Calendar.current
        let now = Date()
        let start: Date
        let end: Date

        switch dayScope {
        case .today:
            start = cal.startOfDay(for: now)
            end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        case .tomorrow:
            let tom = cal.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86400)
            start = cal.startOfDay(for: tom)
            end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        case .nextSevenDays:
            start = cal.startOfDay(for: now)
            end = cal.date(byAdding: .day, value: 7, to: start) ?? start.addingTimeInterval(7 * 86400)
        }

        let events = await CalendarShortcutsDataStore.loadDeduplicatedEvents(refreshRemote: refreshRemote)
        let analysis = CalendarScheduleAnalyzer.evaluateRange(start: start, end: end, in: events)
        let hasAbsence = analysis.hasTeacherAbsence

        let dialog: String
        if hasAbsence {
            let details = analysis.cancelledOrAbsentEvents.prefix(4).map { ev in
                "\(ev.title) (\(ev.formattedTimeRange) • \(ev.absenceReason ?? "Annulé"))"
            }.joined(separator: " ; ")
            dialog = "Oui : \(details)"
        } else {
            dialog = "Non, aucune absence professeur ni cours annulé détecté."
        }

        return .result(
            value: hasAbsence,
            dialog: IntentDialog("\(dialog)")
        )
    }
}

// MARK: - AppShortcuts (AppIntents iOS 16.0+)

struct OUTAppShortcutsProvider: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor { .orange }

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: UploadFileToFTPIntent(),
            phrases: [
                "Envoyer un fichier FTP avec \(.applicationName)",
                "Envoyer sur FTP via \(.applicationName)"
            ]
        )
        AppShortcut(
            intent: PickFTPFolderIntent(),
            phrases: [
                "Choisir un dossier FTP avec \(.applicationName)",
                "Dossier FTP dans \(.applicationName)"
            ]
        )
        AppShortcut(
            intent: DownloadFileFromFTPIntent(),
            phrases: [
                "Télécharger un fichier FTP avec \(.applicationName)",
                "Récupérer depuis FTP via \(.applicationName)"
            ]
        )
        AppShortcut(
            intent: GetOUTVaultFileIntent(),
            phrases: [
                "Obtenir le dernier fichier avec \(.applicationName)",
                "Dernier fichier téléchargé dans \(.applicationName)"
            ]
        )
        AppShortcut(
            intent: ListFTPDirectoryIntent(),
            phrases: [
                "Lister les fichiers FTP dans \(.applicationName)"
            ]
        )
        AppShortcut(
            intent: TestTCPPortIntent(),
            phrases: [
                "Tester un port réseau avec \(.applicationName)"
            ]
        )
        AppShortcut(
            intent: SaveToOUTVaultIntent(),
            phrases: [
                "Enregistrer dans le coffre \(.applicationName)"
            ]
        )
        AppShortcut(
            intent: CheckHasClassIntent(),
            phrases: [
                "Est-ce que j'ai cours dans \(.applicationName)",
                "Ai-je cours avec \(.applicationName)"
            ]
        )
        AppShortcut(
            intent: AnalyzeScheduleIntent(),
            phrases: [
                "Qu'est-ce que j'ai en cours avec \(.applicationName)",
                "Mon emploi du temps dans \(.applicationName)"
            ]
        )
        AppShortcut(
            intent: CheckAbsentTeachersIntent(),
            phrases: [
                "Y a-t-il un prof absent avec \(.applicationName)",
                "Professeurs absents dans \(.applicationName)"
            ]
        )
    }
}
