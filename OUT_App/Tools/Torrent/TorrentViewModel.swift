import Combine
import Foundation
import SwiftUI

/// Orchestrateur principal : lecture .torrent / magnet / listes, fusion multi-versions, API catalogue Apple, débrideur et téléchargement ciblé.
@MainActor
final class TorrentViewModel: ObservableObject {

    // MARK: - État principal de l'interface

    @Published var selectedSection: TorrentToolSection = .catalog
    @Published var selectedFilter: CatalogFilterScope = .all
    @Published var searchText: String = ""

    @Published private(set) var activeManifest: TorrentSourceManifest?
    @Published private(set) var recentManifests: [TorrentSourceManifest] = []
    @Published private(set) var savedSources: [SavedTorrentSource] = []
    @Published private(set) var catalogGroups: [CatalogMediaGroup] = []
    @Published private(set) var downloadTasks: [TorrentDownloadTask] = [] {
        didSet {
            widgetCenterStore.syncTorrentDownloads(
                activeCount: downloadTasks.filter { $0.phase.isActive }.count,
                latestName: downloadTasks.first?.fileName
            )
        }
    }
    @Published private(set) var cloudTorrents: [DebridCloudTorrentSummary] = []

    @Published private(set) var isInspectingSource: Bool = false
    @Published private(set) var inspectingStatusText: String = "Détection des dossiers et fusion des versions."
    @Published private(set) var isEnrichingMetadata: Bool = false
    @Published private(set) var isLoadingCloudList: Bool = false
    @Published private(set) var statusBanner: String?
    @Published var errorMessage: String?
    @Published var activeVideoPlayerItem: OUTVideoPlayerLaunchItem?

    // MARK: - Réglages Débrideur & API Médias

    @Published var debridConfig: DebridConfiguration {
        didSet { persistDebridConfig() }
    }
    @Published var debridAccountStatus: DebridAccountStatus?
    @Published private(set) var debridKeyVersion: Int = 0

    @Published var mediaAPIConfig: MediaMetadataAPIConfig {
        didSet { persistMediaAPIConfig() }
    }
    @Published private(set) var mediaKeyVersion: Int = 0

    // MARK: - Services liés

    private let localFilesService: LocalFilesService
    private let widgetCenterStore: OUTWidgetCenterStore
    private let downloadRunner = SingleFileDownloadRunner()

    private struct PendingDownloadRequest {
        let taskID: UUID
        let entry: TorrentFileEntry
        let useDebridForJob: Bool
        let isHTTPDirect: Bool
        let forceDebridUnlock: Bool
        let manifestSnapshot: TorrentSourceManifest?
        let provider: DebridProvider
        let customBase: String
        let apiKey: String
        let destDir: URL
    }

    private var enrichmentTask: Task<Void, Never>?
    private var queueWorkerTask: Task<Void, Never>?
    private var inFlightMetadataIDs: Set<String> = []
    private var pendingMetadataQueue: [String] = []
    private var cancellables: Set<AnyCancellable> = []
    private var activeDownloadJobTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingDownloadQueue: [PendingDownloadRequest] = []
    private var activeP2PTaskIDs: Set<UUID> = []
    private var activeHTTPTaskIDs: Set<UUID> = []
    private let maxConcurrentP2PDownloads = 1
    private let maxConcurrentHTTPDownloads = 2

    private let debridConfigStorageKey = "out.torrent.debrid.config.v1"
    private let mediaConfigStorageKey = "out.torrent.media.api.config.v1"

    // MARK: - Initialisation

    init(localFilesService: LocalFilesService, widgetCenterStore: OUTWidgetCenterStore) {
        self.localFilesService = localFilesService
        self.widgetCenterStore = widgetCenterStore

        if let data = UserDefaults.standard.data(forKey: "out.torrent.debrid.config.v1"),
           let decoded = try? JSONDecoder().decode(DebridConfiguration.self, from: data) {
            self.debridConfig = decoded
        } else {
            self.debridConfig = .default
        }

        if let data = UserDefaults.standard.data(forKey: "out.torrent.media.api.config.v1"),
           let decoded = try? JSONDecoder().decode(MediaMetadataAPIConfig.self, from: data) {
            self.mediaAPIConfig = decoded
        } else {
            self.mediaAPIConfig = .default
        }

        downloadRunner.configureProgressHandler { [weak self] taskID, received, total, speed in
            Task { @MainActor [weak self] in
                self?.updateDownloadProgress(
                    taskID: taskID,
                    bytesReceived: received,
                    totalBytes: total,
                    speed: speed
                )
            }
        }

        loadSavedSourcesFromDisk()

        // Dès que l'utilisateur tape une recherche ou change de filtre, charge aussitôt les logos/jaquettes des résultats visibles.
        Publishers.CombineLatest($searchText, $selectedFilter)
            .dropFirst()
            .debounce(for: .milliseconds(160), scheduler: RunLoop.main)
            .sink { [weak self] _, _ in
                self?.scheduleVisibleFilteredEnrichment()
            }
            .store(in: &cancellables)
    }

    // MARK: - Accesseurs calculés

    var activeDebridAPIKey: String {
        TorrentKeychainStore.load(slot: .forDebrid(debridConfig.activeProvider))
    }

    var hasActiveDebridKey: Bool {
        !activeDebridAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var shouldUseDebrid: Bool {
        hasActiveDebridKey && !debridConfig.preferDirectP2P
    }

    var tmdbAPIKey: String {
        TorrentKeychainStore.load(slot: .mediaTMDB)
    }

    var rawgAPIKey: String {
        TorrentKeychainStore.load(slot: .mediaRAWG)
    }

    var steamGridDBAPIKey: String {
        TorrentKeychainStore.load(slot: .mediaSteamGridDB)
    }

    var omdbAPIKey: String {
        TorrentKeychainStore.load(slot: .mediaOMDb)
    }

    var customMediaAPIKey: String {
        TorrentKeychainStore.load(slot: .mediaCustom)
    }

    var hasConfiguredCatalogAPI: Bool {
        !tmdbAPIKey.isEmpty
            || !rawgAPIKey.isEmpty
            || !steamGridDBAPIKey.isEmpty
            || !omdbAPIKey.isEmpty
            || !mediaAPIConfig.customCatalogURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var activeDownloadCount: Int {
        downloadTasks.filter { $0.phase.isActive }.count
    }

    var filteredGroups: [CatalogMediaGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return catalogGroups.filter { group in
            switch selectedFilter {
            case .all:
                break
            case .movies:
                guard group.category == .movie else { return false }
            case .games:
                guard group.category == .game else { return false }
            case .series:
                guard group.category == .series else { return false }
            case .multiVersion:
                guard group.isMergedMultipleVersions else { return false }
            }

            guard !query.isEmpty else { return true }
            if group.displayTitle.lowercased().contains(query) { return true }
            if let metaTitle = group.metadata?.title.lowercased(), metaTitle.contains(query) { return true }
            if let platform = group.platformHint?.lowercased(), platform.contains(query) { return true }
            return group.versions.contains {
                $0.entry.name.lowercased().contains(query) || $0.versionTitle.lowercased().contains(query)
            }
        }
    }

    var featuredHeroGroup: CatalogMediaGroup? {
        let candidates = filteredGroups
        if let withBackdrop = candidates.first(where: { $0.preferredArtworkURL != nil && $0.isMergedMultipleVersions }) {
            return withBackdrop
        }
        if let withArtwork = candidates.first(where: { $0.preferredArtworkURL != nil }) {
            return withArtwork
        }
        return candidates.first
    }

    var mergedGroupCount: Int {
        catalogGroups.filter { $0.isMergedMultipleVersions }.count
    }

    // MARK: - Chargement des sources (Magnet, .torrent, URL, Liste films/jeux)

    func loadFromUserInput(_ rawText: String) async {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = TorrentToolError.emptyInput.localizedDescription
            return
        }

        errorMessage = nil
        isInspectingSource = true
        defer { isInspectingSource = false }

        do {
            let lines = trimmed
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            // Multi-lignes => liste de médias / jeux / liens
            if lines.count > 1 {
                let manifest = try TorrentBencodeParser.parseMediaList(
                    text: trimmed,
                    title: "Liste (\(lines.count) entrées)",
                    fileExtension: "txt"
                )
                applyManifest(manifest)
                return
            }

            let single = lines[0]
            let lower = single.lowercased()

            // Magnet URI ou SHA-1 Hex/Base32
            if lower.hasPrefix("magnet:?") {
                let parsed = try TorrentBencodeParser.parseMagnetURI(single)
                try await handleParsedMagnet(parsed)
                return
            }
            if let hash = TorrentBencodeParser.extractRawInfoHashIfPresent(from: single) {
                let uri = TorrentBencodeParser.buildMagnetURI(hash: hash)
                let parsed = try TorrentBencodeParser.parseMagnetURI(uri)
                try await handleParsedMagnet(parsed)
                return
            }

            // URL HTTP / HTTPS
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                try await handleRemoteURLInput(single)
                return
            }

            // Sinon nom de film/jeu simple ou liste sur 1 ligne
            let manifest = try TorrentBencodeParser.parseMediaList(text: single, title: "Sélection manuelle")
            applyManifest(manifest)
        } catch {
            errorMessage = error.localizedDescription
            AppHaptics.warning()
        }
    }

