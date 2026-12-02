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
    @Published private(set) var catalogGroups: [CatalogMediaGroup] = []
    @Published private(set) var downloadTasks: [TorrentDownloadTask] = []
    @Published private(set) var cloudTorrents: [DebridCloudTorrentSummary] = []

    @Published private(set) var isInspectingSource: Bool = false
    @Published private(set) var inspectingStatusText: String = "Détection des dossiers et fusion des versions."
    @Published private(set) var isEnrichingMetadata: Bool = false
    @Published private(set) var isLoadingCloudList: Bool = false
    @Published private(set) var statusBanner: String?
    @Published var errorMessage: String?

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

    private var enrichmentTask: Task<Void, Never>?
    private var activeDownloadJobTasks: [UUID: Task<Void, Never>] = [:]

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

    var omdbAPIKey: String {
        TorrentKeychainStore.load(slot: .mediaOMDb)
    }

    var customMediaAPIKey: String {
        TorrentKeychainStore.load(slot: .mediaCustom)
    }

    var hasConfiguredCatalogAPI: Bool {
        !tmdbAPIKey.isEmpty || !rawgAPIKey.isEmpty || !omdbAPIKey.isEmpty || !mediaAPIConfig.customCatalogURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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

            if ext == "torrent" || data.first == UInt8(ascii: "d") {
                var manifest = try TorrentBencodeParser.parseTorrentFile(data: data, fileNameHint: fileName)
                // Si Real-Debrid/AllDebrid/TorBox est configuré, on propose de conserver l'arbo instantanée Bencode
                // et l'upload ne se fera au choix/téléchargement ou via bouton "Inspecter via débrideur"
                if manifest.files.isEmpty {
                    throw TorrentToolError.invalidTorrentFormat("Aucun fichier détecté à l'intérieur.")
                }
                manifest = enrichManifestStatusNote(manifest)
                applyManifest(manifest)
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

    // MARK: - Enrichissement API Catalogue (TMDB / RAWG / OMDb / Wikipédia)

    func refreshAllCatalogMetadata(clearExistingCache: Bool = false) async {
        guard !catalogGroups.isEmpty else { return }
        enrichmentTask?.cancel()
        if clearExistingCache {
            await MediaMetadataService.shared.clearCache()
        }
        startBackgroundEnrichment(for: catalogGroups)
    }

    func ensureMetadataLoaded(for groupID: String) async {
        guard let index = catalogGroups.firstIndex(where: { $0.id == groupID }) else { return }
        if catalogGroups[index].metadata != nil { return }
        let group = catalogGroups[index]
        if let meta = await MediaMetadataService.shared.fetchMetadata(for: group, config: mediaAPIConfig) {
            if let freshIdx = catalogGroups.firstIndex(where: { $0.id == groupID }) {
                catalogGroups[freshIdx].metadata = meta
            }
        }
    }

    // MARK: - Téléchargement ciblé d'UN SEUL fichier demandé

    func downloadSingleVersion(_ entry: TorrentFileEntry, forceDebridUnlock: Bool = false) {
        let taskID = UUID()
        let isHTTPDirect = (entry.directURL?.lowercased().hasPrefix("http://") ?? false)
            || (entry.directURL?.lowercased().hasPrefix("https://") ?? false)
        let useDebridForJob = forceDebridUnlock || shouldUseDebrid

        let initialPhase: TorrentDownloadPhase
        let initialDetail: String?
        if useDebridForJob {
            initialPhase = .preparingDebrid
            initialDetail = debridConfig.activeProvider.displayName
        } else if isHTTPDirect {
            initialPhase = .downloading
            initialDetail = "Lien direct HTTP"
        } else {
            initialPhase = .searchingPeers
            initialDetail = "P2P direct (sans débrideur)"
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
        selectedSection = .downloads
        AppHaptics.medium()

        let manifestSnapshot = activeManifest
        let provider = debridConfig.activeProvider
        let customBase = debridConfig.customBaseURL
        let apiKey = activeDebridAPIKey
        let destDir = localFilesService.rootDirectory

        let job = Task { [weak self] in
            guard let self else { return }
            do {
                let savedURL: URL
                if useDebridForJob || isHTTPDirect {
                    let resolvedURL = try await DebridService.resolveSingleFileDirectURL(
                        entry: entry,
                        manifest: manifestSnapshot,
                        provider: provider,
                        customBaseURL: customBase,
                        apiKey: apiKey,
                        forceDebridURLUnlock: forceDebridUnlock,
                        onPhase: { newPhase in
                            Task { @MainActor [weak self] in
                                self?.setTaskPhase(taskID, phase: newPhase)
                            }
                        }
                    )

                    try Task.checkCancellation()
                    self.setTaskPhase(taskID, phase: .downloading)

                    savedURL = try await self.downloadRunner.download(
                        jobID: taskID,
                        from: resolvedURL,
                        destinationDirectory: destDir,
                        fileName: entry.name
                    )
                } else {
                    // Téléchargement direct P2P BitTorrent sans aucun débrideur (uniquement les pièces du fichier choisi)
                    savedURL = try await self.downloadViaDirectP2P(
                        taskID: taskID,
                        entry: entry,
                        manifest: manifestSnapshot,
                        destinationDirectory: destDir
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
            self.activeDownloadJobTasks.removeValue(forKey: taskID)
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

        try Task.checkCancellation()
        setTaskPhase(taskID, phase: .searchingPeers, detail: "Connexion aux pairs P2P...")

        return try await DirectTorrentEngine.downloadSingleFile(
            torrentData: finalTorrentData,
            extraTrackers: extraTrackers,
            targetFileIndex: entry.fileIndex,
            targetPath: entry.path,
            targetSizeBytes: entry.sizeBytes,
            destinationDirectory: destinationDirectory,
            outputFileName: entry.name,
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

    func cancelDownload(_ taskID: UUID) {
        activeDownloadJobTasks[taskID]?.cancel()
        downloadRunner.cancel(jobID: taskID)
        markTaskCancelled(taskID)
    }

    func clearFinishedDownloads() {
        downloadTasks.removeAll { !$0.phase.isActive }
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

    func saveMediaAPIKeys(tmdb: String, rawg: String, omdb: String, customKey: String) {
        TorrentKeychainStore.save(tmdb, slot: .mediaTMDB)
        TorrentKeychainStore.save(rawg, slot: .mediaRAWG)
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
        if let cachedData = try? await DebridService.fetchPublicCachedTorrentFallback(hash: parsed.infoHash) {
            let manifest = try TorrentBencodeParser.parseTorrentFile(
                data: cachedData,
                fileNameHint: parsed.displayName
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

        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("OUT-iOS/1.0", forHTTPHeaderField: "User-Agent")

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

        if url.pathExtension.lowercased() == "torrent" || data.first == UInt8(ascii: "d") {
            let manifest = try TorrentBencodeParser.parseTorrentFile(data: data, fileNameHint: url.lastPathComponent)
            applyManifest(enrichManifestStatusNote(manifest))
        } else {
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

        enrichmentTask?.cancel()
        startBackgroundEnrichment(for: merged)
    }

    private func startBackgroundEnrichment(for groups: [CatalogMediaGroup]) {
        let targets = Array(groups.prefix(40))
        guard !targets.isEmpty else { return }

        let configSnapshot = mediaAPIConfig
        isEnrichingMetadata = true

        enrichmentTask = Task { [weak self] in
            guard let self else { return }
            let chunkSize = 4
            var offset = 0

            while offset < targets.count {
                if Task.isCancelled { break }
                let end = min(offset + chunkSize, targets.count)
                let slice = targets[offset..<end]

                let batchResults: [(String, MediaRichMetadata?)] = await withTaskGroup(of: (String, MediaRichMetadata?).self) { group in
                    for item in slice {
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

                for (groupID, meta) in batchResults {
                    if let meta = meta,
                       let idx = self.catalogGroups.firstIndex(where: { $0.id == groupID }) {
                        self.catalogGroups[idx].metadata = meta
                    }
                }
                offset = end
            }

            self.isEnrichingMetadata = false
        }
    }

    private func setTaskPhase(_ id: UUID, phase: TorrentDownloadPhase, detail: String? = nil) {
        guard let idx = downloadTasks.firstIndex(where: { $0.id == id }) else { return }
        downloadTasks[idx].phase = phase
        if let detail = detail {
            downloadTasks[idx].statusDetail = detail
        }
    }

    private func setTaskDetail(_ id: UUID, detail: String) {
        guard let idx = downloadTasks.firstIndex(where: { $0.id == id }) else { return }
        downloadTasks[idx].statusDetail = detail
    }

    private func updateDownloadProgress(taskID: UUID, bytesReceived: Int64, totalBytes: Int64, speed: Double) {
        guard let idx = downloadTasks.firstIndex(where: { $0.id == taskID }) else { return }
        let denominator = totalBytes > 0 ? totalBytes : max(1, downloadTasks[idx].expectedBytes)
        downloadTasks[idx].bytesReceived = bytesReceived
        downloadTasks[idx].speedBytesPerSec = speed
        downloadTasks[idx].progress = min(1.0, max(0.0, Double(bytesReceived) / Double(denominator)))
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
