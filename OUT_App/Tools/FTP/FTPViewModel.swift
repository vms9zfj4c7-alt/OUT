import Foundation
import Combine
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct PreviewFileItem: Identifiable, Equatable {
    let id = UUID()
    let url: URL
}

/// ViewModel complet du client FTP : profils sauvegardés, exploration, recherche et transferts streaming.
@MainActor
final class FTPViewModel: ObservableObject {
    // Formulaire de connexion
    @Published var profileName: String = ""
    @Published var host: String = ""
    @Published var portText: String = "21"
    @Published var username: String = "anonymous"
    @Published var password: String = ""
    @Published var initialPath: String = "/"
    @Published var forceControlHostForPassive: Bool = false

    // Exploration & recherche
    @Published var searchText: String = ""
    @Published var searchScope: FTPSearchScope = .currentFolder
    @Published var sortOption: FTPSortOption = .name

    @Published private(set) var connectionState: FTPConnectionState = .disconnected
    @Published private(set) var currentPath: String = "/"
    @Published private(set) var directoryItems: [FTPItem] = []
    @Published private(set) var recursiveSearchResults: [FTPItem] = []
    @Published private(set) var displayedItems: [FTPItem] = []
    @Published private(set) var isLoadingDirectory: Bool = false
    @Published private(set) var isSearchingRecursive: Bool = false
    @Published private(set) var activeTransfer: FTPTransferTask?
    @Published private(set) var lastDownloadedFile: PreviewFileItem?
    @Published var previewItem: PreviewFileItem?
    @Published private(set) var savedProfiles: [FTPServerProfile] = []
    @Published private(set) var logs: [FTPLogEntry] = []
    @Published var statusNotice: String?
    @Published var errorMessage: String?

    private let savedProfilesKey = "out_ftp_saved_profiles_v1"
    private let lastUsedProfileKey = "out_ftp_last_profile_v1"
    private let localFilesService: LocalFilesService
    private var ftpClient: FTPClient!
    private var activeTransferToken: FTPTransferCancellationToken?
    private var recursiveSearchTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    init(localFilesService: LocalFilesService) {
        self.localFilesService = localFilesService
        self.ftpClient = FTPClient { [weak self] direction, message in
            self?.appendLog(direction, message)
        }

        loadSavedProfiles()
        loadLastUsedProfileFields()
        bindFiltering()
    }

    var isConnected: Bool {
        connectionState.isConnected
    }

    var canGoUp: Bool {
        isConnected && FTPListingParser.normalizePath(currentPath) != "/"
    }

    var pathBreadcrumbs: [(name: String, path: String)] {
        let normalized = FTPListingParser.normalizePath(currentPath)
        if normalized == "/" { return [("Racine /", "/")] }
        var crumbs: [(String, String)] = [("Racine", "/")]
        var running = ""
        for part in normalized.split(separator: "/") {
            running += "/\(part)"
            crumbs.append((String(part), running))
        }
        return crumbs
    }

    // MARK: - Connexion & Profils

    func connectManual() {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else {
            errorMessage = FTPError.invalidHost.localizedDescription
            return
        }
        let portString = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let portInt = Int(portString), portInt >= 1, portInt <= 65535 else {
            errorMessage = FTPError.invalidPort.localizedDescription
            return
        }

        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanInitial = initialPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingID = savedProfiles.first(where: {
            $0.host.caseInsensitiveCompare(cleanHost) == .orderedSame
                && $0.port == UInt16(portInt)
                && $0.username == (cleanUser.isEmpty ? "anonymous" : cleanUser)
        })?.id

        let profile = FTPServerProfile(
            id: existingID ?? UUID(),
            name: profileName.trimmingCharacters(in: .whitespacesAndNewlines),
            host: cleanHost,
            port: UInt16(portInt),
            username: cleanUser.isEmpty ? "anonymous" : cleanUser,
            password: password,
            initialPath: cleanInitial.isEmpty ? "/" : cleanInitial,
            forceControlHostForPassive: forceControlHostForPassive,
            lastUsedAt: Date()
        )
        connect(with: profile)
    }

    func connect(with profile: FTPServerProfile) {
        applyProfileToForm(profile)
        persistLastUsedProfile(profile)
        upsertSavedProfile(profile)

        errorMessage = nil
        statusNotice = nil
        directoryItems = []
        recursiveSearchResults = []
        searchText = ""
        connectionState = .connecting("\(profile.host):\(profile.port)")

        Task {
            do {
                let resolvedPath = try await ftpClient.connect(profile: profile)
                self.currentPath = resolvedPath
                self.connectionState = .connected(host: "\(profile.host):\(profile.port)", path: resolvedPath)
                AppHaptics.success()
                await self.loadDirectory(path: resolvedPath)
            } catch {
                self.connectionState = .disconnected
                self.errorMessage = error.localizedDescription
                AppHaptics.warning()
            }
        }
    }

