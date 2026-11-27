import Foundation
import Combine
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct PreviewFileItem: Identifiable, Equatable {
    let id = UUID()
    let url: URL
}

/// ViewModel optimisé du client FTP : connexion rapide, multi-envoi streaming, recherche et diag réseau.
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

    @Published private(set) var networkSnapshot: NetworkDiagnostics.LocalNetworkSnapshot
    @Published private(set) var lastErrorIsLocalNetworkDenied: Bool = false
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
    private let localNetworkManager: LocalNetworkManager
    private var ftpClient: FTPClient!
    private var activeTransferToken: FTPTransferCancellationToken?
    private var recursiveSearchTask: Task<Void, Never>?
    private var activeProfileInSession: FTPServerProfile?
    private var cancellables: Set<AnyCancellable> = []

    init(localFilesService: LocalFilesService, localNetworkManager: LocalNetworkManager) {
        self.localFilesService = localFilesService
        self.localNetworkManager = localNetworkManager
        self.networkSnapshot = localNetworkManager.snapshot
        self.ftpClient = FTPClient { [weak self] direction, message in
            self?.appendLog(direction, message)
        }

        localNetworkManager.$snapshot
            .removeDuplicates()
            .assign(to: &$networkSnapshot)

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
        if normalized == "/" { return [("Racine", "/")] }
        var crumbs: [(String, String)] = [("Racine", "/")]
        var running = ""
        for part in normalized.split(separator: "/") {
            running += "/\(part)"
            crumbs.append((String(part), running))
        }
        return crumbs
    }

    func refreshNetworkStatus() {
        localNetworkManager.refreshSnapshot()
    }

    func requestWiFiPermission() {
        localNetworkManager.requestPermissionIfNeeded(force: true)
    }

    func openIPhoneSettings() {
        localNetworkManager.openAppSettings()
    }

    // MARK: - Connexion & Profils

    func connectManual() {
        refreshNetworkStatus()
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
        refreshNetworkStatus()
        localNetworkManager.requestPermissionIfNeeded()
        applyProfileToForm(profile)
        persistLastUsedProfile(profile)
        upsertSavedProfile(profile)
        activeProfileInSession = profile

        lastErrorIsLocalNetworkDenied = false
        errorMessage = nil
        statusNotice = nil
        directoryItems = []
        recursiveSearchResults = []
        searchText = ""
        connectionState = .connecting("\(profile.host):\(profile.port)")

        Task {
            do {
                let resolvedPath = try await ftpClient.connect(profile: profile)
                self.localNetworkManager.markGrantedFromTraffic()
                self.currentPath = resolvedPath
                self.connectionState = .connected(host: "\(profile.host):\(profile.port)", path: resolvedPath)
                AppHaptics.success()
                await self.loadDirectory(path: resolvedPath)
            } catch {
                self.connectionState = .disconnected
                self.activeProfileInSession = nil
                if case FTPError.localNetworkDenied = error {
                    self.lastErrorIsLocalNetworkDenied = true
                    self.localNetworkManager.markDeniedFromTraffic()
                }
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
        statusNotice = "Serveur enregistré : \(profile.displayTitle)"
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
        activeProfileInSession = nil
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
            let result = try await withIdleReconnectRetry {
                try await ftpClient.listDirectory(path: path)
            }
            currentPath = result.resolvedPath
            if case .connected(let h, _) = connectionState {
                connectionState = .connected(host: h, path: result.resolvedPath)
            }
            directoryItems = result.items
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func withIdleReconnectRetry<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch let err as FTPError {
            let isDropped: Bool
            switch err {
            case .unexpectedDisconnect, .connectionFailed:
                isDropped = true
            default:
                isDropped = false
            }
            guard isDropped, let profile = activeProfileInSession else {
                throw err
            }
            var target = profile
            target.initialPath = currentPath
            appendLog(.info, "Session expirée, reconnexion automatique...")
            _ = try await ftpClient.connect(profile: target)
            return try await operation()
        }
    }

    // MARK: - Opérations distantes (Téléchargement / Multi-Envoi / Dossiers)

    func downloadItem(_ item: FTPItem, openPreviewAfter: Bool = false) {
        guard isConnected, !item.isDirectory else { return }
        guard activeTransfer == nil else {
            errorMessage = "Un transfert est déjà en cours."
            return
        }

        let token = FTPTransferCancellationToken()
        activeTransferToken = token
        let taskID = UUID()
        let start = CFAbsoluteTimeGetCurrent()
        activeTransfer = FTPTransferTask(
            id: taskID,
            filename: item.name,
            direction: .download,
            bytesTransferred: 0,
            totalBytes: item.size,
            queueSummary: nil,
            startedAt: start,
            bytesPerSecond: 0
        )
        statusNotice = nil
        lastDownloadedFile = nil

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("out_dl_\(UUID().uuidString)_\(item.name)")

        Task {
            do {
                try await withIdleReconnectRetry {
                    try await ftpClient.downloadFile(
                        remotePath: item.fullPath,
                        expectedSize: item.size,
                        destinationTempURL: tempURL,
                        cancellationToken: token
                    ) { [weak self] received, total in
                        let now = CFAbsoluteTimeGetCurrent()
                        let speed = Double(received) / max(0.12, now - start)
                        Task { @MainActor [weak self] in
                            guard let self, self.activeTransfer?.id == taskID else { return }
                            self.activeTransfer?.bytesTransferred = received
                            self.activeTransfer?.bytesPerSecond = speed
                            if let total {
                                self.activeTransfer?.totalBytes = total
                            }
                        }
                    }
                }

                let savedURL = try localFilesService.saveDownloadedTempFile(
                    tempURL: tempURL,
                    preferredFilename: item.name
                )
                self.activeTransfer = nil
                self.activeTransferToken = nil
                let downloadedItem = PreviewFileItem(url: savedURL)
                self.lastDownloadedFile = downloadedItem
                if openPreviewAfter {
                    self.previewItem = downloadedItem
                } else {
                    self.statusNotice = "Récupéré : \(savedURL.lastPathComponent)"
                }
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
            guard !urls.isEmpty else { return }
            let jobs = urls.map { (url: $0, name: $0.lastPathComponent, scoped: true, deleteAfter: false) }
            uploadBatch(jobs)
        }
    }

    func uploadPhotoPickerItems(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            var jobs: [(url: URL, name: String, scoped: Bool, deleteAfter: Bool)] = []
            for (idx, item) in items.enumerated() {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                    let filename = "media_\(Int(Date().timeIntervalSince1970))_\(idx + 1).\(ext)"
                    let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("out_up_\(UUID().uuidString)_\(filename)")
                    if (try? data.write(to: tempURL, options: .atomic)) != nil {
                        jobs.append((url: tempURL, name: filename, scoped: false, deleteAfter: true))
                    }
                }
            }
            guard !jobs.isEmpty else {
                errorMessage = "Impossible de lire les médias sélectionnés."
                return
            }
            uploadBatch(jobs)
        }
    }

    func uploadLocalFileItem(_ item: LocalFileItem) {
        guard !item.isDirectory else { return }
        uploadBatch([(url: item.url, name: item.name, scoped: false, deleteAfter: false)])
    }

    private func uploadBatch(_ jobs: [(url: URL, name: String, scoped: Bool, deleteAfter: Bool)]) {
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
        let destFolder = currentPath
        statusNotice = nil

        Task {
            var uploadedCount = 0
            defer {
                for job in jobs where job.deleteAfter {
                    try? FileManager.default.removeItem(at: job.url)
                }
                self.activeTransfer = nil
                self.activeTransferToken = nil
            }

            do {
                for (index, job) in jobs.enumerated() {
                    if token.isCancelled { throw FTPError.transferCancelled }
                    let scoped = job.scoped ? job.url.startAccessingSecurityScopedResource() : false
                    defer {
                        if scoped { job.url.stopAccessingSecurityScopedResource() }
                    }

                    let fileSize = (try? job.url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                    let taskID = UUID()
                    let start = CFAbsoluteTimeGetCurrent()
                    let summary = jobs.count > 1 ? "\(index + 1)/\(jobs.count)" : nil
                    self.activeTransfer = FTPTransferTask(
                        id: taskID,
                        filename: job.name,
                        direction: .upload,
                        bytesTransferred: 0,
                        totalBytes: fileSize,
                        queueSummary: summary,
                        startedAt: start,
                        bytesPerSecond: 0
                    )

                    let remoteDest = FTPListingParser.joinPath(destFolder, job.name)
                    try await withIdleReconnectRetry {
                        try await ftpClient.uploadFile(
                            localURL: job.url,
                            remotePath: remoteDest,
                            totalBytes: fileSize,
                            cancellationToken: token
                        ) { [weak self] sent, total in
                            let now = CFAbsoluteTimeGetCurrent()
                            let speed = Double(sent) / max(0.12, now - start)
                            Task { @MainActor [weak self] in
                                guard let self, self.activeTransfer?.id == taskID else { return }
                                self.activeTransfer?.bytesTransferred = sent
                                self.activeTransfer?.bytesPerSecond = speed
                                if let total {
                                    self.activeTransfer?.totalBytes = total
                                }
                            }
                        }
                    }
                    uploadedCount += 1
                }

                self.statusNotice = uploadedCount == 1
                    ? "Envoyé : \(jobs[0].name)"
                    : "\(uploadedCount) fichiers envoyés sur FTP"
                AppHaptics.success()
                await self.loadDirectory(path: destFolder)
            } catch {
                if case FTPError.transferCancelled = error {
                    self.statusNotice = uploadedCount > 0 ? "Envoi interrompu (\(uploadedCount)/\(jobs.count))." : "Envoi annulé."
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
                try await withIdleReconnectRetry {
                    try await ftpClient.makeDirectory(name: name, inside: currentPath)
                }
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
                try await withIdleReconnectRetry {
                    try await ftpClient.renameItem(from: item.fullPath, toNewName: newName)
                }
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
                try await withIdleReconnectRetry {
                    try await ftpClient.deleteItem(item)
                }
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
                let results = try await withIdleReconnectRetry {
                    try await ftpClient.searchRecursive(query: query, rootPath: root)
                }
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