    func importFile(at url: URL) async {
        errorMessage = nil
        isInspectingSource = true
        defer { isInspectingSource = false }

        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }

        do {
            let data = try Data(contentsOf: url)
            let fileName = url.lastPathComponent
            let ext = url.pathExtension.lowercased()

            if ext == "torrent" {
                var manifest = try TorrentBencodeParser.parseTorrentFile(data: data, fileNameHint: fileName)
                if manifest.files.isEmpty {
                    throw TorrentToolError.invalidTorrentFormat("Aucun fichier détecté à l'intérieur.")
                }
                manifest = enrichManifestStatusNote(manifest)
                applyManifest(manifest)
            } else if looksLikeBencodeDictionary(data),
                      let parsedTorrent = try? TorrentBencodeParser.parseTorrentFile(data: data, fileNameHint: fileName),
                      !parsedTorrent.files.isEmpty {
                applyManifest(enrichManifestStatusNote(parsedTorrent))
            } else {
                let manifest = try TorrentBencodeParser.parseMediaList(data: data, fileName: fileName)
                applyManifest(manifest)
            }
        } catch {
            errorMessage = error.localizedDescription
            AppHaptics.warning()
        }
    }

    func availableLocalFilesForImport() -> [URL] {
        let root = localFilesService.rootDirectory
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let supported: Set<String> = ["torrent", "txt", "json", "m3u", "m3u8", "csv", "dat", "xml", "html", "htm"]
        return items.filter { url in
            supported.contains(url.pathExtension.lowercased())
        }.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
    }

    func inspectActiveSourceThroughDebrid() async {
        guard let current = activeManifest else { return }
        guard hasActiveDebridKey else {
            errorMessage = TorrentToolError.missingDebridAPIKey(debridConfig.activeProvider).localizedDescription
            return
        }
        isInspectingSource = true
        errorMessage = nil
        defer { isInspectingSource = false }

        do {
            let enriched = try await DebridService.inspectMagnetOrTorrentViaDebrid(
                magnetURI: current.magnetURI,
                rawTorrentData: current.rawTorrentData,
                titleHint: current.title,
                provider: debridConfig.activeProvider,
                customBaseURL: debridConfig.customBaseURL,
                apiKey: activeDebridAPIKey
            )
            applyManifest(enriched)
        } catch {
            errorMessage = error.localizedDescription
            AppHaptics.warning()
        }
    }

    func selectRecentManifest(_ manifest: TorrentSourceManifest) {
        applyManifest(manifest, addToRecents: false)
    }

    func loadSampleShowcase() {
        let sampleList = """
        Jeux 3DS/Mario Kart 7 (Europe) (En,Fr,De,Es,It,Nl,Pt,Ru) (Rev 1).cia | 684 Mo
        Jeux 3DS/Mario Kart 7 (USA) (Decrypted).3ds | 712 Mo
        Jeux 3DS/Mario Kart 7 (Japan).cia | 670 Mo
        Jeux Switch/The Legend of Zelda Tears of the Kingdom (Europe) (MULTI).nsp | 16.3 Go
        Jeux Switch/The Legend of Zelda Tears of the Kingdom (USA) (Update v1.2.1).xci | 16.5 Go
        Jeux 3DS/Pokemon Y (Europe) (En,Ja,Fr,De,Es,It,Ko).cia | 1.72 Go
        Jeux 3DS/Pokemon Y (USA) (Rev 1).3ds | 1.75 Go
        Films/Interstellar.2014.2160p.4K.HDR.BluRay.x265.TRUEFRENCH.mkv | 18.4 Go
        Films/Interstellar (2014) 1080p MULTI x264.mkv | 4.8 Go
        Films/Interstellar.2014.720p.VOSTFR.WEB-DL.mp4 | 1.6 Go
        Films/Dune.Part.Two.2024.2160p.WEB-DL.HDR10.MULTI.HEVC.mkv | 14.2 Go
        Films/Dune Part Two (2024) 1080p TRUEFRENCH x265.mkv | 3.4 Go
        Films/Inception.2010.1080p.BluRay.VFF.x265.mkv | 5.2 Go
        Séries/Arcane.S01E01.1080p.MULTI.WEB-DL.x265.mkv | 1.2 Go
        Séries/Arcane.S01E01.2160p.HDR.VFF.mkv | 3.8 Go
        """
        do {
            let manifest = try TorrentBencodeParser.parseMediaList(
                text: sampleList,
                title: "Catalogue Démo (Films & Jeux)",
                fileExtension: "txt"
            )
            applyManifest(manifest)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Enrichissement API Catalogue (TMDB / SteamGridDB / RAWG / OMDb / Wikipédia)

    func refreshAllCatalogMetadata(clearExistingCache: Bool = false) async {
        guard !catalogGroups.isEmpty else { return }
        enrichmentTask?.cancel()
        queueWorkerTask?.cancel()
        queueWorkerTask = nil
        inFlightMetadataIDs.removeAll()
        pendingMetadataQueue.removeAll()

        if clearExistingCache {
            await MediaMetadataService.shared.clearCache()
            for idx in catalogGroups.indices {
                catalogGroups[idx].metadata = nil
            }
        }
        startBackgroundEnrichment(for: filteredGroups.isEmpty ? catalogGroups : filteredGroups)
    }

    func ensureMetadataLoaded(for groupID: String) async {
        guard let index = catalogGroups.firstIndex(where: { $0.id == groupID }) else { return }
        if catalogGroups[index].metadata != nil { return }
        guard !inFlightMetadataIDs.contains(groupID) else { return }

        let group = catalogGroups[index]
        let manifestIDSnapshot = activeManifest?.id
        inFlightMetadataIDs.insert(groupID)
        defer { inFlightMetadataIDs.remove(groupID) }

        if let meta = await MediaMetadataService.shared.fetchMetadata(for: group, config: mediaAPIConfig),
           activeManifest?.id == manifestIDSnapshot,
           let freshIdx = catalogGroups.firstIndex(where: { $0.id == groupID }) {
            catalogGroups[freshIdx].metadata = meta
        }
    }

    /// Appelé dès qu'une carte apparaît à l'écran (scroll ou résultat de recherche) pour charger son logo/jaquette sans avoir besoin d'ouvrir la fiche.
    func enqueueMetadataIfNeeded(for groupID: String) {
        guard let group = catalogGroups.first(where: { $0.id == groupID }),
              group.metadata == nil,
              !inFlightMetadataIDs.contains(groupID) else {
            return
        }
        if let existingIdx = pendingMetadataQueue.firstIndex(of: groupID) {
            pendingMetadataQueue.remove(at: existingIdx)
        }
        pendingMetadataQueue.insert(groupID, at: 0)
        ensureQueueWorkerRunning()
    }

    private func scheduleVisibleFilteredEnrichment() {
        guard !catalogGroups.isEmpty else { return }
        let candidates = filteredGroups
            .filter { $0.metadata == nil && !inFlightMetadataIDs.contains($0.id) }
            .prefix(60)
            .map(\.id)

        guard !candidates.isEmpty else { return }
        for id in candidates.reversed() {
            if let existingIdx = pendingMetadataQueue.firstIndex(of: id) {
                pendingMetadataQueue.remove(at: existingIdx)
            }
            pendingMetadataQueue.insert(id, at: 0)
        }
        ensureQueueWorkerRunning()
    }

    // MARK: - Téléchargement ciblé (fichier seul ou dossier complet)

    func downloadSingleVersion(
        _ entry: TorrentFileEntry,
        forceDebridUnlock: Bool = false,
        targetSubfolder: String? = nil,
        switchToDownloadsTab: Bool = true
    ) {
        if downloadTasks.contains(where: {
            $0.phase.isActive && $0.sourcePath == entry.path && $0.fileName == entry.name
        }) {
            statusBanner = "Téléchargement déjà en cours : \(entry.name)"
            if switchToDownloadsTab {
                selectedSection = .downloads
            }
            return
        }

        let taskID = UUID()
        let lowerDirect = entry.directURL?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let isHTTPDirect = lowerDirect.hasPrefix("http://") || lowerDirect.hasPrefix("https://")
        let hasNoLocalTorrentMeta = activeManifest?.rawTorrentData == nil
            && activeManifest?.magnetURI == nil
            && activeManifest?.infoHash == nil
            && !lowerDirect.hasPrefix("magnet:?")
        let cloudRequiresDebrid = (entry.debridTorrentID != nil || activeManifest?.debridTorrentID != nil)
            && hasActiveDebridKey
            && hasNoLocalTorrentMeta
        let useDebridForJob = forceDebridUnlock || shouldUseDebrid || cloudRequiresDebrid

        let isQueued: Bool
        if useDebridForJob || isHTTPDirect {
            isQueued = activeHTTPTaskIDs.count >= maxConcurrentHTTPDownloads
        } else {
            isQueued = activeP2PTaskIDs.count >= maxConcurrentP2PDownloads
        }

        let initialPhase: TorrentDownloadPhase
        let initialDetail: String?
        if useDebridForJob {
            initialPhase = .preparingDebrid
            initialDetail = isQueued ? "En file d'attente (\(debridConfig.activeProvider.displayName))" : debridConfig.activeProvider.displayName
        } else if isHTTPDirect {
            initialPhase = .downloading
            initialDetail = isQueued ? "En file d'attente (HTTP)" : "Lien direct HTTP"
        } else {
            initialPhase = .searchingPeers
            initialDetail = isQueued ? "En file d'attente P2P" : "P2P direct (sans débrideur)"
        }

        let initialTask = TorrentDownloadTask(
            id: taskID,
            fileName: entry.name,
            sourcePath: entry.path,
            expectedBytes: entry.sizeBytes,
            phase: initialPhase,
            progress: 0,
            bytesReceived: 0,
            speedBytesPerSec: 0,
            usedDebrid: useDebridForJob ? debridConfig.activeProvider : nil,
            statusDetail: initialDetail,
            localFileURL: nil,
            errorMessage: nil,
            startedAt: Date()
        )
        downloadTasks.insert(initialTask, at: 0)
        if switchToDownloadsTab {
            selectedSection = .downloads
        }
        AppHaptics.medium()

        let manifestSnapshot = activeManifest
        let provider = debridConfig.activeProvider
        let customBase = debridConfig.customBaseURL
        let apiKey = activeDebridAPIKey
        let destDir = resolvedDestinationDirectory(forSubfolder: targetSubfolder)

        if entry.directURL == nil,
           manifestSnapshot?.rawTorrentData == nil,
           manifestSnapshot?.magnetURI == nil,
           manifestSnapshot?.infoHash == nil,
           entry.debridTorrentID == nil,
           manifestSnapshot?.debridTorrentID == nil {
            failTask(
                taskID,
                message: "Élément de démonstration sans lien réel : importez un fichier .torrent, un lien magnet ou une liste contenant de vraies URLs."
            )
            AppHaptics.warning()
            return
        }

        pendingDownloadQueue.append(
            PendingDownloadRequest(
                taskID: taskID,
                entry: entry,
                useDebridForJob: useDebridForJob,
                isHTTPDirect: isHTTPDirect,
                forceDebridUnlock: forceDebridUnlock,
                manifestSnapshot: manifestSnapshot,
                provider: provider,
                customBase: customBase,
                apiKey: apiKey,
                destDir: destDir
            )
        )
        processDownloadQueue()
    }

    private func processDownloadQueue() {
        var idx = 0
        while idx < pendingDownloadQueue.count {
            let req = pendingDownloadQueue[idx]
            let isHTTPJob = req.useDebridForJob || req.isHTTPDirect
            if isHTTPJob {
                if activeHTTPTaskIDs.count >= maxConcurrentHTTPDownloads {
                    idx += 1
                    continue
                }
                pendingDownloadQueue.remove(at: idx)
                activeHTTPTaskIDs.insert(req.taskID)
                launchQueuedDownload(req, isHTTPJob: true)
            } else {
                if activeP2PTaskIDs.count >= maxConcurrentP2PDownloads {
                    idx += 1
                    continue
                }
                pendingDownloadQueue.remove(at: idx)
                activeP2PTaskIDs.insert(req.taskID)
                launchQueuedDownload(req, isHTTPJob: false)
            }
        }
    }

    private func launchQueuedDownload(_ req: PendingDownloadRequest, isHTTPJob: Bool) {
        let taskID = req.taskID
        let entry = req.entry
        let job = Task { [weak self] in
            guard let self else { return }
            defer {
                self.activeDownloadJobTasks.removeValue(forKey: taskID)
                if isHTTPJob {
                    self.activeHTTPTaskIDs.remove(taskID)
                } else {
                    self.activeP2PTaskIDs.remove(taskID)
                }
                self.processDownloadQueue()
            }

            do {
                let savedURL: URL
                if isHTTPJob {
                    self.setTaskPhase(taskID, phase: req.useDebridForJob ? .preparingDebrid : .downloading)
                    let resolvedURL = try await DebridService.resolveSingleFileDirectURL(
                        entry: entry,
                        manifest: req.manifestSnapshot,
                        provider: req.provider,
                        customBaseURL: req.customBase,
                        apiKey: req.apiKey,
                        forceDebridURLUnlock: req.forceDebridUnlock,
                        onPhase: { newPhase in
                            Task { @MainActor [weak self] in
                                self?.setTaskPhase(taskID, phase: newPhase)
                            }
                        }
                    )

                    try Task.checkCancellation()
                    self.setTaskPhase(taskID, phase: .downloading)

                    let runnerFileName = (entry.name as NSString).pathExtension.isEmpty ? "" : entry.name
                    savedURL = try await self.downloadRunner.download(
                        jobID: taskID,
                        from: resolvedURL,
                        destinationDirectory: req.destDir,
                        fileName: runnerFileName
                    )
                } else {
                    // Téléchargement direct P2P BitTorrent sans aucun débrideur (uniquement les pièces du fichier choisi)
                    savedURL = try await self.downloadViaDirectP2P(
                        taskID: taskID,
                        entry: entry,
                        manifest: req.manifestSnapshot,
                        destinationDirectory: req.destDir
                    )
                }

                self.completeTask(taskID, savedURL: savedURL)
                self.localFilesService.refresh()
                self.widgetCenterStore.recordActivity(
                    title: "Téléchargement terminé",
                    subtitle: savedURL.lastPathComponent,
                    detail: entry.parsed.versionHeadline,
                    category: .transferDownload,
                    status: .completed
                )
                AppHaptics.success()
            } catch is CancellationError {
                self.markTaskCancelled(taskID)
            } catch {
                if (error as? URLError)?.code == .cancelled || Task.isCancelled {
                    self.markTaskCancelled(taskID)
                } else {
                    self.failTask(taskID, message: error.localizedDescription)
                    self.widgetCenterStore.recordActivity(
                        title: "Échec téléchargement",
                        subtitle: entry.name,
                        detail: error.localizedDescription,
                        category: .transferDownload,
                        status: .failed
                    )
                    AppHaptics.warning()
                }
            }
        }

        activeDownloadJobTasks[taskID] = job
    }

    private func downloadViaDirectP2P(
        taskID: UUID,
        entry: TorrentFileEntry,
        manifest: TorrentSourceManifest?,
        destinationDirectory: URL
    ) async throws -> URL {
        var torrentData = manifest?.rawTorrentData
        var extraTrackers = manifest?.trackers ?? []

        // Si l'entrée provient d'un magnet sans fichier .torrent complet, on résout d'abord ses métadonnées en P2P
        if torrentData == nil {
            let magnetCandidate: String?
            if let entryDirect = entry.directURL, entryDirect.lowercased().hasPrefix("magnet:?") {
                magnetCandidate = entryDirect
            } else {
                magnetCandidate = manifest?.magnetURI
            }

            if let magStr = magnetCandidate,
               let parsed = try? TorrentBencodeParser.parseMagnetURI(magStr) {
                extraTrackers.append(contentsOf: parsed.trackers)
                setTaskPhase(taskID, phase: .fetchingMetadata, detail: "Extraction métadonnées BEP 9...")
                if let cached = try? await DebridService.fetchPublicCachedTorrentFallback(hash: parsed.infoHash) {
                    torrentData = cached
                } else {
                    let fetchedManifest = try await DirectTorrentEngine.fetchMagnetMetadata(
                        infoHashHex: parsed.infoHash,
                        trackers: extraTrackers,
                        displayName: parsed.displayName ?? entry.name,
                        onStatus: { statusMsg in
                            Task { @MainActor [weak self] in
                                self?.setTaskDetail(taskID, detail: statusMsg)
                            }
                        }
                    )
                    torrentData = fetchedManifest.rawTorrentData
                }
            } else if let hash = manifest?.infoHash {
                setTaskPhase(taskID, phase: .fetchingMetadata, detail: "Extraction métadonnées BEP 9...")
                let fetchedManifest = try await DirectTorrentEngine.fetchMagnetMetadata(
                    infoHashHex: hash,
                    trackers: extraTrackers,
                    displayName: entry.name,
                    onStatus: { statusMsg in
                        Task { @MainActor [weak self] in
                            self?.setTaskDetail(taskID, detail: statusMsg)
                        }
                    }
                )
                torrentData = fetchedManifest.rawTorrentData
            }
        }

        guard let finalTorrentData = torrentData else {
            throw TorrentToolError.invalidTorrentFormat("Données torrent introuvables pour le téléchargement direct.")
        }

        var targetIndex = entry.fileIndex
        var targetPath = entry.path
        var targetSize = entry.sizeBytes
        var outputName = entry.name

        if ((outputName as NSString).pathExtension.isEmpty || targetSize <= 0),
           let layout = try? TorrentBencodeParser.parseBitTorrentLayout(from: finalTorrentData) {
            let junkExts: Set<String> = ["nfo", "txt", "jpg", "jpeg", "png", "url", "srt", "sub", "idx"]
            let substantive = layout.files.filter {
                !junkExts.contains((($0.path as NSString).pathExtension).lowercased())
            }
            if let chosen = (substantive.isEmpty ? layout.files : substantive).max(by: { $0.length < $1.length }) {
                let leafName = (chosen.path as NSString).lastPathComponent
                if !leafName.isEmpty {
                    outputName = leafName
                }
                targetPath = chosen.path
                targetIndex = chosen.fileIndex
                targetSize = chosen.length
                if let idx = downloadTasks.firstIndex(where: { $0.id == taskID }) {
                    let old = downloadTasks[idx]
                    downloadTasks[idx] = TorrentDownloadTask(
                        id: old.id,
                        fileName: outputName,
                        sourcePath: targetPath,
                        expectedBytes: targetSize,
                        phase: old.phase,
                        progress: old.progress,
                        bytesReceived: old.bytesReceived,
                        speedBytesPerSec: old.speedBytesPerSec,
                        usedDebrid: old.usedDebrid,
                        statusDetail: old.statusDetail,
                        localFileURL: old.localFileURL,
                        errorMessage: old.errorMessage,
                        startedAt: old.startedAt
                    )
                }
            }
        }

        try Task.checkCancellation()
        setTaskPhase(taskID, phase: .searchingPeers, detail: "Connexion aux pairs P2P...")

        return try await DirectTorrentEngine.downloadSingleFile(
            torrentData: finalTorrentData,
            extraTrackers: extraTrackers,
            targetFileIndex: targetIndex,
            targetPath: targetPath,
            targetSizeBytes: targetSize,
            destinationDirectory: destinationDirectory,
            outputFileName: outputName,
            onStatus: { statusMsg in
                Task { @MainActor [weak self] in
                    self?.setTaskDetail(taskID, detail: statusMsg)
                }
            },
            onProgress: { received, total, speed, activePeers in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.setTaskPhase(
                        taskID,
                        phase: .downloading,
                        detail: activePeers > 0 ? "P2P direct · \(activePeers) pair(s)" : "P2P direct · attente pairs..."
                    )
                    self.updateDownloadProgress(
                        taskID: taskID,
                        bytesReceived: received,
                        totalBytes: total,
                        speed: speed
                    )
                }
            }
        )
    }

    func unrestrictAndDownloadStandaloneURL(_ rawURL: String) async {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Collez un lien à débrider."
            return
        }
        guard hasActiveDebridKey else {
            errorMessage = TorrentToolError.missingDebridAPIKey(debridConfig.activeProvider).localizedDescription
            return
        }

        let name = URL(string: trimmed)?.lastPathComponent.removingPercentEncoding ?? "fichier_debride"
        let entry = TorrentBencodeParser.makeEntry(
            idPrefix: "unrestrict",
            index: 1,
            path: name.isEmpty ? "fichier_debride" : name,
            sizeBytes: 0,
            directURL: trimmed,
            explicitCategory: nil
        )
        downloadSingleVersion(entry, forceDebridUnlock: true)
    }

    func isVideoFile(_ entry: TorrentFileEntry) -> Bool {
        OUTVideoFormatSupport.isVideoExtension(entry.fileExtension)
    }

    func hasPlayableOrDownloadableSource(_ entry: TorrentFileEntry) -> Bool {
        if findExistingLocalFileURL(for: entry) != nil { return true }
        if let direct = entry.directURL?.trimmingCharacters(in: .whitespacesAndNewlines), !direct.isEmpty {
            let lower = direct.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("magnet:?") {
                return true
            }
        }
        if entry.debridTorrentID != nil { return true }
        guard let manifest = activeManifest else { return false }
        return manifest.rawTorrentData != nil
            || manifest.magnetURI != nil
            || manifest.infoHash != nil
            || manifest.debridTorrentID != nil
    }

    private func findExistingLocalFileURL(for entry: TorrentFileEntry) -> URL? {
        if let done = downloadTasks.first(where: {
            $0.phase == .completed
                && ($0.sourcePath == entry.path || $0.fileName == entry.name)
                && ($0.localFileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
        }) {
            return done.localFileURL
        }
        return nil
    }

    func watchVideo(_ entry: TorrentFileEntry, titleOverride: String? = nil, forceDebridUnlock: Bool = false) {
        let displayTitle = titleOverride ?? (entry.parsed.normalizedTitle.isEmpty ? entry.name : entry.parsed.normalizedTitle)

        if let localURL = findExistingLocalFileURL(for: entry) {
            activeVideoPlayerItem = OUTVideoPlayerLaunchItem(
                title: displayTitle,
                fileName: localURL.lastPathComponent,
                fileSizeBytes: entry.sizeBytes,
                source: .direct(url: localURL, isLocalFile: true, sourceLabel: "Fichier local")
            )
            AppHaptics.medium()
            return
        }

        guard hasPlayableOrDownloadableSource(entry) else {
            errorMessage = "Élément sans lien ni source torrent (catalogue d'exemple ou liste sans URL). Importez un fichier .torrent, un lien magnet ou une URL vidéo."
            AppHaptics.warning()
            return
        }

        let trimmedDirect = entry.directURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lowerDirect = trimmedDirect.lowercased()
        let isHTTPDirect = lowerDirect.hasPrefix("http://") || lowerDirect.hasPrefix("https://")
        let isTorrentMetadataURL = URL(string: trimmedDirect)?.pathExtension.lowercased() == "torrent"
        let hasNoLocalTorrentMeta = activeManifest?.rawTorrentData == nil
            && activeManifest?.magnetURI == nil
            && activeManifest?.infoHash == nil
            && !lowerDirect.hasPrefix("magnet:?")
        let cloudRequiresDebrid = (entry.debridTorrentID != nil || activeManifest?.debridTorrentID != nil)
            && hasActiveDebridKey
            && hasNoLocalTorrentMeta
        let useDebridForStream = forceDebridUnlock || shouldUseDebrid || cloudRequiresDebrid

        if useDebridForStream {
            activeVideoPlayerItem = OUTVideoPlayerLaunchItem(
                title: displayTitle,
                fileName: entry.name,
                fileSizeBytes: entry.sizeBytes,
                source: .debridResolve(
                    entry: entry,
                    manifest: activeManifest,
                    provider: debridConfig.activeProvider,
                    customBaseURL: debridConfig.customBaseURL,
                    apiKey: activeDebridAPIKey,
                    forceUnlock: forceDebridUnlock
                )
            )
        } else if isHTTPDirect && !isTorrentMetadataURL, let url = URL(string: trimmedDirect) {
            activeVideoPlayerItem = OUTVideoPlayerLaunchItem(
                title: displayTitle,
                fileName: entry.name,
                fileSizeBytes: entry.sizeBytes,
                source: .direct(url: url, isLocalFile: false, sourceLabel: "Streaming direct")
            )
        } else {
            activeVideoPlayerItem = OUTVideoPlayerLaunchItem(
                title: displayTitle,
                fileName: entry.name,
                fileSizeBytes: entry.sizeBytes,
                source: .p2pTorrent(entry: entry, manifest: activeManifest)
            )
        }
        AppHaptics.medium()
    }

    func watchDownloadedVideo(_ task: TorrentDownloadTask) {
        guard let url = task.localFileURL else { return }
        activeVideoPlayerItem = OUTVideoPlayerLaunchItem(
            title: task.fileName,
            fileName: url.lastPathComponent,
            fileSizeBytes: task.expectedBytes,
            source: .direct(url: url, isLocalFile: true, sourceLabel: "Fichier local")
        )
        AppHaptics.medium()
    }

    func watchStandaloneVideoURL(_ rawURL: String) {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
            errorMessage = "Lien vidéo invalide."
            return
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("magnet:?") {
            Task {
                await loadFromUserInput(trimmed)
                if let firstVideo = activeManifest?.files.first(where: { isVideoFile($0) }) {
                    watchVideo(firstVideo)
                }
            }
            return
        }

        let name = url.lastPathComponent.removingPercentEncoding ?? "video"
        let cleanName = name.isEmpty ? "video" : name
        if shouldUseDebrid && hasActiveDebridKey {
            let entry = TorrentBencodeParser.makeEntry(
                idPrefix: "stream",
                index: 1,
                path: cleanName,
                sizeBytes: 0,
                directURL: trimmed,
                explicitCategory: .movie
            )
            watchVideo(entry, titleOverride: cleanName, forceDebridUnlock: true)
        } else {
            activeVideoPlayerItem = OUTVideoPlayerLaunchItem(
                title: cleanName,
                fileName: cleanName,
                fileSizeBytes: 0,
                source: .direct(url: url, isLocalFile: false, sourceLabel: "Streaming direct")
            )
        }
        AppHaptics.medium()
    }

    func downloadFolder(_ node: TorrentFolderNode, destinationFolderName: String? = nil) {
        let rootName = sanitizeFolderComponent(destinationFolderName ?? node.name)
        let collected = collectEntriesWithFolders(from: node, relativeFolder: rootName.isEmpty ? "Dossier" : rootName)
        guard !collected.isEmpty else {
            errorMessage = "Ce dossier ne contient aucun fichier téléchargeable."
            return
        }
        let nonJunk = collected.filter { !$0.entry.isJunkOrAuxiliary }
        let itemsToDownload = nonJunk.isEmpty ? collected : nonJunk

        for (index, pair) in itemsToDownload.enumerated() {
            downloadSingleVersion(
                pair.entry,
                targetSubfolder: pair.subfolder,
                switchToDownloadsTab: index == 0
            )
        }
        statusBanner = "\(itemsToDownload.count) fichier(s) du dossier « \(node.name) » mis en file d'attente"
    }

    func cancelDownload(_ taskID: UUID) {
        pendingDownloadQueue.removeAll { $0.taskID == taskID }
        activeDownloadJobTasks[taskID]?.cancel()
        downloadRunner.cancel(jobID: taskID)
        activeP2PTaskIDs.remove(taskID)
        activeHTTPTaskIDs.remove(taskID)
        markTaskCancelled(taskID)
        processDownloadQueue()
    }

    func deleteDownloadTask(_ taskID: UUID, deleteLocalFile: Bool = false) {
        pendingDownloadQueue.removeAll { $0.taskID == taskID }
        if let task = downloadTasks.first(where: { $0.id == taskID }) {
            if task.phase.isActive {
                activeDownloadJobTasks[taskID]?.cancel()
                downloadRunner.cancel(jobID: taskID)
                activeDownloadJobTasks.removeValue(forKey: taskID)
                activeP2PTaskIDs.remove(taskID)
                activeHTTPTaskIDs.remove(taskID)
                processDownloadQueue()
            }
            if deleteLocalFile, let url = task.localFileURL {
                try? FileManager.default.removeItem(at: url)
                localFilesService.refresh()
            }
        }
        downloadTasks.removeAll { $0.id == taskID }
        AppHaptics.light()
    }

    func clearFinishedDownloads() {
        downloadTasks.removeAll { !$0.phase.isActive }
    }

    // MARK: - Dossiers & Sources enregistrés (Sauvegarde / Suppression)

    var savedFolderNames: [String] {
        let names = Set(savedSources.map { cleanFolderName($0.folderName) })
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func savedSources(inFolder folderName: String) -> [SavedTorrentSource] {
        let target = cleanFolderName(folderName)
        return savedSources
            .filter { cleanFolderName($0.folderName) == target }
            .sorted { $0.savedAt > $1.savedAt }
    }

    func saveCurrentManifest(folderName: String, customTitle: String? = nil) {
        guard let manifest = activeManifest else { return }
        let folder = cleanFolderName(folderName)
        let cleanedTitle = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = (cleanedTitle?.isEmpty == false) ? cleanedTitle! : manifest.title
        persistManifestAsSavedSource(manifest, folderName: folder, title: finalTitle)
    }

    func saveFolderSubmanifest(_ node: TorrentFolderNode, intoFolder targetFolderName: String, customTitle: String? = nil) {
        let pairs = collectEntriesWithFolders(from: node, relativeFolder: node.name)
        let files = pairs.map(\.entry)
        guard !files.isEmpty else {
            errorMessage = "Ce dossier est vide."
            return
        }
        let parent = activeManifest
        let tree = TorrentBencodeParser.buildFolderTree(from: files)
        let folder = cleanFolderName(targetFolderName)
        let cleanedTitle = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = (cleanedTitle?.isEmpty == false) ? cleanedTitle! : node.name

        let subManifest = TorrentSourceManifest(
            id: UUID(),
            title: finalTitle,
            kind: parent?.kind ?? .mediaListFile,
            infoHash: parent?.infoHash,
            magnetURI: parent?.magnetURI,
            rawTorrentData: parent?.rawTorrentData,
            trackers: parent?.trackers ?? [],
            files: files,
            rootFolders: tree.folders,
            rootFiles: tree.rootFiles,
            totalBytes: files.reduce(0) { $0 + max(0, $1.sizeBytes) },
            debridProvider: parent?.debridProvider,
            debridTorrentID: parent?.debridTorrentID,
            debridStatus: parent?.debridStatus,
            createdAt: Date(),
            notes: "Dossier enregistré : \(node.name) (\(files.count) fichier(s))"
        )
        persistManifestAsSavedSource(subManifest, folderName: folder, title: finalTitle)
    }

    func openSavedSource(_ source: SavedTorrentSource) async {
        errorMessage = nil
        if let payloadFile = source.storedPayloadFileName {
            let fileURL = savedSourcesDirectoryURL.appendingPathComponent(payloadFile)
            if let data = try? Data(contentsOf: fileURL) {
                if payloadFile.lowercased().hasSuffix(".json"),
                   let payload = try? JSONDecoder().decode(SavedManifestPayload.self, from: data) {
                    var rawTorrent: Data?
                    if let rawName = payload.rawTorrentFileName {
                        rawTorrent = try? Data(contentsOf: savedSourcesDirectoryURL.appendingPathComponent(rawName))
                    }
                    let tree = TorrentBencodeParser.buildFolderTree(from: payload.files)
                    let restored = TorrentSourceManifest(
                        id: payload.id,
                        title: source.title,
                        kind: payload.kind,
                        infoHash: payload.infoHash,
                        magnetURI: payload.magnetURI,
                        rawTorrentData: rawTorrent,
                        trackers: payload.trackers,
                        files: payload.files,
                        rootFolders: tree.folders,
                        rootFiles: tree.rootFiles,
                        totalBytes: payload.totalBytes,
                        debridProvider: payload.debridProvider,
                        debridTorrentID: payload.debridTorrentID,
                        debridStatus: payload.debridStatus,
                        createdAt: payload.createdAt,
                        notes: payload.notes
                    )
                    applyManifest(restored)
                    return
                } else if payloadFile.lowercased().hasSuffix(".torrent"),
                          let manifest = try? TorrentBencodeParser.parseTorrentFile(data: data, fileNameHint: source.title) {
                    applyManifest(enrichManifestStatusNote(manifest))
                    return
                }
            }
        }

        if let magnet = source.magnetURI, !magnet.isEmpty {
            await loadFromUserInput(magnet)
        } else {
            errorMessage = "Impossible de rouvrir cette source enregistrée (données manquantes)."
            AppHaptics.warning()
        }
    }

    func renameSavedSource(_ id: UUID, newTitle: String, newFolder: String) {
        guard let idx = savedSources.firstIndex(where: { $0.id == id }) else { return }
        let cleanedTitle = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedTitle.isEmpty {
            savedSources[idx].title = cleanedTitle
        }
        savedSources[idx].folderName = cleanFolderName(newFolder)
        persistSavedSourcesIndex()
        AppHaptics.success()
    }

    func renameSavedFolder(from oldName: String, to newName: String) {
        let oldClean = cleanFolderName(oldName)
        let newClean = cleanFolderName(newName)
        guard oldClean != newClean else { return }
        for idx in savedSources.indices where cleanFolderName(savedSources[idx].folderName) == oldClean {
            savedSources[idx].folderName = newClean
        }
        persistSavedSourcesIndex()
        AppHaptics.success()
    }

    func deleteSavedSource(_ id: UUID) {
        if let idx = savedSources.firstIndex(where: { $0.id == id }) {
            let source = savedSources[idx]
            removeSavedPayloadFiles(for: source)
            savedSources.remove(at: idx)
            persistSavedSourcesIndex()
            AppHaptics.light()
        }
    }

    func deleteSavedFolder(named folderName: String) {
        let target = cleanFolderName(folderName)
        let toRemove = savedSources.filter { cleanFolderName($0.folderName) == target }
        for item in toRemove {
            removeSavedPayloadFiles(for: item)
        }
        savedSources.removeAll { cleanFolderName($0.folderName) == target }
        persistSavedSourcesIndex()
        AppHaptics.light()
    }

    func deleteRecentManifest(_ id: UUID) {
        recentManifests.removeAll { $0.id == id }
        AppHaptics.light()
    }

    func clearActiveManifest() {
        queueWorkerTask?.cancel()
        queueWorkerTask = nil
        enrichmentTask?.cancel()
        inFlightMetadataIDs.removeAll()
        pendingMetadataQueue.removeAll()
        activeManifest = nil
        catalogGroups = []
        statusBanner = nil
        searchText = ""
    }

    func removeEntryFromActiveManifest(_ entryID: String) {
        guard let manifest = activeManifest else { return }
        let remaining = manifest.files.filter { $0.id != entryID }
        rebuildActiveManifest(base: manifest, remainingFiles: remaining)
    }

    func removeFolderFromActiveManifest(_ folderFullPath: String) {
        guard let manifest = activeManifest else { return }
        let prefix = folderFullPath.hasSuffix("/") ? folderFullPath : folderFullPath + "/"
        let remaining = manifest.files.filter { file in
            file.folderPath != folderFullPath && !file.path.hasPrefix(prefix)
        }
        rebuildActiveManifest(base: manifest, remainingFiles: remaining)
    }

    // MARK: - Débrideur Cloud & Clés API

    func refreshDebridCloudTorrents() async {
        guard hasActiveDebridKey else {
            cloudTorrents = []
            return
        }
        isLoadingCloudList = true
        defer { isLoadingCloudList = false }

        do {
            cloudTorrents = try await DebridService.listUserTorrents(
                provider: debridConfig.activeProvider,
                customBaseURL: debridConfig.customBaseURL,
                apiKey: activeDebridAPIKey
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func openCloudTorrent(_ summary: DebridCloudTorrentSummary) async {
        isInspectingSource = true
        errorMessage = nil
        defer { isInspectingSource = false }

        do {
            let manifest = try await DebridService.openCloudTorrent(
                id: summary.id,
                fallbackName: summary.name,
                provider: summary.provider,
                customBaseURL: debridConfig.customBaseURL,
                apiKey: activeDebridAPIKey
            )
            applyManifest(manifest)
        } catch {
            errorMessage = error.localizedDescription
            AppHaptics.warning()
        }
    }

    func saveDebridKey(_ key: String, for provider: DebridProvider) {
        TorrentKeychainStore.save(key, slot: .forDebrid(provider))
        debridKeyVersion += 1
    }

    func testActiveDebridAccount() async -> DebridAccountStatus? {
        do {
            let status = try await DebridService.testAccount(
                provider: debridConfig.activeProvider,
                customBaseURL: debridConfig.customBaseURL,
                apiKey: activeDebridAPIKey
            )
            debridAccountStatus = status
            AppHaptics.success()
            return status
        } catch {
            errorMessage = error.localizedDescription
            debridAccountStatus = nil
            AppHaptics.warning()
            return nil
        }
    }

    func saveMediaAPIKeys(tmdb: String, rawg: String, steamGridDB: String, omdb: String, customKey: String) {
        TorrentKeychainStore.save(tmdb, slot: .mediaTMDB)
        TorrentKeychainStore.save(rawg, slot: .mediaRAWG)
        TorrentKeychainStore.save(steamGridDB, slot: .mediaSteamGridDB)
        TorrentKeychainStore.save(omdb, slot: .mediaOMDb)
        TorrentKeychainStore.save(customKey, slot: .mediaCustom)
        mediaKeyVersion += 1
    }

    // MARK: - Helpers internes

    private func handleParsedMagnet(_ parsed: TorrentBencodeParser.ParsedMagnet) async throws {
        if shouldUseDebrid {
            inspectingStatusText = "Ouverture du magnet via \(debridConfig.activeProvider.displayName)..."
            let manifest = try await DebridService.inspectMagnetOrTorrentViaDebrid(
                magnetURI: parsed.normalizedURI,
                rawTorrentData: nil,
                titleHint: parsed.displayName,
                provider: debridConfig.activeProvider,
                customBaseURL: debridConfig.customBaseURL,
                apiKey: activeDebridAPIKey
            )
            applyManifest(manifest)
            return
        }

        // Sans débrideur (ou P2P direct actif) : cache rapide .torrent puis résolution P2P BEP 9 native
        inspectingStatusText = "Recherche des métadonnées du magnet..."
        if let cachedData = try? await DebridService.fetchPublicCachedTorrentFallback(hash: parsed.infoHash),
           let cachedManifest = try? TorrentBencodeParser.parseTorrentFile(
               data: cachedData,
               fileNameHint: parsed.displayName
           ) {
            var mergedTrackers = cachedManifest.trackers
            for tr in parsed.trackers where !mergedTrackers.contains(tr) {
                mergedTrackers.append(tr)
            }
            let manifest = TorrentSourceManifest(
                id: cachedManifest.id,
                title: cachedManifest.title,
                kind: .magnet,
                infoHash: cachedManifest.infoHash,
                magnetURI: TorrentBencodeParser.buildMagnetURI(
                    hash: parsed.infoHash,
                    displayName: cachedManifest.title,
                    trackers: mergedTrackers
                ),
                rawTorrentData: cachedData,
                trackers: mergedTrackers,
                files: cachedManifest.files,
                rootFolders: cachedManifest.rootFolders,
                rootFiles: cachedManifest.rootFiles,
                totalBytes: cachedManifest.totalBytes,
                debridProvider: cachedManifest.debridProvider,
                debridTorrentID: cachedManifest.debridTorrentID,
                debridStatus: cachedManifest.debridStatus,
                createdAt: cachedManifest.createdAt,
                notes: cachedManifest.notes
            )
            applyManifest(manifest)
            return
        }

        if let p2pManifest = try? await DirectTorrentEngine.fetchMagnetMetadata(
            infoHashHex: parsed.infoHash,
            trackers: parsed.trackers,
            displayName: parsed.displayName,
            onStatus: { msg in
                Task { @MainActor [weak self] in
                    self?.inspectingStatusText = msg
                }
            }
        ) {
            applyManifest(p2pManifest)
            return
        }

        // Si aucun pair n'était joignable dans les 15s, garde le magnet prêt pour téléchargement ou réessai ultérieur
        let fallbackName = parsed.displayName ?? "Magnet \(String(parsed.infoHash.prefix(8)))"
        let singleEntry = TorrentBencodeParser.makeEntry(
            idPrefix: "mag",
            index: 1,
            path: fallbackName,
            sizeBytes: parsed.exactLength ?? 0,
            directURL: parsed.normalizedURI,
            explicitCategory: nil
        )
        let manifest = TorrentSourceManifest(
            id: UUID(),
            title: fallbackName,
            kind: .magnet,
            infoHash: parsed.infoHash,
            magnetURI: parsed.normalizedURI,
            rawTorrentData: nil,
            trackers: parsed.trackers,
            files: [singleEntry],
            rootFolders: [],
            rootFiles: [singleEntry],
            totalBytes: parsed.exactLength ?? 0,
            debridProvider: nil,
            debridTorrentID: nil,
            debridStatus: "Prêt en P2P direct (tapez Télécharger pour relancer la recherche de pairs)",
            createdAt: Date(),
            notes: "InfoHash : \(parsed.infoHash)"
        )
        applyManifest(manifest)
    }

    private func handleRemoteURLInput(_ rawURL: String) async throws {
        guard let url = URL(string: rawURL) else {
            throw TorrentToolError.networkFailure("URL mal formée.")
        }
        let lowerPath = url.path.lowercased()

        // Si le lien semble pointer vers un fichier direct volumineux ou un hébergeur connu sans être une liste/torrent
        let listOrTorrentExts = ["torrent", "txt", "json", "csv", "m3u", "m3u8", "dat", "xml"]
        let isExplicitSourceExt = listOrTorrentExts.contains(url.pathExtension.lowercased())
        let host = (url.host ?? "").lowercased()
        let knownHosterDomains = [
            "1fichier.", "rapidgator.", "rg.to", "mega.nz", "mediafire.", "gofile.",
            "pixeldrain.", "real-debrid.", "alldebrid.", "turbobit.", "ddownload.",
            "nitroflare.", "katfile.", "workupload.", "vikingfile.", "buzzheavier.",
            "krakenfiles.", "modsfire.", "uploadhaven.", "usersdrive.", "bunkr.", "qiwi.gg"
        ]
        if !isExplicitSourceExt && knownHosterDomains.contains(where: { host.contains($0) }) {
            let name = url.lastPathComponent.removingPercentEncoding ?? "Lien hébergeur"
            let entry = TorrentBencodeParser.makeEntry(
                idPrefix: "link",
                index: 1,
                path: (name.isEmpty || name == "/") ? host : name,
                sizeBytes: 0,
                directURL: rawURL,
                explicitCategory: nil
            )
            let manifest = TorrentSourceManifest(
                id: UUID(),
                title: entry.parsed.normalizedTitle,
                kind: .directLinks,
                infoHash: nil,
                magnetURI: nil,
                rawTorrentData: nil,
                trackers: [],
                files: [entry],
                rootFolders: [],
                rootFiles: [entry],
                totalBytes: 0,
                debridProvider: nil,
                debridTorrentID: nil,
                debridStatus: "Lien prêt à débrider",
                createdAt: Date(),
                notes: rawURL
            )
            applyManifest(manifest)
            return
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")

        if !isExplicitSourceExt && !lowerPath.hasSuffix("/") {
            var head = URLRequest(url: url)
            head.httpMethod = "HEAD"
            head.timeoutInterval = 10
            if let (_, resp) = try? await URLSession.shared.data(for: head),
               let http = resp as? HTTPURLResponse {
                let mime = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                let length = http.expectedContentLength
                let isDownloadableBinary = length > 5_000_000
                    || mime.contains("video/")
                    || mime.contains("application/octet-stream")
                if isDownloadableBinary && !mime.contains("bittorrent") && !mime.contains("text/") && !mime.contains("json") {
                    let name = url.lastPathComponent.removingPercentEncoding ?? "Fichier"
                    let entry = TorrentBencodeParser.makeEntry(
                        idPrefix: "direct",
                        index: 1,
                        path: name,
                        sizeBytes: max(0, length),
                        directURL: rawURL,
                        explicitCategory: nil
                    )
                    let manifest = TorrentSourceManifest(
                        id: UUID(),
                        title: name,
                        kind: .directLinks,
                        infoHash: nil,
                        magnetURI: nil,
                        rawTorrentData: nil,
                        trackers: [],
                        files: [entry],
                        rootFolders: [],
                        rootFiles: [entry],
                        totalBytes: max(0, length),
                        debridProvider: nil,
                        debridTorrentID: nil,
                        debridStatus: "Lien prêt à télécharger",
                        createdAt: Date(),
                        notes: rawURL
                    )
                    applyManifest(manifest)
                    return
                }
            }
        }

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            // Si hébergeur bloqué sans HEAD ou lien à débrider directement
            let name = url.lastPathComponent.removingPercentEncoding ?? "Lien hébergeur"
            let entry = TorrentBencodeParser.makeEntry(
                idPrefix: "link",
                index: 1,
                path: name.isEmpty ? "Lien" : name,
                sizeBytes: 0,
                directURL: rawURL,
                explicitCategory: nil
            )
            let manifest = TorrentSourceManifest(
                id: UUID(),
                title: entry.parsed.normalizedTitle,
                kind: .directLinks,
                infoHash: nil,
                magnetURI: nil,
                rawTorrentData: nil,
                trackers: [],
                files: [entry],
                rootFolders: [],
                rootFiles: [entry],
                totalBytes: 0,
                debridProvider: nil,
                debridTorrentID: nil,
                debridStatus: "Lien prêt",
                createdAt: Date(),
                notes: rawURL
            )
            applyManifest(manifest)
            return
        }

        let respMime = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if url.pathExtension.lowercased() == "torrent" || respMime.contains("bittorrent") {
            let manifest = try TorrentBencodeParser.parseTorrentFile(data: data, fileNameHint: url.lastPathComponent)
            applyManifest(enrichManifestStatusNote(manifest))
        } else if looksLikeBencodeDictionary(data),
                  let parsedTorrent = try? TorrentBencodeParser.parseTorrentFile(data: data, fileNameHint: url.lastPathComponent),
                  !parsedTorrent.files.isEmpty {
            applyManifest(enrichManifestStatusNote(parsedTorrent))
        } else {
            let sniff = String(decoding: data.prefix(512), as: UTF8.self).lowercased()
            if !isExplicitSourceExt && (respMime.contains("text/html") || sniff.contains("<!doctype html") || sniff.contains("<html")) {
                let name = url.lastPathComponent.removingPercentEncoding ?? "Lien web"
                let entry = TorrentBencodeParser.makeEntry(
                    idPrefix: "link",
                    index: 1,
                    path: name.isEmpty ? (url.host ?? "Lien") : name,
                    sizeBytes: 0,
                    directURL: rawURL,
                    explicitCategory: nil
                )
                let manifest = TorrentSourceManifest(
                    id: UUID(),
                    title: entry.parsed.normalizedTitle,
                    kind: .directLinks,
                    infoHash: nil,
                    magnetURI: nil,
                    rawTorrentData: nil,
                    trackers: [],
                    files: [entry],
                    rootFolders: [],
                    rootFiles: [entry],
                    totalBytes: 0,
                    debridProvider: nil,
                    debridTorrentID: nil,
                    debridStatus: "Lien prêt à débrider",
                    createdAt: Date(),
                    notes: rawURL
                )
                applyManifest(manifest)
                return
            }
            let manifest = try TorrentBencodeParser.parseMediaList(data: data, fileName: url.lastPathComponent.isEmpty ? "Catalogue URL" : url.lastPathComponent)
            applyManifest(manifest)
        }
    }

    private func enrichManifestStatusNote(_ manifest: TorrentSourceManifest) -> TorrentSourceManifest {
        TorrentSourceManifest(
            id: manifest.id,
            title: manifest.title,
            kind: manifest.kind,
            infoHash: manifest.infoHash,
            magnetURI: manifest.magnetURI,
            rawTorrentData: manifest.rawTorrentData,
            trackers: manifest.trackers,
            files: manifest.files,
            rootFolders: manifest.rootFolders,
            rootFiles: manifest.rootFiles,
            totalBytes: manifest.totalBytes,
            debridProvider: manifest.debridProvider,
            debridTorrentID: manifest.debridTorrentID,
            debridStatus: manifest.debridStatus,
            createdAt: manifest.createdAt,
            notes: manifest.notes ?? "\(manifest.files.count) fichier(s) · \(manifest.detectedFolderCount) dossier(s)"
        )
    }

    private func applyManifest(_ manifest: TorrentSourceManifest, addToRecents: Bool = true) {
        queueWorkerTask?.cancel()
        queueWorkerTask = nil
        enrichmentTask?.cancel()
        inFlightMetadataIDs.removeAll()
        pendingMetadataQueue.removeAll()

        activeManifest = manifest
        if addToRecents {
            recentManifests.removeAll { $0.id == manifest.id || ($0.infoHash != nil && $0.infoHash == manifest.infoHash && $0.title == manifest.title) }
            recentManifests.insert(manifest, at: 0)
            if recentManifests.count > 10 {
                recentManifests = Array(recentManifests.prefix(10))
            }
        }

        let merged = MediaCatalogGrouper.groupAndMerge(entries: manifest.files)
        catalogGroups = merged

        if merged.isEmpty && !manifest.files.isEmpty {
            selectedSection = .tree
        } else {
            selectedSection = .catalog
        }

        let mergedCount = merged.filter { $0.isMergedMultipleVersions }.count
        statusBanner = "\(merged.count) titre(s) · \(mergedCount) fusion(s) multi-versions"
        AppHaptics.success()

        startBackgroundEnrichment(for: merged)
    }

    private func startBackgroundEnrichment(for groups: [CatalogMediaGroup]) {
        let targets = groups.filter { $0.metadata == nil }.prefix(80).map(\.id)
        guard !targets.isEmpty else { return }

        for id in targets where !inFlightMetadataIDs.contains(id) && !pendingMetadataQueue.contains(id) {
            pendingMetadataQueue.append(id)
        }
        ensureQueueWorkerRunning()
    }

    private func ensureQueueWorkerRunning() {
        guard queueWorkerTask == nil else { return }
        guard !pendingMetadataQueue.isEmpty else { return }

        isEnrichingMetadata = true
        let manifestIDSnapshot = activeManifest?.id

        queueWorkerTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isEnrichingMetadata = false
                self.queueWorkerTask = nil
            }

            let chunkSize = 4
            while !self.pendingMetadataQueue.isEmpty {
                if Task.isCancelled || self.activeManifest?.id != manifestIDSnapshot { break }

                var batchIDs: [String] = []
                while batchIDs.count < chunkSize, !self.pendingMetadataQueue.isEmpty {
                    let nextID = self.pendingMetadataQueue.removeFirst()
                    if self.inFlightMetadataIDs.contains(nextID) { continue }
                    if self.catalogGroups.first(where: { $0.id == nextID })?.metadata != nil { continue }
                    if self.catalogGroups.contains(where: { $0.id == nextID }) {
                        self.inFlightMetadataIDs.insert(nextID)
                        batchIDs.append(nextID)
                    }
                }

                if batchIDs.isEmpty { continue }

                let configSnapshot = self.mediaAPIConfig
                let itemsToFetch = batchIDs.compactMap { id in
                    self.catalogGroups.first(where: { $0.id == id })
                }

                let batchResults: [(String, MediaRichMetadata?)] = await withTaskGroup(of: (String, MediaRichMetadata?).self) { group in
                    for item in itemsToFetch {
                        group.addTask {
                            let meta = await MediaMetadataService.shared.fetchMetadata(for: item, config: configSnapshot)
                            return (item.id, meta)
                        }
                    }
                    var collected: [(String, MediaRichMetadata?)] = []
                    for await res in group {
                        collected.append(res)
                    }
                    return collected
                }

                for id in batchIDs {
                    self.inFlightMetadataIDs.remove(id)
                }

                guard self.activeManifest?.id == manifestIDSnapshot else { break }

                for (groupID, meta) in batchResults {
                    if let meta = meta,
                       let idx = self.catalogGroups.firstIndex(where: { $0.id == groupID }) {
                        self.catalogGroups[idx].metadata = meta
                    }
                }
            }
        }
    }

    // MARK: - Helpers dossiers sauvegardés & chemins locaux

    private struct SavedManifestPayload: Codable {
        let id: UUID
        let title: String
        let kind: TorrentSourceKind
        let infoHash: String?
        let magnetURI: String?
        let rawTorrentFileName: String?
        let trackers: [String]
        let files: [TorrentFileEntry]
        let totalBytes: Int64
        let debridProvider: DebridProvider?
        let debridTorrentID: String?
        let debridStatus: String?
        let createdAt: Date
        let notes: String?
    }

    private var savedSourcesDirectoryURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? localFilesService.rootDirectory
        let dir = support.appendingPathComponent("OUTTorrentSaved", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var savedSourcesIndexURL: URL {
        savedSourcesDirectoryURL.appendingPathComponent("index.json")
    }

    private func loadSavedSourcesFromDisk() {
        guard let data = try? Data(contentsOf: savedSourcesIndexURL),
              let decoded = try? JSONDecoder().decode([SavedTorrentSource].self, from: data) else {
            return
        }
        savedSources = decoded
    }

    private func persistSavedSourcesIndex() {
        if let data = try? JSONEncoder().encode(savedSources) {
            try? data.write(to: savedSourcesIndexURL, options: .atomic)
        }
    }

    private func persistManifestAsSavedSource(_ manifest: TorrentSourceManifest, folderName: String, title: String) {
        let sourceID = UUID()
        var rawTorrentFileName: String?
        if let rawTorrent = manifest.rawTorrentData {
            let torrentName = "\(sourceID.uuidString).torrent"
            let torrentURL = savedSourcesDirectoryURL.appendingPathComponent(torrentName)
            try? rawTorrent.write(to: torrentURL, options: .atomic)
            rawTorrentFileName = torrentName
        }

        let jsonName = "\(sourceID.uuidString).json"
        let payload = SavedManifestPayload(
            id: sourceID,
            title: title,
            kind: manifest.kind,
            infoHash: manifest.infoHash,
            magnetURI: manifest.magnetURI,
            rawTorrentFileName: rawTorrentFileName,
            trackers: manifest.trackers,
            files: manifest.files,
            totalBytes: manifest.totalBytes,
            debridProvider: manifest.debridProvider,
            debridTorrentID: manifest.debridTorrentID,
            debridStatus: manifest.debridStatus,
            createdAt: manifest.createdAt,
            notes: manifest.notes
        )
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: savedSourcesDirectoryURL.appendingPathComponent(jsonName), options: .atomic)
        }

        let item = SavedTorrentSource(
            id: sourceID,
            title: title,
            folderName: folderName,
            kind: manifest.kind,
            infoHash: manifest.infoHash,
            magnetURI: manifest.magnetURI,
            storedPayloadFileName: jsonName,
            fileCount: manifest.files.count,
            totalBytes: manifest.totalBytes,
            savedAt: Date()
        )
        savedSources.insert(item, at: 0)
        persistSavedSourcesIndex()
        statusBanner = "Enregistré dans le dossier « \(folderName) »"
        AppHaptics.success()
    }

    private func removeSavedPayloadFiles(for source: SavedTorrentSource) {
        if let fileName = source.storedPayloadFileName {
            try? FileManager.default.removeItem(at: savedSourcesDirectoryURL.appendingPathComponent(fileName))
        }
        try? FileManager.default.removeItem(at: savedSourcesDirectoryURL.appendingPathComponent("\(source.id.uuidString).torrent"))
    }

    private func rebuildActiveManifest(base: TorrentSourceManifest, remainingFiles: [TorrentFileEntry]) {
        if remainingFiles.isEmpty {
            clearActiveManifest()
            return
        }
        let tree = TorrentBencodeParser.buildFolderTree(from: remainingFiles)
        let updated = TorrentSourceManifest(
            id: base.id,
            title: base.title,
            kind: base.kind,
            infoHash: base.infoHash,
            magnetURI: base.magnetURI,
            rawTorrentData: base.rawTorrentData,
            trackers: base.trackers,
            files: remainingFiles,
            rootFolders: tree.folders,
            rootFiles: tree.rootFiles,
            totalBytes: remainingFiles.reduce(0) { $0 + max(0, $1.sizeBytes) },
            debridProvider: base.debridProvider,
            debridTorrentID: base.debridTorrentID,
            debridStatus: base.debridStatus,
            createdAt: base.createdAt,
            notes: "\(remainingFiles.count) fichier(s) · \(tree.folders.count) dossier(s)"
        )
        let oldMetaByID: [String: MediaRichMetadata] = Dictionary(
            uniqueKeysWithValues: catalogGroups.compactMap { g in
                guard let m = g.metadata else { return nil }
                return (g.id, m)
            }
        )
        activeManifest = updated
        var rebuiltGroups = MediaCatalogGrouper.groupAndMerge(entries: remainingFiles)
        for idx in rebuiltGroups.indices {
            rebuiltGroups[idx].metadata = oldMetaByID[rebuiltGroups[idx].id]
        }
        catalogGroups = rebuiltGroups
        AppHaptics.light()
    }

    private func collectEntriesWithFolders(
        from node: TorrentFolderNode,
        relativeFolder: String
    ) -> [(entry: TorrentFileEntry, subfolder: String)] {
        var collected: [(TorrentFileEntry, String)] = node.files.map { ($0, relativeFolder) }
        for sub in node.subfolders {
            let subName = sanitizeFolderComponent(sub.name)
            let nextFolder = subName.isEmpty ? relativeFolder : "\(relativeFolder)/\(subName)"
            collected.append(contentsOf: collectEntriesWithFolders(from: sub, relativeFolder: nextFolder))
        }
        return collected
    }

    private func resolvedDestinationDirectory(forSubfolder subfolder: String?) -> URL {
        let base = localFilesService.rootDirectory
        guard let subfolder = subfolder?.trimmingCharacters(in: .whitespacesAndNewlines),
              !subfolder.isEmpty else {
            return base
        }
        let components = subfolder
            .split(separator: "/")
            .map { sanitizeFolderComponent(String($0)) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        var dir = base
        for part in components {
            dir.appendPathComponent(part, isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cleanFolderName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Général" : trimmed
    }

    private func sanitizeFolderComponent(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let parts = name.components(separatedBy: forbidden).filter { !$0.isEmpty }
        return parts.joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func looksLikeBencodeDictionary(_ data: Data) -> Bool {
        guard data.count >= 4,
              data[data.startIndex] == UInt8(ascii: "d") else {
            return false
        }
        let second = data[data.index(after: data.startIndex)]
        return second >= UInt8(ascii: "0") && second <= UInt8(ascii: "9")
    }

    private func setTaskPhase(_ id: UUID, phase: TorrentDownloadPhase, detail: String? = nil) {
        guard let idx = downloadTasks.firstIndex(where: { $0.id == id }),
              downloadTasks[idx].phase.isActive else { return }
        var task = downloadTasks[idx]
        task.phase = phase
        if let detail = detail {
            task.statusDetail = detail
        }
        downloadTasks[idx] = task
    }

    private func setTaskDetail(_ id: UUID, detail: String) {
        guard let idx = downloadTasks.firstIndex(where: { $0.id == id }),
              downloadTasks[idx].phase.isActive else { return }
        var task = downloadTasks[idx]
        task.statusDetail = detail
        downloadTasks[idx] = task
    }

    private func updateDownloadProgress(taskID: UUID, bytesReceived: Int64, totalBytes: Int64, speed: Double) {
        guard let idx = downloadTasks.firstIndex(where: { $0.id == taskID }),
              downloadTasks[idx].phase.isActive else { return }
        var task = downloadTasks[idx]
        let denominator = totalBytes > 0 ? totalBytes : max(1, task.expectedBytes)
        task.bytesReceived = bytesReceived
        task.speedBytesPerSec = speed
        task.progress = min(1.0, max(0.0, Double(bytesReceived) / Double(denominator)))
        downloadTasks[idx] = task
    }

    private func completeTask(_ id: UUID, savedURL: URL) {
        guard let idx = downloadTasks.firstIndex(where: { $0.id == id }) else { return }
        downloadTasks[idx].phase = .completed
        downloadTasks[idx].progress = 1.0
        downloadTasks[idx].speedBytesPerSec = 0
        downloadTasks[idx].localFileURL = savedURL
    }

    private func failTask(_ id: UUID, message: String) {
        guard let idx = downloadTasks.firstIndex(where: { $0.id == id }) else { return }
        downloadTasks[idx].phase = .failed
        downloadTasks[idx].speedBytesPerSec = 0
        downloadTasks[idx].errorMessage = message
    }

    private func markTaskCancelled(_ id: UUID) {
        guard let idx = downloadTasks.firstIndex(where: { $0.id == id }) else { return }
        downloadTasks[idx].phase = .cancelled
        downloadTasks[idx].speedBytesPerSec = 0
    }

    private func persistDebridConfig() {
        if let data = try? JSONEncoder().encode(debridConfig) {
            UserDefaults.standard.set(data, forKey: debridConfigStorageKey)
        }
    }

    private func persistMediaAPIConfig() {
        if let data = try? JSONEncoder().encode(mediaAPIConfig) {
            UserDefaults.standard.set(data, forKey: mediaConfigStorageKey)
        }
    }
}