    func saveCurrentProfileBookmark() {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else {
            errorMessage = FTPError.invalidHost.localizedDescription
            return
        }
        let portInt = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 21
        let clampedPort = UInt16(min(max(portInt, 1), 65535))
        let profile = FTPServerProfile(
            name: profileName.trimmingCharacters(in: .whitespacesAndNewlines),
            host: cleanHost,
            port: clampedPort,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "anonymous" : username,
            password: password,
            initialPath: initialPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "/" : initialPath,
            forceControlHostForPassive: forceControlHostForPassive,
            lastUsedAt: Date()
        )
        upsertSavedProfile(profile)
        persistLastUsedProfile(profile)
        statusNotice = "Profil enregistré : \(profile.displayTitle)"
        AppHaptics.success()
    }

    func applyProfileToForm(_ profile: FTPServerProfile) {
        profileName = profile.name
        host = profile.host
        portText = String(profile.port)
        username = profile.username
        password = profile.password
        initialPath = profile.initialPath
        forceControlHostForPassive = profile.forceControlHostForPassive
    }

    func deleteSavedProfile(_ profile: FTPServerProfile) {
        savedProfiles.removeAll { $0.id == profile.id }
        saveProfilesToDisk()
    }

    func disconnect() {
        recursiveSearchTask?.cancel()
        recursiveSearchTask = nil
        activeTransferToken?.cancel()
        activeTransferToken = nil
        activeTransfer = nil
        isSearchingRecursive = false
        isLoadingDirectory = false

        Task {
            await ftpClient.disconnect()
        }
        directoryItems = []
        recursiveSearchResults = []
        displayedItems = []
        currentPath = "/"
        connectionState = .disconnected
        appendLog(.info, "Déconnecté du serveur FTP.")
    }

    // MARK: - Navigation & Recherche

    func openItem(_ item: FTPItem) {
        if item.isDirectory {
            navigate(to: item.fullPath)
        }
    }

    func goUp() {
        guard canGoUp else { return }
        navigate(to: FTPListingParser.parentPath(of: currentPath))
    }

    func navigate(to path: String) {
        guard isConnected else { return }
        recursiveSearchTask?.cancel()
        isSearchingRecursive = false
        recursiveSearchResults = []
        if searchScope == .recursive {
            searchScope = .currentFolder
        }
        Task {
            await loadDirectory(path: path)
        }
    }

