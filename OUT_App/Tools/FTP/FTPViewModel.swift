import Foundation
import Combine
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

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
    @Published var isSearchPresented: Bool = false
    @Published private(set) var searchFocusTrigger: Int = 0
    @Published var sortOption: FTPSortOption = .name

    @Published private(set) var networkSnapshot: NetworkDiagnostics.LocalNetworkSnapshot
    @Published private(set) var lastErrorIsLocalNetworkDenied: Bool = false
    @Published private(set) var connectionState: FTPConnectionState = .disconnected
    @Published private(set) var currentPath: String = "/"
    @Published private(set) var navigationDirection: OUTNavigationDirection = .forward
    @Published private(set) var directoryItems: [FTPItem] = []
    @Published private(set) var recursiveSearchResults: [FTPItem] = []
    @Published private(set) var displayedItems: [FTPItem] = []
    @Published private(set) var isLoadingDirectory: Bool = false
    @Published private(set) var isRefreshingInBackground: Bool = false
    @Published private(set) var isSearchingRecursive: Bool = false
    @Published private(set) var isDeletingRemote: Bool = false
    @Published var isSelectionMode: Bool = false
    @Published var selectedItemIDs: Set<String> = []
    @Published var pendingDeletionItems: [FTPItem] = []
    @Published private(set) var hasActiveTransfer: Bool = false
    let transferState = FTPTransferState()
    @Published private(set) var lastDownloadedFile: PreviewFileItem?
    @Published var previewItem: PreviewFileItem?
    @Published private(set) var savedProfiles: [FTPServerProfile] = []
    @Published private(set) var logs: [FTPLogEntry] = []
    @Published var statusNotice: String?
    @Published var errorMessage: String?
    @Published private(set) var liveActivityDiagnostic: FTPLiveActivityDiagnostic

    private let localFilesService: LocalFilesService
    private let localNetworkManager: LocalNetworkManager
    private weak var widgetCenterStore: OUTWidgetCenterStore?
    private var ftpClient: FTPClient!
    private var activeTransferToken: FTPTransferCancellationToken?
    private var recursiveSearchTask: Task<Void, Never>?
    private var navigationTask: Task<Void, Never>?
    private var activeProfileInSession: FTPServerProfile?
    private var directoryCache: [String: [FTPItem]] = [:]
    private var downloadedPreviewCache: [String: URL] = [:]
    private var transferEstimator = FTPAdaptiveTransferEstimator()
    private let liveActivityManager = FTPLiveActivityManager()
    private var lastSnapshotProgressSyncAt: CFAbsoluteTime = 0
    private var isInBatchUpload = false
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var cancellables: Set<AnyCancellable> = []

    init(
        localFilesService: LocalFilesService,
        localNetworkManager: LocalNetworkManager,
        widgetCenterStore: OUTWidgetCenterStore? = nil
    ) {
        self.localFilesService = localFilesService
        self.localNetworkManager = localNetworkManager
        self.widgetCenterStore = widgetCenterStore
        self.networkSnapshot = localNetworkManager.snapshot
        self.liveActivityDiagnostic = liveActivityManager.currentDiagnostic()
        self.ftpClient = FTPClient { [weak self] direction, message in
            self?.appendLog(direction, message)
        }

        if let widgetCenterStore {
            liveActivityManager.updateCustomization(widgetCenterStore.customization)
            widgetCenterStore.onCustomizationChanged = { [weak self] custom in
                self?.liveActivityManager.updateCustomization(custom)
            }
        }

        liveActivityManager.onDiagnosticChanged = { [weak self] diag in
            self?.liveActivityDiagnostic = diag
        }
        liveActivityManager.onLog = { [weak self] direction, message in
            self?.appendLog(direction, message)
        }

        localNetworkManager.$snapshot
            .removeDuplicates()
            .assign(to: &$networkSnapshot)

        Publishers.CombineLatest3(
            localFilesService.$items,
            localNetworkManager.$snapshot,
            $connectionState
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _ in
            self?.syncWidgetSnapshot()
        }
        .store(in: &cancellables)

        loadSavedProfiles()
        loadLastUsedProfileFields()
        bindFiltering()
        syncWidgetSnapshot()
    }

    var isConnected: Bool {
        connectionState.isConnected
    }

    var canGoUp: Bool {
        isConnected && FTPListingParser.normalizePath(currentPath) != "/"
    }

    var explorerNavigationTitle: String {
        guard isConnected else { return "FTP" }
        let normalized = FTPListingParser.normalizePath(currentPath)
        if normalized == "/" {
            return connectionState.statusText
        }
        let folder = normalized.split(separator: "/").last.map(String.init) ?? ""
        return folder.isEmpty ? connectionState.statusText : folder
    }

    var explorerHostLabel: String {
        connectionState.statusText
    }

    var previewableFilesInFolder: [FTPItem] {
        displayedItems.filter { !$0.isDirectory }
    }

    var selectedItems: [FTPItem] {
        displayedItems.filter { selectedItemIDs.contains($0.id) }
    }

    func enterSelectionMode() {
        guard isConnected else { return }
        selectedItemIDs.removeAll()
        isSelectionMode = true
    }

    func exitSelectionMode() {
        isSelectionMode = false
        selectedItemIDs.removeAll()
        pendingDeletionItems = []
    }

    func toggleSelection(for item: FTPItem) {
        if selectedItemIDs.contains(item.id) {
            selectedItemIDs.remove(item.id)
        } else {
            selectedItemIDs.insert(item.id)
        }
    }

    func toggleSelectAllDisplayed() {
        let allIDs = Set(displayedItems.map(\.id))
        if !allIDs.isEmpty && selectedItemIDs == allIDs {
            selectedItemIDs.removeAll()
        } else {
            selectedItemIDs = allIDs
        }
    }

    var folderSummaryText: String {
        let total = displayedItems.count
        guard total > 0 else { return "" }
        let dirs = displayedItems.filter(\.isDirectory).count
        let files = total - dirs
        let knownBytes = displayedItems.reduce(Int64(0)) { acc, item in
            acc + (item.isDirectory ? 0 : (item.size ?? 0))
        }
        var parts: [String] = []
        if dirs > 0 && files > 0 {
            parts.append("\(dirs) doss.")
            parts.append("\(files) fich.")
        } else if dirs > 0 {
            parts.append("\(dirs) dossier\(dirs > 1 ? "s" : "")")
        } else {
            parts.append("\(files) fichier\(files > 1 ? "s" : "")")
        }
        if knownBytes > 0 {
            parts.append(OUTFormatters.formatSize(knownBytes))
        }
        return parts.joined(separator: " • ")
    }

    func isCachedLocally(_ item: FTPItem) -> Bool {
        guard !item.isDirectory,
              let url = downloadedPreviewCache[previewCacheKey(for: item)] else {
            return false
        }
        return FileManager.default.fileExists(atPath: url.path)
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
                self.widgetCenterStore?.recordActivity(
                    title: "Connecté : \(profile.host)",
                    subtitle: "Port \(profile.port) • \(resolvedPath)",
                    category: .connection,
                    status: .completed
                )
                AppHaptics.success()
                await self.loadDirectory(path: resolvedPath)
            } catch {
                self.connectionState = .disconnected
                self.activeProfileInSession = nil
                if case FTPError.localNetworkDenied = error {
                    self.lastErrorIsLocalNetworkDenied = true
                    self.localNetworkManager.markDeniedFromTraffic()
                }
                self.widgetCenterStore?.recordActivity(
                    title: "Échec connexion \(profile.host)",
                    subtitle: error.localizedDescription,
                    category: .connection,
                    status: .failed
                )
                self.reportError(error)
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
        let wasConnected = isConnected
        let previousHost = explorerHostLabel
        navigationTask?.cancel()
        navigationTask = nil
        recursiveSearchTask?.cancel()
        recursiveSearchTask = nil
        activeTransferToken?.cancel()
        activeTransferToken = nil
        isInBatchUpload = false
        liveActivityManager.handleTransferEnded(outcome: .cancelled)
        setActiveTransferTask(nil)
        activeProfileInSession = nil
        directoryCache.removeAll()
        downloadedPreviewCache.removeAll()
        isSearchingRecursive = false
        isLoadingDirectory = false
        isRefreshingInBackground = false
        isDeletingRemote = false
        isSelectionMode = false
        selectedItemIDs.removeAll()
        pendingDeletionItems = []
        closeSearch()

        Task {
            await ftpClient.disconnect()
        }
        directoryItems = []
        recursiveSearchResults = []
        displayedItems = []
        currentPath = "/"
        connectionState = .disconnected
        if wasConnected {
            widgetCenterStore?.recordActivity(
                title: "Session FTP fermée",
                subtitle: previousHost,
                category: .connection,
                status: .info
            )
        }
        appendLog(.info, "Déconnecté du serveur FTP.")
    }

    // MARK: - Navigation & Recherche

    func openSearch() {
        guard isConnected else { return }
        if !isSearchPresented {
            isSearchPresented = true
        }
        searchFocusTrigger &+= 1
    }

    func closeSearch() {
        recursiveSearchTask?.cancel()
        isSearchingRecursive = false
        recursiveSearchResults = []
        searchText = ""
        if searchScope == .recursive {
            searchScope = .currentFolder
        }
        isSearchPresented = false
    }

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
        let normalized = FTPListingParser.normalizePath(path)
        let oldPath = FTPListingParser.normalizePath(currentPath)
        isSelectionMode = false
        selectedItemIDs.removeAll()
        pendingDeletionItems = []
        closeSearch()
        navigationTask?.cancel()
        if normalized != oldPath {
            let oldDepth = oldPath.split(separator: "/").count
            let newDepth = normalized.split(separator: "/").count
            navigationDirection = (newDepth < oldDepth) ? .backward : .forward
            currentPath = normalized
            if case .connected(let h, _) = connectionState {
                connectionState = .connected(host: h, path: normalized)
            }
            if let cached = directoryCache[normalized] {
                directoryItems = cached
                isLoadingDirectory = false
                isRefreshingInBackground = true
            } else {
                directoryItems = []
                isLoadingDirectory = true
                isRefreshingInBackground = false
            }
        }
        navigationTask = Task {
            await loadDirectory(path: normalized, forceRefresh: false)
        }
    }

    func refreshCurrentDirectory() {
        guard isConnected else { return }
        if searchScope == .recursive && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            triggerRecursiveSearch(query: searchText)
            return
        }
        navigationTask?.cancel()
        let path = currentPath
        navigationTask = Task {
            await loadDirectory(path: path, forceRefresh: true)
        }
    }

    private func loadDirectory(path: String, forceRefresh: Bool = false) async {
        let normalized = FTPListingParser.normalizePath(path)
        if !forceRefresh, let cached = directoryCache[normalized] {
            currentPath = normalized
            if case .connected(let h, _) = connectionState {
                connectionState = .connected(host: h, path: normalized)
            }
            directoryItems = cached
            isLoadingDirectory = false
            isRefreshingInBackground = true
        } else {
            isLoadingDirectory = true
            isRefreshingInBackground = false
        }

        defer {
            isLoadingDirectory = false
            isRefreshingInBackground = false
        }

        do {
            let result = try await withIdleReconnectRetry {
                try await ftpClient.listDirectory(path: normalized)
            }
            guard !Task.isCancelled else { return }
            directoryCache[result.resolvedPath] = result.items
            FTPFolderHistoryStore.recordFolder(
                result.resolvedPath,
                subdirectories: result.items.filter(\.isDirectory).map(\.fullPath)
            )
            if currentPath != result.resolvedPath {
                currentPath = result.resolvedPath
            }
            if case .connected(let h, let existingPath) = connectionState, existingPath != result.resolvedPath {
                connectionState = .connected(host: h, path: result.resolvedPath)
            }
            if directoryItems != result.items {
                directoryItems = result.items
            }
        } catch {
            guard !Task.isCancelled else { return }
            reportError(error)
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

        let cacheKey = previewCacheKey(for: item)
        if openPreviewAfter,
           let cachedURL = downloadedPreviewCache[cacheKey],
           FileManager.default.fileExists(atPath: cachedURL.path) {
            let cachedPreview = PreviewFileItem(url: cachedURL)
            self.lastDownloadedFile = cachedPreview
            self.previewItem = cachedPreview
            AppHaptics.selection()
            return
        }

        guard transferState.task == nil else {
            errorMessage = "Un transfert est déjà en cours."
            return
        }

        let token = FTPTransferCancellationToken()
        activeTransferToken = token
        let taskID = UUID()
        let start = CFAbsoluteTimeGetCurrent()
        setActiveTransferTask(FTPTransferTask(
            id: taskID,
            filename: item.name,
            direction: .download,
            bytesTransferred: 0,
            totalBytes: item.size,
            queueSummary: nil,
            startedAt: start,
            bytesPerSecond: 0
        ))
        statusNotice = nil
        lastDownloadedFile = nil

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("out_dl_\(UUID().uuidString)_\(item.name)")
        let progressHandler = makeProgressHandler(taskID: taskID, startedAt: start)

        Task {
            do {
                try await withIdleReconnectRetry {
                    try await ftpClient.downloadFile(
                        remotePath: item.fullPath,
                        expectedSize: item.size,
                        destinationTempURL: tempURL,
                        cancellationToken: token,
                        onProgress: progressHandler
                    )
                }

                let savedURL = try localFilesService.saveDownloadedTempFile(
                    tempURL: tempURL,
                    preferredFilename: item.name
                )
                self.downloadedPreviewCache[cacheKey] = savedURL
                self.liveActivityManager.handleTransferEnded(outcome: .completed(summary: "Récupéré : \(savedURL.lastPathComponent)"))
                self.widgetCenterStore?.recordActivity(
                    title: "Récupéré : \(savedURL.lastPathComponent)",
                    subtitle: self.explorerHostLabel,
                    detail: item.size.map { OUTFormatters.formatSize($0) },
                    category: .transferDownload,
                    status: .completed
                )
                self.setActiveTransferTask(nil)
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
                let cancelled = {
                    if case FTPError.transferCancelled = error { return true }
                    return false
                }()
                self.liveActivityManager.handleTransferEnded(outcome: cancelled ? .cancelled : .failed)
                self.widgetCenterStore?.recordActivity(
                    title: cancelled ? "Téléchargement annulé" : "Échec téléchargement",
                    subtitle: item.name,
                    detail: cancelled ? nil : error.localizedDescription,
                    category: .transferDownload,
                    status: cancelled ? .cancelled : .failed
                )
                self.setActiveTransferTask(nil)
                self.activeTransferToken = nil
                if cancelled {
                    self.statusNotice = "Téléchargement annulé."
                } else {
                    self.reportError(error)
                    AppHaptics.warning()
                }
            }
        }
    }

    private enum FTPUploadSource {
        case fileURL(url: URL, name: String, securityScoped: Bool, deleteAfter: Bool)
        case photoItem(item: PhotosPickerItem, index: Int)
    }

    func uploadExternalPickedURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let sources = urls.map {
            FTPUploadSource.fileURL(
                url: $0,
                name: $0.lastPathComponent,
                securityScoped: false,
                deleteAfter: true
            )
        }
        uploadBatch(sources)
    }

    func uploadPhotoPickerItems(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        let sources = items.enumerated().map { FTPUploadSource.photoItem(item: $0.element, index: $0.offset) }
        uploadBatch(sources)
    }

    func uploadLocalFileItem(_ item: LocalFileItem) {
        guard !item.isDirectory else { return }
        uploadBatch([.fileURL(url: item.url, name: item.name, securityScoped: false, deleteAfter: false)])
    }

    private func uploadBatch(_ sources: [FTPUploadSource]) {
        guard isConnected else {
            errorMessage = FTPError.notConnected.localizedDescription
            return
        }
        guard transferState.task == nil else {
            errorMessage = "Un transfert est déjà en cours."
            return
        }

        let token = FTPTransferCancellationToken()
        activeTransferToken = token
        let destFolder = currentPath
        statusNotice = nil
        isInBatchUpload = true

        Task {
            var uploadedCount = 0
            var lastUploadedName = ""
            var prefetchedPhoto: (index: Int, task: Task<(url: URL, filename: String)?, Never>)?
            defer {
                if let pending = prefetchedPhoto {
                    pending.task.cancel()
                    Task {
                        if let resolved = await pending.task.value {
                            try? FileManager.default.removeItem(at: resolved.url)
                        }
                    }
                }
                self.isInBatchUpload = false
                self.setActiveTransferTask(nil)
                self.activeTransferToken = nil
            }

            do {
                for (index, source) in sources.enumerated() {
                    if token.isCancelled { throw FTPError.transferCancelled }

                    let currentPrefetch: Task<(url: URL, filename: String)?, Never>?
                    if let pending = prefetchedPhoto, pending.index == index {
                        currentPrefetch = pending.task
                        prefetchedPhoto = nil
                    } else {
                        currentPrefetch = nil
                    }

                    // Anticipe la préparation du média suivant pendant le transfert réseau courant
                    if index + 1 < sources.count,
                       case .photoItem(let nextItem, let nextIndex) = sources[index + 1] {
                        prefetchedPhoto = (
                            index: index + 1,
                            task: Task {
                                await PickedMediaFile.resolve(item: nextItem, index: nextIndex)
                            }
                        )
                    }

                    let summary = sources.count > 1 ? "\(index + 1)/\(sources.count)" : nil
                    if let uploadedName = try await uploadSingleSource(
                        source,
                        destFolder: destFolder,
                        summary: summary,
                        totalSources: sources.count,
                        prefetchedPhotoTask: currentPrefetch,
                        token: token
                    ) {
                        uploadedCount += 1
                        lastUploadedName = uploadedName
                    }
                }

                guard uploadedCount > 0 else {
                    self.liveActivityManager.handleTransferEnded(outcome: .failed)
                    self.widgetCenterStore?.recordActivity(
                        title: "Échec envoi FTP",
                        subtitle: "Impossible de lire les médias sélectionnés.",
                        category: .transferUpload,
                        status: .failed
                    )
                    reportError(FTPError.fileAccessFailed("Impossible de lire les médias sélectionnés."))
                    AppHaptics.warning()
                    return
                }

                let finalNotice = uploadedCount == 1
                    ? "Envoyé : \(lastUploadedName)"
                    : "\(uploadedCount) fichiers envoyés sur FTP"
                self.liveActivityManager.handleTransferEnded(outcome: .completed(summary: finalNotice))
                self.widgetCenterStore?.recordActivity(
                    title: finalNotice,
                    subtitle: self.explorerHostLabel,
                    detail: uploadedCount > 1 ? "\(uploadedCount) fichiers" : nil,
                    category: .transferUpload,
                    status: .completed
                )
                self.statusNotice = finalNotice
                AppHaptics.success()
                self.directoryCache.removeValue(forKey: destFolder)
                await self.loadDirectory(path: destFolder, forceRefresh: true)
            } catch {
                let cancelled = {
                    if case FTPError.transferCancelled = error { return true }
                    return false
                }()
                self.liveActivityManager.handleTransferEnded(outcome: cancelled ? .cancelled : .failed)
                self.widgetCenterStore?.recordActivity(
                    title: cancelled ? "Envoi annulé" : "Échec envoi FTP",
                    subtitle: uploadedCount > 0 ? "\(uploadedCount)/\(sources.count) fichier(s)" : self.explorerHostLabel,
                    detail: cancelled ? nil : error.localizedDescription,
                    category: .transferUpload,
                    status: cancelled ? .cancelled : .failed
                )
                if cancelled {
                    self.statusNotice = uploadedCount > 0 ? "Envoi interrompu (\(uploadedCount)/\(sources.count))." : "Envoi annulé."
                } else {
                    self.reportError(error)
                    AppHaptics.warning()
                }
            }
        }
    }

    private func uploadSingleSource(
        _ source: FTPUploadSource,
        destFolder: String,
        summary: String?,
        totalSources: Int,
        prefetchedPhotoTask: Task<(url: URL, filename: String)?, Never>? = nil,
        token: FTPTransferCancellationToken
    ) async throws -> String? {
        let localURL: URL
        let displayName: String
        let securityScoped: Bool
        let deleteAfter: Bool

        switch source {
        case .fileURL(let url, let name, let scoped, let shouldDelete):
            localURL = url
            displayName = name
            securityScoped = scoped
            deleteAfter = shouldDelete
        case .photoItem(let item, let index):
            let prepTaskID = UUID()
            let prepStart = CFAbsoluteTimeGetCurrent()
            setActiveTransferTask(FTPTransferTask(
                id: prepTaskID,
                filename: "Préparation média \(index + 1)...",
                direction: .upload,
                bytesTransferred: 0,
                totalBytes: nil,
                queueSummary: summary,
                startedAt: prepStart,
                bytesPerSecond: 0
            ))
            let resolved: (url: URL, filename: String)?
            if let prefetchedPhotoTask {
                resolved = await prefetchedPhotoTask.value
            } else {
                resolved = await PickedMediaFile.resolve(item: item, index: index)
            }
            guard let resolved else {
                if totalSources == 1 {
                    throw FTPError.fileAccessFailed("Impossible de lire le média sélectionné.")
                }
                return nil
            }
            if token.isCancelled {
                try? FileManager.default.removeItem(at: resolved.url)
                throw FTPError.transferCancelled
            }
            localURL = resolved.url
            displayName = resolved.filename
            securityScoped = false
            deleteAfter = true
        }

        let accessed = securityScoped ? localURL.startAccessingSecurityScopedResource() : false
        defer {
            if accessed { localURL.stopAccessingSecurityScopedResource() }
            if deleteAfter { try? FileManager.default.removeItem(at: localURL) }
        }

        let fileSize = (try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        let taskID = UUID()
        let start = CFAbsoluteTimeGetCurrent()
        setActiveTransferTask(FTPTransferTask(
            id: taskID,
            filename: displayName,
            direction: .upload,
            bytesTransferred: 0,
            totalBytes: fileSize,
            queueSummary: summary,
            startedAt: start,
            bytesPerSecond: 0
        ))

        let remoteDest = FTPListingParser.joinPath(destFolder, displayName)
        let progressHandler = makeProgressHandler(taskID: taskID, startedAt: start)
        try await withIdleReconnectRetry {
            try await ftpClient.uploadFile(
                localURL: localURL,
                remotePath: remoteDest,
                totalBytes: fileSize,
                cancellationToken: token,
                onProgress: progressHandler
            )
        }
        return displayName
    }

    func handleScenePhase(_ phase: ScenePhase) {
        liveActivityManager.handleScenePhaseChanged(phase)
    }

    func refreshLiveActivityStatus() {
        liveActivityDiagnostic = liveActivityManager.currentDiagnostic()
    }

    func testLockScreenLiveActivity() {
        liveActivityManager.runLockScreenSelfTest()
        let diag = liveActivityManager.currentDiagnostic()
        liveActivityDiagnostic = diag
        widgetCenterStore?.recordActivity(
            title: "Test Activité en direct",
            subtitle: diag.statusTitle,
            category: .liveActivityTest,
            status: diag.isHealthy ? .info : .failed
        )
        if diag.level == .active {
            statusNotice = "Test Live Activity lancé : verrouille ton iPhone pour vérifier."
        } else if !diag.isHealthy {
            errorMessage = diag.detailMessage
        }
    }

    private func setActiveTransferTask(_ task: FTPTransferTask?) {
        if task == nil || transferState.task?.id != task?.id {
            transferEstimator.reset(startedAt: task?.startedAt ?? CFAbsoluteTimeGetCurrent())
        }
        transferState.task = task
        liveActivityManager.handleTaskChanged(
            task: task,
            serverLabel: explorerHostLabel,
            isBatchSession: isInBatchUpload
        )
        syncWidgetSnapshot()
        let isActive = (task != nil)
        if hasActiveTransfer != isActive {
            hasActiveTransfer = isActive
        }
        UIApplication.shared.isIdleTimerDisabled = isActive
        if isActive {
            if backgroundTaskID == .invalid {
                backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "OUT.FTPTransfer") { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.backgroundTaskID != .invalid else { return }
                        UIApplication.shared.endBackgroundTask(self.backgroundTaskID)
                        self.backgroundTaskID = .invalid
                    }
                }
            }
        } else if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }

    private func makeProgressHandler(taskID: UUID, startedAt: CFAbsoluteTime) -> @Sendable (Int64, Int64?) -> Void {
        { [weak self] transferred, total in
            Task { @MainActor [weak self] in
                guard let self, self.transferState.task?.id == taskID else { return }
                let now = CFAbsoluteTimeGetCurrent()
                if transferred == 0 {
                    self.transferEstimator.reset(startedAt: now)
                    return
                }
                let effectiveTotal = total ?? self.transferState.task?.totalBytes
                let estimate = self.transferEstimator.update(
                    transferred: transferred,
                    totalBytes: effectiveTotal,
                    now: now
                )

                self.transferState.task?.bytesTransferred = transferred
                self.transferState.task?.bytesPerSecond = estimate.bytesPerSecond
                self.transferState.task?.estimatedRemainingSeconds = estimate.etaSeconds
                if let total {
                    self.transferState.task?.totalBytes = total
                }
                if let updated = self.transferState.task {
                    self.liveActivityManager.handleProgressUpdate(task: updated, serverLabel: self.explorerHostLabel)
                    if (now - self.lastSnapshotProgressSyncAt) >= 1.0 {
                        self.lastSnapshotProgressSyncAt = now
                        self.syncWidgetSnapshot()
                    }
                }
            }
        }
    }

    private func syncWidgetSnapshot() {
        widgetCenterStore?.syncRuntimeState(
            isFTPConnected: isConnected,
            ftpServerLabel: explorerHostLabel,
            wifiIPv4: networkSnapshot.wifiIPv4,
            isVPNActive: networkSnapshot.hasActiveVPN,
            localItems: localFilesService.items,
            localTotalBytes: localFilesService.totalBytesInFolder,
            activeTask: transferState.task
        )
    }

    func cancelActiveTransfer() {
        activeTransferToken?.cancel()
    }

    func copyCurrentPathToClipboard() {
        let normalized = FTPListingParser.normalizePath(currentPath)
        UIPasteboard.general.string = normalized
        FTPFolderHistoryStore.recordFolder(normalized)
        AppHaptics.selection()
        statusNotice = "Chemin copié : \(normalized)"
    }

    func copyItemPathToClipboard(_ item: FTPItem) {
        let normalized = FTPListingParser.normalizePath(item.fullPath)
        UIPasteboard.general.string = normalized
        if item.isDirectory {
            FTPFolderHistoryStore.recordFolder(normalized)
        }
        AppHaptics.selection()
        statusNotice = "Chemin copié : \(normalized)"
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
                directoryCache.removeValue(forKey: currentPath)
                await loadDirectory(path: currentPath, forceRefresh: true)
            } catch {
                reportError(error)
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
                directoryCache.removeValue(forKey: currentPath)
                await loadDirectory(path: currentPath, forceRefresh: true)
            } catch {
                reportError(error)
                AppHaptics.warning()
            }
        }
    }

    func deleteItem(_ item: FTPItem) {
        deleteItems([item])
    }

    func deleteItems(_ items: [FTPItem]) {
        guard isConnected, !items.isEmpty, !isDeletingRemote else { return }
        isDeletingRemote = true
        statusNotice = nil

        Task {
            defer {
                self.isDeletingRemote = false
            }

            var deletedCount = 0
            var lastDeletedName = ""
            var deletedIDs: Set<String> = []

            do {
                for item in items {
                    if Task.isCancelled { break }
                    try await withIdleReconnectRetry {
                        try await ftpClient.deleteItem(item)
                    }
                    deletedCount += 1
                    lastDeletedName = item.name
                    deletedIDs.insert(item.id)

                    let normalizedItemPath = FTPListingParser.normalizePath(item.fullPath)
                    let parentPath = FTPListingParser.parentPath(of: normalizedItemPath)
                    directoryCache.removeValue(forKey: parentPath)
                    if item.isDirectory {
                        directoryCache.removeValue(forKey: normalizedItemPath)
                        let prefix = normalizedItemPath + "/"
                        for key in directoryCache.keys where key.hasPrefix(prefix) {
                            directoryCache.removeValue(forKey: key)
                        }
                    }
                }

                if !deletedIDs.isEmpty {
                    recursiveSearchResults.removeAll { deletedIDs.contains($0.id) }
                    selectedItemIDs.subtract(deletedIDs)
                }

                isSelectionMode = false
                selectedItemIDs.removeAll()
                statusNotice = deletedCount == 1
                    ? "Supprimé : \(lastDeletedName)"
                    : "\(deletedCount) éléments supprimés sur FTP"
                AppHaptics.soft()
                directoryCache.removeValue(forKey: currentPath)
                await loadDirectory(path: currentPath, forceRefresh: true)
            } catch {
                if !deletedIDs.isEmpty {
                    recursiveSearchResults.removeAll { deletedIDs.contains($0.id) }
                    selectedItemIDs.subtract(deletedIDs)
                    directoryCache.removeValue(forKey: currentPath)
                    await loadDirectory(path: currentPath, forceRefresh: true)
                }
                reportError(error)
                AppHaptics.warning()
            }
        }
    }

    private func previewCacheKey(for item: FTPItem) -> String {
        "\(item.fullPath)|\(item.size ?? -1)|\(item.modifiedDate?.timeIntervalSince1970 ?? 0)"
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
                    self.reportError(error)
                }
            }
        }
    }

    private func reportError(_ error: Error) {
        let message = error.localizedDescription
        appendLog(.err, message)
        errorMessage = message
    }

    private func appendLog(_ direction: FTPLogEntry.Direction, _ message: String) {
        logs.append(FTPLogEntry(direction: direction, message: message))
        if logs.count > 250 {
            logs.removeFirst(logs.count - 250)
        }
    }

    private func loadSavedProfiles() {
        savedProfiles = FTPProfileStore.loadSavedProfiles()
    }

    private func saveProfilesToDisk() {
        FTPProfileStore.saveProfiles(savedProfiles)
        OUTAppShortcutsProvider.updateAppShortcutParameters()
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
        if let decoded = FTPProfileStore.loadLastUsedProfile() {
            applyProfileToForm(decoded)
        }
    }

    private func persistLastUsedProfile(_ profile: FTPServerProfile) {
        FTPProfileStore.saveLastUsedProfile(profile)
    }
}