    func refreshCurrentDirectory() {
        guard isConnected else { return }
        if searchScope == .recursive && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            triggerRecursiveSearch(query: searchText)
            return
        }
        Task {
            await loadDirectory(path: currentPath)
        }
    }

    private func loadDirectory(path: String) async {
        isLoadingDirectory = true
        defer { isLoadingDirectory = false }

        do {
            let result = try await ftpClient.listDirectory(path: path)
            currentPath = result.resolvedPath
            if case .connected(let h, _) = connectionState {
                connectionState = .connected(host: h, path: result.resolvedPath)
            }
            directoryItems = result.items
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Opérations distantes (Téléchargement / Envoi / Dossiers)

    func downloadItem(_ item: FTPItem) {
        guard isConnected, !item.isDirectory else { return }
        guard activeTransfer == nil else {
            errorMessage = "Un transfert est déjà en cours."
            return
        }

        let token = FTPTransferCancellationToken()
        activeTransferToken = token
        let taskID = UUID()
        activeTransfer = FTPTransferTask(
            id: taskID,
            filename: item.name,
            direction: .download,
            bytesTransferred: 0,
            totalBytes: item.size
        )
        statusNotice = nil
        lastDownloadedFile = nil

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("out_dl_\(UUID().uuidString)_\(item.name)")

        Task {
            do {
                try await ftpClient.downloadFile(
                    remotePath: item.fullPath,
                    expectedSize: item.size,
                    destinationTempURL: tempURL,
                    cancellationToken: token
                ) { [weak self] received, total in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeTransfer?.id == taskID else { return }
                        self.activeTransfer?.bytesTransferred = received
                        if let total {
                            self.activeTransfer?.totalBytes = total
                        }
                    }
                }

                let savedURL = try localFilesService.saveDownloadedTempFile(
                    tempURL: tempURL,
                    preferredFilename: item.name
                )
                self.activeTransfer = nil
                self.activeTransferToken = nil
                self.lastDownloadedFile = PreviewFileItem(url: savedURL)
                self.statusNotice = "Récupéré dans Fichiers : \(savedURL.lastPathComponent)"
                AppHaptics.success()
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                self.activeTransfer = nil
                self.activeTransferToken = nil
                if case FTPError.transferCancelled = error {
                    self.statusNotice = "Téléchargement annulé."
                } else {
                    self.errorMessage = error.localizedDescription
                    AppHaptics.warning()
                }
            }
        }
    }

    func uploadExternalPickedFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            errorMessage = "Sélection impossible : \(error.localizedDescription)"
        case .success(let urls):
            guard let first = urls.first else { return }
            uploadLocalURL(first, preferredName: first.lastPathComponent, needsSecurityScope: true)
        }
    }

    func uploadPhotoPickerItem(_ item: PhotosPickerItem) {
        Task {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    errorMessage = "Impossible de lire ce média depuis la photothèque."
                    return
                }
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let stamp = Int(Date().timeIntervalSince1970)
                let filename = "photo_\(stamp).\(ext)"
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("out_up_\(UUID().uuidString)_\(filename)")
                try data.write(to: tempURL, options: .atomic)
                uploadLocalURL(tempURL, preferredName: filename, needsSecurityScope: false, deleteSourceAfter: true)
            } catch {
                errorMessage = "Préparation photo impossible : \(error.localizedDescription)"
            }
        }
    }

    func uploadLocalFileItem(_ item: LocalFileItem) {
        guard !item.isDirectory else { return }
        uploadLocalURL(item.url, preferredName: item.name, needsSecurityScope: false)
    }

    private func uploadLocalURL(
        _ localURL: URL,
        preferredName: String,
        needsSecurityScope: Bool,
        deleteSourceAfter: Bool = false
    ) {
        guard isConnected else {
            errorMessage = FTPError.notConnected.localizedDescription
            return
        }
        guard activeTransfer == nil else {
            errorMessage = "Un transfert est déjà en cours."
            return
        }

        let token = FTPTransferCancellationToken()
        activeTransferToken = token
        let taskID = UUID()
        let remoteDest = FTPListingParser.joinPath(currentPath, preferredName)

        Task {
            let scoped = needsSecurityScope ? localURL.startAccessingSecurityScopedResource() : false
            defer {
                if scoped { localURL.stopAccessingSecurityScopedResource() }
                if deleteSourceAfter { try? FileManager.default.removeItem(at: localURL) }
            }

            let fileSize = (try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            self.activeTransfer = FTPTransferTask(
                id: taskID,
                filename: preferredName,
                direction: .upload,
                bytesTransferred: 0,
                totalBytes: fileSize
            )
            self.statusNotice = nil

            do {
                try await ftpClient.uploadFile(
                    localURL: localURL,
                    remotePath: remoteDest,
                    totalBytes: fileSize,
                    cancellationToken: token
                ) { [weak self] sent, total in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeTransfer?.id == taskID else { return }
                        self.activeTransfer?.bytesTransferred = sent
                        if let total {
                            self.activeTransfer?.totalBytes = total
                        }
                    }
                }
                self.activeTransfer = nil
                self.activeTransferToken = nil
                self.statusNotice = "Envoyé sur FTP : \(preferredName)"
                AppHaptics.success()
                await self.loadDirectory(path: self.currentPath)
            } catch {
                self.activeTransfer = nil
                self.activeTransferToken = nil
                if case FTPError.transferCancelled = error {
                    self.statusNotice = "Envoi annulé."
                } else {
                    self.errorMessage = error.localizedDescription
                    AppHaptics.warning()
                }
            }
        }
    }

    func cancelActiveTransfer() {
        activeTransferToken?.cancel()
    }

    func createFolder(named name: String) {
        guard isConnected else { return }
        Task {
            do {
                try await ftpClient.makeDirectory(name: name, inside: currentPath)
                statusNotice = "Dossier créé : \(name)"
                AppHaptics.success()
                await loadDirectory(path: currentPath)
            } catch {
                errorMessage = error.localizedDescription
                AppHaptics.warning()
            }
        }
    }

    func renameItem(_ item: FTPItem, to newName: String) {
        guard isConnected else { return }
        Task {
            do {
                try await ftpClient.renameItem(from: item.fullPath, toNewName: newName)
                statusNotice = "Renommé en : \(newName)"
                AppHaptics.success()
                await loadDirectory(path: currentPath)
            } catch {
                errorMessage = error.localizedDescription
                AppHaptics.warning()
            }
        }
    }

    func deleteItem(_ item: FTPItem) {
        guard isConnected else { return }
        Task {
            do {
                try await ftpClient.deleteItem(item)
                statusNotice = "Supprimé : \(item.name)"
                AppHaptics.soft()
                await loadDirectory(path: currentPath)
            } catch {
                errorMessage = error.localizedDescription
                AppHaptics.warning()
            }
        }
    }

    func clearLogs() {
        logs.removeAll()
    }

    // MARK: - Filtrage & Persistance

    private func bindFiltering() {
        Publishers.CombineLatest4(
            $directoryItems,
            $recursiveSearchResults,
            $searchText,
            $searchScope
        )
        .combineLatest($sortOption)
        .map { combined, sort in
            let (dirItems, recursiveItems, rawQuery, scope) = combined
            let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            let source: [FTPItem]
            if query.isEmpty {
                source = dirItems
            } else if scope == .recursive {
                source = recursiveItems.filter {
                    $0.name.localizedCaseInsensitiveContains(query)
                        || $0.fullPath.localizedCaseInsensitiveContains(query)
                }
            } else {
                source = dirItems.filter {
                    $0.name.localizedCaseInsensitiveContains(query)
                        || $0.fileExtension.localizedCaseInsensitiveContains(query)
                }
            }

            return source.sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory {
                    return lhs.isDirectory
                }
                switch sort {
                case .name:
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                case .size:
                    let ls = lhs.size ?? -1
                    let rs = rhs.size ?? -1
                    if ls != rs { return ls > rs }
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                case .date:
                    let ld = lhs.modifiedDate ?? .distantPast
                    let rd = rhs.modifiedDate ?? .distantPast
                    if ld != rd { return ld > rd }
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                }
            }
        }
        .assign(to: &$displayedItems)

        Publishers.CombineLatest($searchText, $searchScope)
            .debounce(for: .milliseconds(420), scheduler: RunLoop.main)
            .sink { [weak self] query, scope in
                guard let self else { return }
                if scope == .recursive && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.triggerRecursiveSearch(query: query)
                } else {
                    self.recursiveSearchTask?.cancel()
                    self.isSearchingRecursive = false
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.recursiveSearchResults = []
                    }
                }
            }
            .store(in: &cancellables)
    }

    private func triggerRecursiveSearch(query: String) {
        guard isConnected else { return }
        recursiveSearchTask?.cancel()
        let root = currentPath
        isSearchingRecursive = true

        recursiveSearchTask = Task {
            defer { self.isSearchingRecursive = false }
            do {
                let results = try await ftpClient.searchRecursive(query: query, rootPath: root)
                if !Task.isCancelled {
                    self.recursiveSearchResults = results
                }
            } catch {
                if !Task.isCancelled {
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func appendLog(_ direction: FTPLogEntry.Direction, _ message: String) {
        logs.append(FTPLogEntry(direction: direction, message: message))
        if logs.count > 250 {
            logs.removeFirst(logs.count - 250)
        }
    }

    private func loadSavedProfiles() {
        guard let data = UserDefaults.standard.data(forKey: savedProfilesKey),
              let decoded = try? JSONDecoder().decode([FTPServerProfile].self, from: data) else {
            savedProfiles = []
            return
        }
        savedProfiles = decoded.sorted { $0.lastUsedAt > $1.lastUsedAt }
    }

    private func saveProfilesToDisk() {
        if let data = try? JSONEncoder().encode(savedProfiles) {
            UserDefaults.standard.set(data, forKey: savedProfilesKey)
        }
    }

    private func upsertSavedProfile(_ profile: FTPServerProfile) {
        var updated = profile
        updated.lastUsedAt = Date()
        if let idx = savedProfiles.firstIndex(where: { $0.id == updated.id }) {
            savedProfiles[idx] = updated
        } else {
            savedProfiles.insert(updated, at: 0)
        }
        savedProfiles.sort { $0.lastUsedAt > $1.lastUsedAt }
        if savedProfiles.count > 20 {
            savedProfiles = Array(savedProfiles.prefix(20))
        }
        saveProfilesToDisk()
    }

    private func loadLastUsedProfileFields() {
        if let data = UserDefaults.standard.data(forKey: lastUsedProfileKey),
           let decoded = try? JSONDecoder().decode(FTPServerProfile.self, from: data) {
            applyProfileToForm(decoded)
        }
    }

    private func persistLastUsedProfile(_ profile: FTPServerProfile) {
        if let data = try? JSONEncoder().encode(profile) {
            UserDefaults.standard.set(data, forKey: lastUsedProfileKey)
        }
    }
}
