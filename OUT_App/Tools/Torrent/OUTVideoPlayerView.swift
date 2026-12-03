import AVFoundation
import AVKit
import Combine
import Foundation
import SwiftUI
import UIKit
#if canImport(VLCKitSPM)
import VLCKitSPM
#endif

// MARK: - Identification des fichiers vidéo & Profils de fluidité réseau

enum OUTVideoFormatSupport {
    static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "avi", "webm", "ts", "m2ts", "flv", "wmv", "mpg", "mpeg", "3gp", "m3u8"
    ]

    static let nativeAVPlayerExtensions: Set<String> = [
        "mp4", "m4v", "mov", "3gp", "m3u8"
    ]

    static let vlcPreferredExtensions: Set<String> = [
        "mkv", "avi", "webm", "flv", "wmv", "mpg", "mpeg", "m2ts", "mts", "vob", "ogv", "divx"
    ]

    static func isVideoExtension(_ ext: String) -> Bool {
        videoExtensions.contains(ext.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased())
    }

    static func isLikelyNonNativeContainer(_ ext: String) -> Bool {
        let clean = ext.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return isVideoExtension(clean) && !nativeAVPlayerExtensions.contains(clean)
    }

    static func prefersVLCEngine(for fileName: String, url: URL) -> Bool {
        let nameExt = (fileName as NSString).pathExtension.lowercased()
        let urlExt = url.pathExtension.lowercased()
        return vlcPreferredExtensions.contains(nameExt) || vlcPreferredExtensions.contains(urlExt)
    }
}

enum StreamFluidityPreset: String, CaseIterable, Codable, Identifiable {
    case fastStart = "Démarrage rapide"
    case balanced = "Équilibré"
    case antiStutter = "Anti-coupures"
    case dataSaver = "Connexion lente"
    case custom = "Personnalisé"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .fastStart: return "hare.fill"
        case .balanced: return "waveform.path.ecg"
        case .antiStutter: return "shield.checkered"
        case .dataSaver: return "cellularbars"
        case .custom: return "slider.horizontal.3"
        }
    }

    var subtitle: String {
        switch self {
        case .fastStart: return "Lance la vidéo tout de suite (tampon 4 s)."
        case .balanced: return "Compromis idéal réactivité / zéro saccade (tampon 14 s)."
        case .antiStutter: return "Grand tampon 45 s + débit plafonné pour éviter toute pause."
        case .dataSaver: return "Tampon 25 s + limite 3 Mbps pour réseaux mobiles."
        case .custom: return "Vos réglages manuels exacts."
        }
    }
}

struct VideoStreamSmoothnessConfig: Codable, Hashable {
    var preset: StreamFluidityPreset
    var forwardBufferSeconds: Double
    var peakBitRateMbps: Double
    var automaticallyWaitsToMinimizeStalling: Bool
    var preloadWhilePaused: Bool
    var skipStepSeconds: Int
    var p2pPeerWorkers: Int
    var rememberPlaybackPosition: Bool

    static let storageKey = "out.video.player.smoothness.v1"

    static let `default` = VideoStreamSmoothnessConfig.forPreset(.balanced)

    static func forPreset(_ preset: StreamFluidityPreset) -> VideoStreamSmoothnessConfig {
        switch preset {
        case .fastStart:
            return VideoStreamSmoothnessConfig(
                preset: .fastStart,
                forwardBufferSeconds: 4,
                peakBitRateMbps: 0,
                automaticallyWaitsToMinimizeStalling: false,
                preloadWhilePaused: true,
                skipStepSeconds: 10,
                p2pPeerWorkers: 12,
                rememberPlaybackPosition: true
            )
        case .balanced:
            return VideoStreamSmoothnessConfig(
                preset: .balanced,
                forwardBufferSeconds: 14,
                peakBitRateMbps: 0,
                automaticallyWaitsToMinimizeStalling: true,
                preloadWhilePaused: true,
                skipStepSeconds: 10,
                p2pPeerWorkers: 14,
                rememberPlaybackPosition: true
            )
        case .antiStutter:
            return VideoStreamSmoothnessConfig(
                preset: .antiStutter,
                forwardBufferSeconds: 45,
                peakBitRateMbps: 6,
                automaticallyWaitsToMinimizeStalling: true,
                preloadWhilePaused: true,
                skipStepSeconds: 10,
                p2pPeerWorkers: 20,
                rememberPlaybackPosition: true
            )
        case .dataSaver:
            return VideoStreamSmoothnessConfig(
                preset: .dataSaver,
                forwardBufferSeconds: 25,
                peakBitRateMbps: 3,
                automaticallyWaitsToMinimizeStalling: true,
                preloadWhilePaused: false,
                skipStepSeconds: 15,
                p2pPeerWorkers: 10,
                rememberPlaybackPosition: true
            )
        case .custom:
            return VideoStreamSmoothnessConfig(
                preset: .custom,
                forwardBufferSeconds: 18,
                peakBitRateMbps: 0,
                automaticallyWaitsToMinimizeStalling: true,
                preloadWhilePaused: true,
                skipStepSeconds: 10,
                p2pPeerWorkers: 14,
                rememberPlaybackPosition: true
            )
        }
    }

    static func load() -> VideoStreamSmoothnessConfig {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(VideoStreamSmoothnessConfig.self, from: data) else {
            return .default
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

enum VideoGravityMode: String, CaseIterable {
    case fit = "Adapter"
    case fill = "Zoom"
    case stretch = "Étirer"

    var layerGravity: AVLayerVideoGravity {
        switch self {
        case .fit: return .resizeAspect
        case .fill: return .resizeAspectFill
        case .stretch: return .resize
        }
    }

    var symbolName: String {
        switch self {
        case .fit: return "rectangle.arrowtriangle.2.inward"
        case .fill: return "arrow.up.left.and.down.right.magnifyingglass"
        case .stretch: return "arrow.up.left.and.arrow.down.right"
        }
    }

    var next: VideoGravityMode {
        switch self {
        case .fit: return .fill
        case .fill: return .stretch
        case .stretch: return .fit
        }
    }
}

struct OUTVideoPlayerLaunchItem: Identifiable {
    enum Source {
        case direct(url: URL, isLocalFile: Bool, sourceLabel: String)
        case debridResolve(
            entry: TorrentFileEntry,
            manifest: TorrentSourceManifest?,
            provider: DebridProvider,
            customBaseURL: String,
            apiKey: String,
            forceUnlock: Bool
        )
        case p2pTorrent(entry: TorrentFileEntry, manifest: TorrentSourceManifest?)
    }

    let id = UUID()
    let title: String
    let fileName: String
    let fileSizeBytes: Int64
    let source: Source
}

private final class StreamLifecycleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var startupTask: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?
    private var p2pSession: DirectTorrentEngine.P2PVideoStreamSession?

    func setStartupTask(_ task: Task<Void, Never>?) {
        lock.lock()
        startupTask = task
        lock.unlock()
    }

    func setTelemetryTask(_ task: Task<Void, Never>?) {
        lock.lock()
        telemetryTask?.cancel()
        telemetryTask = task
        lock.unlock()
    }

    func setP2PSession(_ session: DirectTorrentEngine.P2PVideoStreamSession?) {
        lock.lock()
        let old = p2pSession
        p2pSession = session
        lock.unlock()
        old?.stop()
    }

    func disposeAll() {
        lock.lock()
        let sTask = startupTask
        let tTask = telemetryTask
        let session = p2pSession
        startupTask = nil
        telemetryTask = nil
        p2pSession = nil
        lock.unlock()

        sTask?.cancel()
        tTask?.cancel()
        session?.stop()
    }
}

// MARK: - Contrôleur lecteur AVPlayer + Streaming P2P & Télémétrie fluidité

@MainActor
final class OUTVideoPlayerController: ObservableObject {
    @Published var smoothnessConfig: VideoStreamSmoothnessConfig {
        didSet {
            smoothnessConfig.save()
            applySmoothnessToActivePlayer()
        }
    }

    @Published private(set) var isPreparingSource: Bool = true
    @Published private(set) var preparingStatus: String = "Initialisation du lecteur..."
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isBuffering: Bool = false
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var bufferedSecondsAhead: Double = 0
    @Published private(set) var loadedProgressRatio: Double = 0

    @Published var playbackRate: Float = 1.0
    @Published var videoGravityMode: VideoGravityMode = .fit
    @Published var isControlsLocked: Bool = false

    @Published private(set) var sourceBadgeText: String = ""
    @Published private(set) var streamSpeedBytesPerSec: Double = 0
    @Published private(set) var connectedPeersCount: Int = 0
    @Published private(set) var isP2PStream: Bool = false
    @Published private(set) var statusBannerMessage: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var resolvedMediaURL: URL?

    enum PlaybackBackend {
        case avPlayer
        case vlc
    }

    @Published private(set) var activeBackend: PlaybackBackend = .avPlayer
    @Published private(set) var audioOptions: [MediaTrackChoice] = []
    @Published private(set) var subtitleOptions: [MediaTrackChoice] = []
    @Published var selectedAudioIndex: Int? = nil
    @Published var selectedSubtitleIndex: Int? = nil

    struct MediaTrackChoice: Identifiable, Hashable {
        enum BackendOption: Hashable {
            case avOption(AVMediaSelectionOption)
            case vlcTrackIndex(Int32)
        }

        let id: Int
        let displayName: String
        let option: BackendOption
    }

    let player = AVPlayer()
    #if canImport(VLCKitSPM)
    let vlcPlayer = VLCMediaPlayer()
    private let vlcDelegateProxy = OUTVLCPlayerDelegateProxy()
    #endif
    private let item: OUTVideoPlayerLaunchItem
    private let lifecycleBox = StreamLifecycleBox()

    private var periodicTimeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var bufferEmptyObservation: NSKeyValueObservation?
    private var keepUpObservation: NSKeyValueObservation?
    private var rangesObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?

    private var resumeSavedAt: Date = .distantPast
    private var didStart = false
    private var didAttemptVLCFallback = false
    private var pendingVLCSeekSeconds: Double?
    private var currentIsLocalFile = false

    init(item: OUTVideoPlayerLaunchItem) {
        self.item = item
        self.smoothnessConfig = VideoStreamSmoothnessConfig.load()
        configureAudioSession()
        #if canImport(VLCKitSPM)
        setupVLCCallbacks()
        #endif
    }

    deinit {
        lifecycleBox.disposeAll()
    }

    func startIfNeeded() {
        guard !didStart else { return }
        didStart = true
        let task = Task { [weak self] in
            guard let self else { return }
            await self.prepareAndPlay()
        }
        lifecycleBox.setStartupTask(task)
    }

    func shutdown() {
        persistResumePositionIfNeeded()
        if let token = periodicTimeObserver {
            player.removeTimeObserver(token)
            periodicTimeObserver = nil
        }
        statusObservation?.invalidate()
        bufferEmptyObservation?.invalidate()
        keepUpObservation?.invalidate()
        rangesObservation?.invalidate()
        timeControlObservation?.invalidate()
        if let endObserver = endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
        #if canImport(VLCKitSPM)
        vlcDelegateProxy.onStateChanged = nil
        vlcDelegateProxy.onTimeChanged = nil
        vlcPlayer.delegate = nil
        vlcPlayer.stop()
        vlcPlayer.media = nil
        vlcPlayer.drawable = nil
        #endif
        lifecycleBox.disposeAll()
    }

    // MARK: - Contrôles lecture & Avance rapide

    func togglePlayPause() {
        switch activeBackend {
        case .avPlayer:
            if isPlaying {
                player.pause()
            } else {
                if duration > 0 && currentTime >= duration - 1.0 {
                    seek(toSeconds: 0)
                }
                player.playImmediately(atRate: playbackRate)
            }
        case .vlc:
            #if canImport(VLCKitSPM)
            if vlcPlayer.isPlaying {
                vlcPlayer.pause()
                isPlaying = false
            } else {
                if duration > 0 && currentTime >= duration - 1.0 {
                    seek(toSeconds: 0)
                }
                vlcPlayer.play()
                vlcPlayer.rate = playbackRate
                isPlaying = true
            }
            #endif
        }
        AppHaptics.light()
    }

    func seekRelative(seconds delta: Double) {
        let maxTime = duration > 0 ? duration : (currentTime + max(0, delta) + 300)
        let target = min(max(0, currentTime + delta), maxTime)
        seek(toSeconds: target)
        AppHaptics.selection()
    }

    func seek(toSeconds targetSeconds: Double) {
        let clamped = max(0, targetSeconds)
        currentTime = clamped
        switch activeBackend {
        case .avPlayer:
            let cm = CMTime(seconds: clamped, preferredTimescale: 600)
            let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
            player.seek(to: cm, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshBufferedEstimate()
                }
            }
        case .vlc:
            #if canImport(VLCKitSPM)
            let targetMs = Int32(min(clamped * 1000.0, Double(Int32.max - 1000)))
            vlcPlayer.time = VLCTime(int: targetMs)
            if duration > 0 {
                let ratio = min(1.0, max(0.0, clamped / duration))
                vlcPlayer.position = Float(ratio)
            }
            #endif
        }
    }

    func setPlaybackRate(_ newRate: Float) {
        playbackRate = newRate
        switch activeBackend {
        case .avPlayer:
            if isPlaying {
                player.rate = newRate
            }
        case .vlc:
            #if canImport(VLCKitSPM)
            vlcPlayer.rate = newRate
            #endif
        }
        showTemporaryBanner("Vitesse \(Self.formatRateText(newRate))")
        AppHaptics.selection()
    }

    func cycleVideoGravity() {
        videoGravityMode = videoGravityMode.next
        showTemporaryBanner("Format : \(videoGravityMode.rawValue)")
        AppHaptics.selection()
    }

    func applyPreset(_ preset: StreamFluidityPreset) {
        guard preset != .custom else { return }
        let keepStep = smoothnessConfig.skipStepSeconds
        let keepResume = smoothnessConfig.rememberPlaybackPosition
        var next = VideoStreamSmoothnessConfig.forPreset(preset)
        next.skipStepSeconds = keepStep
        next.rememberPlaybackPosition = keepResume
        smoothnessConfig = next
        showTemporaryBanner("Fluidité : \(preset.rawValue)")
        AppHaptics.success()
    }

    func boostAndStabilizeBuffer() {
        var next = smoothnessConfig
        next.preset = .custom
        next.forwardBufferSeconds = max(next.forwardBufferSeconds, 24)
        next.automaticallyWaitsToMinimizeStalling = true
        next.preloadWhilePaused = true
        smoothnessConfig = next

        let resumeAt = currentTime
        switch activeBackend {
        case .avPlayer:
            seek(toSeconds: resumeAt)
            if !isPlaying {
                player.playImmediately(atRate: playbackRate)
            } else {
                player.rate = playbackRate
            }
        case .vlc:
            #if canImport(VLCKitSPM)
            if let url = resolvedMediaURL {
                pendingVLCSeekSeconds = resumeAt
                startVLCPlayback(with: url, isLocalFile: currentIsLocalFile)
            }
            #endif
        }
        showTemporaryBanner("Tampon optimisé (\(Int(next.forwardBufferSeconds)) s)")
        AppHaptics.success()
    }

    func selectAudioTrack(index: Int) {
        guard let choice = audioOptions.first(where: { $0.id == index }) else {
            return
        }
        switch choice.option {
        case .avOption(let option):
            guard let currentItem = player.currentItem else { return }
            let asset = currentItem.asset
            Task { [weak self] in
                if let group = try? await asset.loadMediaSelectionGroup(for: .audible) {
                    currentItem.select(option, in: group)
                    self?.selectedAudioIndex = index
                }
            }
        case .vlcTrackIndex(let trackIdx):
            #if canImport(VLCKitSPM)
            vlcPlayer.currentAudioTrackIndex = trackIdx
            selectedAudioIndex = index
            #endif
        }
    }

    func selectSubtitleTrack(index: Int?) {
        let targetChoice = index.flatMap { id in subtitleOptions.first(where: { $0.id == id }) }
        switch activeBackend {
        case .avPlayer:
            guard let currentItem = player.currentItem else { return }
            let asset = currentItem.asset
            Task { [weak self] in
                if let group = try? await asset.loadMediaSelectionGroup(for: .legible) {
                    if let choice = targetChoice, case .avOption(let opt) = choice.option {
                        currentItem.select(opt, in: group)
                        self?.selectedSubtitleIndex = index
                    } else {
                        currentItem.select(nil, in: group)
                        self?.selectedSubtitleIndex = nil
                    }
                }
            }
        case .vlc:
            #if canImport(VLCKitSPM)
            if let choice = targetChoice, case .vlcTrackIndex(let trackIdx) = choice.option {
                vlcPlayer.currentVideoSubTitleIndex = trackIdx
                selectedSubtitleIndex = index
            } else {
                vlcPlayer.currentVideoSubTitleIndex = -1
                selectedSubtitleIndex = nil
            }
            #endif
        }
    }

    // MARK: - Préparation source (Local / HTTP / Débrideur / P2P)

    private func prepareAndPlay() async {
        isPreparingSource = true
        errorMessage = nil

        do {
            switch item.source {
            case .direct(let url, let isLocal, let label):
                sourceBadgeText = label
                isP2PStream = false
                if !isLocal {
                    preparingStatus = "Connexion au flux vidéo..."
                }
                startPlayer(with: url, isLocalFile: isLocal)

            case .debridResolve(let entry, let manifest, let provider, let customBaseURL, let apiKey, let forceUnlock):
                sourceBadgeText = provider.displayName
                isP2PStream = false
                preparingStatus = "Débridage du flux vidéo via \(provider.displayName)..."
                let resolved = try await DebridService.resolveSingleFileDirectURL(
                    entry: entry,
                    manifest: manifest,
                    provider: provider,
                    customBaseURL: customBaseURL,
                    apiKey: apiKey,
                    forceDebridURLUnlock: forceUnlock,
                    onPhase: { [weak self] phase in
                        Task { @MainActor [weak self] in
                            self?.preparingStatus = "\(phase.rawValue)..."
                        }
                    }
                )
                try Task.checkCancellation()
                startPlayer(with: resolved, isLocalFile: false)

            case .p2pTorrent(let entry, let manifest):
                isP2PStream = true
                sourceBadgeText = "P2P Direct"
                let rawData = try await ensureTorrentDataForStream(entry: entry, manifest: manifest)
                try Task.checkCancellation()

                preparingStatus = "Démarrage du serveur de streaming P2P..."
                let extraTrackers = manifest?.trackers ?? []
                let session = try await DirectTorrentEngine.startP2PVideoStream(
                    torrentData: rawData,
                    extraTrackers: extraTrackers,
                    targetFileIndex: entry.fileIndex,
                    targetPath: entry.path,
                    targetSizeBytes: entry.sizeBytes,
                    fileName: entry.name,
                    maxPeerWorkers: smoothnessConfig.p2pPeerWorkers
                )
                lifecycleBox.setP2PSession(session)
                startP2PTelemetryLoop(session: session)
                startPlayer(with: session.streamURL, isLocalFile: false)
            }
        } catch is CancellationError {
            return
        } catch {
            isPreparingSource = false
            errorMessage = error.localizedDescription
            AppHaptics.warning()
        }
    }

    private func ensureTorrentDataForStream(
        entry: TorrentFileEntry,
        manifest: TorrentSourceManifest?
    ) async throws -> Data {
        if let raw = manifest?.rawTorrentData, !raw.isEmpty {
            return raw
        }

        if let direct = entry.directURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           let directURL = URL(string: direct),
           directURL.pathExtension.lowercased() == "torrent",
           direct.lowercased().hasPrefix("http") {
            preparingStatus = "Téléchargement du fichier .torrent..."
            var req = URLRequest(url: directURL)
            req.timeoutInterval = 15
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               data.first == UInt8(ascii: "d") {
                return data
            }
        }

        var extraTrackers = manifest?.trackers ?? []
        let magnetCandidate: String?
        if let direct = entry.directURL, direct.lowercased().hasPrefix("magnet:?") {
            magnetCandidate = direct
        } else {
            magnetCandidate = manifest?.magnetURI
        }

        if let magStr = magnetCandidate,
           let parsed = try? TorrentBencodeParser.parseMagnetURI(magStr) {
            extraTrackers.append(contentsOf: parsed.trackers)
            preparingStatus = "Récupération des métadonnées du torrent..."
            if let cached = try? await DebridService.fetchPublicCachedTorrentFallback(hash: parsed.infoHash) {
                return cached
            }
            let fetched = try await DirectTorrentEngine.fetchMagnetMetadata(
                infoHashHex: parsed.infoHash,
                trackers: extraTrackers,
                displayName: parsed.displayName ?? entry.name,
                onStatus: { [weak self] msg in
                    Task { @MainActor [weak self] in
                        self?.preparingStatus = msg
                    }
                }
            )
            if let raw = fetched.rawTorrentData {
                return raw
            }
        } else if let hash = manifest?.infoHash, !hash.isEmpty {
            preparingStatus = "Récupération des métadonnées du torrent..."
            if let cached = try? await DebridService.fetchPublicCachedTorrentFallback(hash: hash) {
                return cached
            }
            preparingStatus = "Récupération BEP 9 depuis les pairs P2P..."
            let fetched = try await DirectTorrentEngine.fetchMagnetMetadata(
                infoHashHex: hash,
                trackers: extraTrackers,
                displayName: entry.name,
                onStatus: { [weak self] msg in
                    Task { @MainActor [weak self] in
                        self?.preparingStatus = msg
                    }
                }
            )
            if let raw = fetched.rawTorrentData {
                return raw
            }
        }

        throw TorrentToolError.networkFailure("Aucune source torrent ou lien vidéo exploitable pour streamer cet élément. Importez un vrai .torrent, magnet ou lien.")
    }

    private func startPlayer(with url: URL, isLocalFile: Bool) {
        resolvedMediaURL = url
        currentIsLocalFile = isLocalFile

        #if canImport(VLCKitSPM)
        if OUTVideoFormatSupport.prefersVLCEngine(for: item.fileName, url: url) {
            pendingVLCSeekSeconds = smoothnessConfig.rememberPlaybackPosition ? loadSavedPosition() : nil
            startVLCPlayback(with: url, isLocalFile: isLocalFile)
            return
        }
        #endif

        startAVFoundationPlayback(with: url, isLocalFile: isLocalFile)
    }

    private func startAVFoundationPlayback(with url: URL, isLocalFile: Bool) {
        activeBackend = .avPlayer

        let headers: [String: Any]? = isLocalFile ? nil : [
            "AVURLAssetHTTPHeaderFieldsKey": [
                "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"
            ]
        ]
        let asset = AVURLAsset(url: url, options: headers)
        let playerItem = AVPlayerItem(asset: asset)

        applySmoothness(to: playerItem)
        player.automaticallyWaitsToMinimizeStalling = smoothnessConfig.automaticallyWaitsToMinimizeStalling
        player.replaceCurrentItem(with: playerItem)

        attachObservers(for: playerItem)
        loadMediaTracksFromCurrentItem()

        if smoothnessConfig.rememberPlaybackPosition, let saved = loadSavedPosition(), saved > 5 {
            let cm = CMTime(seconds: saved, preferredTimescale: 600)
            player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.currentTime = saved
                    self.showTemporaryBanner("Repris à \(Self.formatTimestamp(saved))")
                    self.player.playImmediately(atRate: self.playbackRate)
                }
            }
        } else {
            player.play()
        }
    }

    #if canImport(VLCKitSPM)
    private func setupVLCCallbacks() {
        vlcDelegateProxy.onStateChanged = { [weak self] player in
            Task { @MainActor [weak self] in
                self?.handleVLCStateChanged(player)
            }
        }
        vlcDelegateProxy.onTimeChanged = { [weak self] player in
            Task { @MainActor [weak self] in
                self?.handleVLCTimeChanged(player)
            }
        }
        vlcPlayer.delegate = vlcDelegateProxy
    }

    private func startVLCPlayback(with url: URL, isLocalFile: Bool) {
        player.pause()
        player.replaceCurrentItem(with: nil)

        activeBackend = .vlc
        isPreparingSource = true
        preparingStatus = "Décodage MKV / universel (VLC Engine)..."
        errorMessage = nil
        audioOptions = []
        subtitleOptions = []
        selectedAudioIndex = nil
        selectedSubtitleIndex = nil

        if !sourceBadgeText.contains("VLC") {
            let ext = (item.fileName as NSString).pathExtension.uppercased()
            let suffix = ext.isEmpty ? "VLC Engine" : "\(ext) · VLC"
            sourceBadgeText = sourceBadgeText.isEmpty ? suffix : "\(sourceBadgeText) · \(suffix)"
        }

        let media = VLCMedia(url: url)
        let cacheMs = max(600, Int(smoothnessConfig.forwardBufferSeconds * 1000))
        var options: [String: Any] = [
            "network-caching": cacheMs,
            "file-caching": min(cacheMs, 6000),
            "clock-jitter": 0,
            "clock-synchro": 0
        ]
        if isLocalFile {
            options["file-caching"] = max(600, min(cacheMs, 4000))
        }
        media.addOptions(options)

        vlcPlayer.delegate = vlcDelegateProxy
        vlcPlayer.media = media
        vlcPlayer.scaleFactor = 0
        vlcPlayer.play()
        if playbackRate != 1.0 {
            vlcPlayer.rate = playbackRate
        }
    }

    private func handleVLCStateChanged(_ mediaPlayer: VLCMediaPlayer) {
        guard activeBackend == .vlc else { return }
        switch mediaPlayer.state {
        case .opening:
            isPreparingSource = true
            isBuffering = true
        case .buffering:
            isBuffering = true
        case .playing:
            isPreparingSource = false
            isBuffering = false
            isPlaying = true
            refreshVLCDurationAndTracks(mediaPlayer)
            if let resumeTarget = pendingVLCSeekSeconds, resumeTarget > 5 {
                pendingVLCSeekSeconds = nil
                seek(toSeconds: resumeTarget)
                showTemporaryBanner("Repris à \(Self.formatTimestamp(resumeTarget))")
            }
            if playbackRate != 1.0 {
                mediaPlayer.rate = playbackRate
            }
        case .paused:
            isPlaying = false
            isBuffering = false
        case .stopped:
            isPlaying = false
            isBuffering = false
        case .ended:
            isPlaying = false
            isBuffering = false
            clearSavedPosition()
        case .error:
            isPreparingSource = false
            isBuffering = false
            isPlaying = false
            errorMessage = "Impossible de lire ce fichier MKV / vidéo avec le moteur VLC."
            AppHaptics.warning()
        case .esAdded:
            refreshVLCDurationAndTracks(mediaPlayer)
        @unknown default:
            break
        }
    }

    private func handleVLCTimeChanged(_ mediaPlayer: VLCMediaPlayer) {
        guard activeBackend == .vlc else { return }
        let sec = Double(mediaPlayer.time.intValue) / 1000.0
        if sec.isFinite && sec >= 0 {
            currentTime = sec
        }
        isPreparingSource = false
        isBuffering = false
        isPlaying = mediaPlayer.isPlaying
        refreshVLCDurationAndTracks(mediaPlayer)
        if duration > 0 {
            loadedProgressRatio = min(1.0, max(0.0, Double(mediaPlayer.position)))
        }
        persistResumePositionThrottled()
    }

    private func refreshVLCDurationAndTracks(_ mediaPlayer: VLCMediaPlayer) {
        if let lenMs = mediaPlayer.media?.length.intValue, lenMs > 0 {
            let totalSec = Double(lenMs) / 1000.0
            if totalSec.isFinite && totalSec > 0 {
                duration = totalSec
            }
        }

        let rawAudioIds = mediaPlayer.audioTrackIndexes as? [NSNumber] ?? []
        let rawAudioNames = mediaPlayer.audioTrackNames as? [String] ?? []
        var parsedAudio: [MediaTrackChoice] = []
        for idx in 0..<min(rawAudioIds.count, rawAudioNames.count) {
            let trackId = rawAudioIds[idx].int32Value
            if trackId < 0 { continue }
            parsedAudio.append(
                MediaTrackChoice(
                    id: Int(trackId),
                    displayName: rawAudioNames[idx],
                    option: .vlcTrackIndex(trackId)
                )
            )
        }
        if parsedAudio != audioOptions {
            audioOptions = parsedAudio
        }
        let curAudio = mediaPlayer.currentAudioTrackIndex
        selectedAudioIndex = curAudio >= 0 ? Int(curAudio) : nil

        let rawSubIds = mediaPlayer.videoSubTitlesIndexes as? [NSNumber] ?? []
        let rawSubNames = mediaPlayer.videoSubTitlesNames as? [String] ?? []
        var parsedSubs: [MediaTrackChoice] = []
        for idx in 0..<min(rawSubIds.count, rawSubNames.count) {
            let trackId = rawSubIds[idx].int32Value
            if trackId < 0 { continue }
            parsedSubs.append(
                MediaTrackChoice(
                    id: Int(trackId),
                    displayName: rawSubNames[idx],
                    option: .vlcTrackIndex(trackId)
                )
            )
        }
        if parsedSubs != subtitleOptions {
            subtitleOptions = parsedSubs
        }
        let curSub = mediaPlayer.currentVideoSubTitleIndex
        selectedSubtitleIndex = curSub >= 0 ? Int(curSub) : nil
    }
    #endif

    private func attachObservers(for playerItem: AVPlayerItem) {
        if let token = periodicTimeObserver {
            player.removeTimeObserver(token)
        }
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        periodicTimeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let sec = time.seconds
            Task { @MainActor [weak self] in
                guard let self else { return }
                if sec.isFinite && sec >= 0 {
                    self.currentTime = sec
                }
                if let dur = self.player.currentItem?.duration.seconds, dur.isFinite && dur > 0 {
                    self.duration = dur
                }
                self.refreshBufferedEstimate()
                self.persistResumePositionThrottled()
            }
        }

        statusObservation = playerItem.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            let st = observed.status
            let dur = observed.duration.seconds
            let errText = observed.error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch st {
                case .readyToPlay:
                    self.isPreparingSource = false
                    if dur.isFinite && dur > 0 {
                        self.duration = dur
                    }
                    self.loadMediaTracksFromCurrentItem()
                case .failed:
                    #if canImport(VLCKitSPM)
                    if !self.didAttemptVLCFallback, let fallbackURL = self.resolvedMediaURL {
                        self.didAttemptVLCFallback = true
                        self.pendingVLCSeekSeconds = self.smoothnessConfig.rememberPlaybackPosition
                            ? self.loadSavedPosition()
                            : nil
                        self.startVLCPlayback(with: fallbackURL, isLocalFile: self.currentIsLocalFile)
                        return
                    }
                    #endif
                    self.isPreparingSource = false
                    self.isBuffering = false
                    let ext = (self.item.fileName as NSString).pathExtension.lowercased()
                    let rawErr = errText ?? "Format ou connexion incompatible."
                    if OUTVideoFormatSupport.isLikelyNonNativeContainer(ext) {
                        self.errorMessage = "Conteneur .\(ext.uppercased()) non lisible (\(rawErr))."
                    } else {
                        self.errorMessage = rawErr
                    }
                    AppHaptics.warning()
                default:
                    break
                }
            }
        }

        bufferEmptyObservation = playerItem.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self] observed, _ in
            let isEmpty = observed.isPlaybackBufferEmpty
            Task { @MainActor [weak self] in
                self?.isBuffering = isEmpty
            }
        }

        keepUpObservation = playerItem.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] observed, _ in
            let keepUp = observed.isPlaybackLikelyToKeepUp
            Task { @MainActor [weak self] in
                if keepUp {
                    self?.isBuffering = false
                }
            }
        }

        rangesObservation = playerItem.observe(\.loadedTimeRanges, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshBufferedEstimate()
            }
        }

        timeControlObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] observedPlayer, _ in
            let tcStatus = observedPlayer.timeControlStatus
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch tcStatus {
                case .playing:
                    self.isPlaying = true
                    self.isBuffering = false
                    self.isPreparingSource = false
                case .waitingToPlayAtSpecifiedRate:
                    self.isPlaying = false
                    self.isBuffering = true
                case .paused:
                    self.isPlaying = false
                    self.isBuffering = false
                @unknown default:
                    break
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: playerItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPlaying = false
                self.clearSavedPosition()
            }
        }
    }

    private func startP2PTelemetryLoop(session: DirectTorrentEngine.P2PVideoStreamSession) {
        let task = Task { [weak self] in
            while !Task.isCancelled {
                let stats = await session.telemetry()
                guard let self else { break }
                self.streamSpeedBytesPerSec = stats.speedBytesPerSec
                self.connectedPeersCount = stats.activePeers
                if self.isPreparingSource {
                    if stats.activePeers > 0 {
                        self.preparingStatus = "Flux P2P actif · \(stats.activePeers) pair(s) · Mise en tampon..."
                    } else {
                        self.preparingStatus = "Recherche de pairs P2P (Trackers & DHT)..."
                    }
                }
                try? await Task.sleep(nanoseconds: 900_000_000)
            }
        }
        lifecycleBox.setTelemetryTask(task)
    }

    private func loadMediaTracksFromCurrentItem() {
        guard let currentItem = player.currentItem else { return }
        let asset = currentItem.asset
        Task { [weak self] in
            guard let self else { return }
            if let audioGroup = try? await asset.loadMediaSelectionGroup(for: .audible) {
                let list = audioGroup.options.enumerated().map { idx, opt in
                    MediaTrackChoice(id: idx, displayName: opt.displayName, option: .avOption(opt))
                }
                let selected = self.player.currentItem?.currentMediaSelection.selectedMediaOption(in: audioGroup)
                self.audioOptions = list
                self.selectedAudioIndex = list.first {
                    if case .avOption(let opt) = $0.option {
                        return opt == selected
                    }
                    return false
                }?.id
            }
            if let subGroup = try? await asset.loadMediaSelectionGroup(for: .legible) {
                let list = subGroup.options.enumerated().map { idx, opt in
                    MediaTrackChoice(id: idx, displayName: opt.displayName, option: .avOption(opt))
                }
                let selected = self.player.currentItem?.currentMediaSelection.selectedMediaOption(in: subGroup)
                self.subtitleOptions = list
                self.selectedSubtitleIndex = list.first {
                    if case .avOption(let opt) = $0.option {
                        return opt == selected
                    }
                    return false
                }?.id
            }
        }
    }

    private func applySmoothnessToActivePlayer() {
        player.automaticallyWaitsToMinimizeStalling = smoothnessConfig.automaticallyWaitsToMinimizeStalling
        if let current = player.currentItem {
            applySmoothness(to: current)
        }
    }

    private func applySmoothness(to playerItem: AVPlayerItem) {
        playerItem.preferredForwardBufferDuration = smoothnessConfig.forwardBufferSeconds
        playerItem.preferredPeakBitRate = smoothnessConfig.peakBitRateMbps > 0
            ? smoothnessConfig.peakBitRateMbps * 1_000_000
            : 0
        playerItem.canUseNetworkResourcesForLiveStreamingWhilePaused = smoothnessConfig.preloadWhilePaused
    }

    private func refreshBufferedEstimate() {
        guard let item = player.currentItem else { return }
        let ranges = item.loadedTimeRanges.map(\.timeRangeValue)
        var maxEnd = currentTime
        for r in ranges {
            let start = r.start.seconds
            let end = start + r.duration.seconds
            if start <= currentTime + 2.0 && end > maxEnd {
                maxEnd = end
            }
        }
        bufferedSecondsAhead = max(0, maxEnd - currentTime)
        if duration > 0 {
            loadedProgressRatio = min(1.0, max(0.0, maxEnd / duration))
        }
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
    }

    private func showTemporaryBanner(_ text: String) {
        statusBannerMessage = text
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if self?.statusBannerMessage == text {
                self?.statusBannerMessage = nil
            }
        }
    }

    static func formatRateText(_ rate: Float) -> String {
        if rate == Float(Int(rate)) {
            return "\(Int(rate))x"
        }
        return String(format: "%.2gx", rate)
    }

    // MARK: - Sauvegarde position de reprise

    private static let resumeStorageKey = "out.video.resume.positions.v1"

    private var resumeKey: String {
        "\(item.fileName.lowercased())|\(item.fileSizeBytes)"
    }

    private func persistResumePositionThrottled() {
        guard smoothnessConfig.rememberPlaybackPosition else { return }
        guard Date().timeIntervalSince(resumeSavedAt) >= 4.0 else { return }
        resumeSavedAt = Date()
        persistResumePositionIfNeeded()
    }

    private func persistResumePositionIfNeeded() {
        guard smoothnessConfig.rememberPlaybackPosition, duration > 30 else { return }
        var map = (UserDefaults.standard.dictionary(forKey: Self.resumeStorageKey) as? [String: Double]) ?? [:]
        if currentTime > 5 && currentTime < (duration - 15) {
            map[resumeKey] = currentTime
        } else if currentTime >= (duration - 15) {
            map.removeValue(forKey: resumeKey)
        }
        if map.count > 80 {
            let keys = Array(map.keys).prefix(map.count - 80)
            for k in keys { map.removeValue(forKey: k) }
        }
        UserDefaults.standard.set(map, forKey: Self.resumeStorageKey)
    }

    private func loadSavedPosition() -> Double? {
        let map = UserDefaults.standard.dictionary(forKey: Self.resumeStorageKey) as? [String: Double]
        return map?[resumeKey]
    }

    private func clearSavedPosition() {
        var map = (UserDefaults.standard.dictionary(forKey: Self.resumeStorageKey) as? [String: Double]) ?? [:]
        map.removeValue(forKey: resumeKey)
        UserDefaults.standard.set(map, forKey: Self.resumeStorageKey)
    }

    static func formatTimestamp(_ totalSeconds: Double) -> String {
        guard totalSeconds.isFinite && totalSeconds >= 0 else { return "00:00" }
        let sec = Int(totalSeconds)
        let h = sec / 3600
        let m = (sec % 3600) / 60
        let s = sec % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: - Surface vidéo AVPlayerLayer native sans barre bloquante

private final class OUTPlayerContainerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        guard let layer = self.layer as? AVPlayerLayer else {
            fatalError("Expected AVPlayerLayer")
        }
        return layer
    }
}

private struct OUTAVPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let videoGravity: AVLayerVideoGravity

    func makeUIView(context: Context) -> OUTPlayerContainerView {
        let view = OUTPlayerContainerView()
        view.backgroundColor = .black
        view.playerLayer.player = player
        view.playerLayer.videoGravity = videoGravity
        return view
    }

    func updateUIView(_ uiView: OUTPlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        if uiView.playerLayer.videoGravity != videoGravity {
            uiView.playerLayer.videoGravity = videoGravity
        }
    }
}

#if canImport(VLCKitSPM)
private final class OUTVLCPlayerDelegateProxy: NSObject, VLCMediaPlayerDelegate {
    var onStateChanged: ((VLCMediaPlayer) -> Void)?
    var onTimeChanged: ((VLCMediaPlayer) -> Void)?

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        guard let player = aNotification.object as? VLCMediaPlayer else { return }
        onStateChanged?(player)
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        guard let player = aNotification.object as? VLCMediaPlayer else { return }
        onTimeChanged?(player)
    }
}

private final class OUTVLCContainerView: UIView {
    let drawableHostView = UIView()
    var gravityMode: VideoGravityMode = .fit {
        didSet { setNeedsLayout() }
    }
    weak var mediaPlayer: VLCMediaPlayer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        drawableHostView.backgroundColor = .black
        addSubview(drawableHostView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = self.bounds
        guard bounds.width > 0 && bounds.height > 0 else { return }

        guard gravityMode == .fill,
              let size = mediaPlayer?.videoSize,
              size.width > 0 && size.height > 0 else {
            drawableHostView.frame = bounds
            return
        }

        let scale = max(bounds.width / size.width, bounds.height / size.height)
        let targetW = size.width * scale
        let targetH = size.height * scale
        drawableHostView.frame = CGRect(
            x: (bounds.width - targetW) / 2.0,
            y: (bounds.height - targetH) / 2.0,
            width: targetW,
            height: targetH
        )
    }
}

private struct OUTVLCPlayerSurfaceView: UIViewRepresentable {
    let player: VLCMediaPlayer
    let gravityMode: VideoGravityMode

    func makeUIView(context: Context) -> OUTVLCContainerView {
        let view = OUTVLCContainerView()
        view.mediaPlayer = player
        view.gravityMode = gravityMode
        player.drawable = view.drawableHostView
        return view
    }

    func updateUIView(_ uiView: OUTVLCContainerView, context: Context) {
        uiView.mediaPlayer = player
        if (player.drawable as? UIView) !== uiView.drawableHostView {
            player.drawable = uiView.drawableHostView
        }
        if uiView.gravityMode != gravityMode {
            uiView.gravityMode = gravityMode
        } else if gravityMode == .fill {
            uiView.setNeedsLayout()
        }
    }
}
#endif

// MARK: - Interface Lecteur Vidéo Cinéma Style Apple TV

@MainActor
struct OUTVideoPlayerView: View {
    let item: OUTVideoPlayerLaunchItem
    @StateObject private var controller: OUTVideoPlayerController
    @Environment(\.dismiss) private var dismiss

    @State private var showControls: Bool = true
    @State private var autoHideWorkItem: DispatchWorkItem?
    @State private var showingSmoothnessSheet: Bool = false
    @State private var showingRemainingTime: Bool = false

    @State private var scrubSliderTime: Double = 0
    @State private var isScrubbing: Bool = false

    @State private var skipRippleSide: SkipSide?
    @State private var skipRippleCount: Int = 0

    private enum SkipSide {
        case backward
        case forward
    }

    init(item: OUTVideoPlayerLaunchItem) {
        self.item = item
        _controller = StateObject(wrappedValue: OUTVideoPlayerController(item: item))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            #if canImport(VLCKitSPM)
            if controller.activeBackend == .vlc {
                OUTVLCPlayerSurfaceView(
                    player: controller.vlcPlayer,
                    gravityMode: controller.videoGravityMode
                )
                .ignoresSafeArea()
            } else {
                OUTAVPlayerLayerView(
                    player: controller.player,
                    videoGravity: controller.videoGravityMode.layerGravity
                )
                .ignoresSafeArea()
            }
            #else
            OUTAVPlayerLayerView(
                player: controller.player,
                videoGravity: controller.videoGravityMode.layerGravity
            )
            .ignoresSafeArea()
            #endif

            if !controller.isControlsLocked {
                gestureLayer
            }

            if let side = skipRippleSide {
                skipFeedbackOverlay(side: side)
            }

            if showControls {
                if controller.isControlsLocked {
                    lockedControlsOverlay
                } else {
                    mainControlsOverlay
                }
            }

            if controller.isPreparingSource || (controller.isBuffering && !isScrubbing && controller.errorMessage == nil) {
                bufferingOverlay
            }

            if let banner = controller.statusBannerMessage {
                VStack {
                    Text(banner)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 64)
                    Spacer()
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }

            if let err = controller.errorMessage {
                errorOverlay(message: err)
            }
        }
        .statusBarHidden(!showControls)
        .sheet(isPresented: $showingSmoothnessSheet) {
            VideoSmoothnessSettingsSheet(controller: controller)
                .presentationDetents([.medium, .large])
        }
        .onAppear {
            controller.startIfNeeded()
            scheduleControlsAutoHide()
        }
        .onDisappear {
            autoHideWorkItem?.cancel()
            controller.shutdown()
        }
    }

    // MARK: - Couche gestes cinéma (Double-tap gauche/droite, Tap simple HUD)

    private var gestureLayer: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        triggerSkip(side: .backward)
                    }
                    .onTapGesture(count: 1) {
                        toggleControlsVisibility()
                    }

                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        triggerSkip(side: .forward)
                    }
                    .onTapGesture(count: 1) {
                        toggleControlsVisibility()
                    }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
    }

    // MARK: - HUD Principal

    private var mainControlsOverlay: some View {
        VStack(spacing: 0) {
            topHUD
            Spacer()
            centerTransportHUD
            Spacer()
            bottomTimelineHUD
        }
        .background(
            LinearGradient(
                colors: [
                    Color.black.opacity(0.68),
                    Color.black.opacity(0.15),
                    Color.black.opacity(0.75)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
        )
        .transition(.opacity)
    }

    private var topHUD: some View {
        HStack(spacing: 10) {
            Button {
                controller.shutdown()
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.16), in: Circle())
            }
            .buttonStyle(TactileScaleButtonStyle())

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if !controller.sourceBadgeText.isEmpty {
                        Text(controller.sourceBadgeText)
                    }
                    if controller.isP2PStream {
                        Text("· \(controller.connectedPeersCount) pair(s)")
                        if controller.streamSpeedBytesPerSec > 0 {
                            Text("· \(OUTFormatters.formatSpeed(controller.streamSpeedBytesPerSec))")
                        }
                    } else if controller.bufferedSecondsAhead > 0 {
                        Text("· Tampon \(Int(controller.bufferedSecondsAhead)) s")
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.78))
            }

            Spacer()

            Button {
                showingSmoothnessSheet = true
                cancelAutoHide()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: controller.smoothnessConfig.preset.symbolName)
                    Text(
                        controller.smoothnessConfig.preset == .custom
                            ? "\(Int(controller.smoothnessConfig.forwardBufferSeconds)) s"
                            : controller.smoothnessConfig.preset.rawValue
                    )
                    .lineLimit(1)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.16), in: Capsule())
            }
            .buttonStyle(TactileScaleButtonStyle())

            Button {
                controller.cycleVideoGravity()
                scheduleControlsAutoHide()
            } label: {
                Image(systemName: controller.videoGravityMode.symbolName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.16), in: Circle())
            }
            .buttonStyle(TactileScaleButtonStyle())
            .accessibilityLabel("Format d'écran")

            Button {
                controller.isControlsLocked = true
                AppHaptics.selection()
            } label: {
                Image(systemName: "lock.open.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.16), in: Circle())
            }
            .buttonStyle(TactileScaleButtonStyle())
            .accessibilityLabel("Verrouiller l'écran")
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private var centerTransportHUD: some View {
        HStack(spacing: 24) {
            Button {
                controller.seekRelative(seconds: -30)
                scheduleControlsAutoHide()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "gobackward.30")
                        .font(.title2.weight(.semibold))
                    Text("-30s")
                        .font(.caption2.monospacedDigit())
                }
                .foregroundStyle(Color.white.opacity(0.9))
                .frame(width: 48, height: 48)
            }
            .buttonStyle(TactileScaleButtonStyle())

            Button {
                triggerSkip(side: .backward)
            } label: {
                Image(systemName: skipSymbolName(forward: false, step: controller.smoothnessConfig.skipStepSeconds))
                    .font(.title.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: 52, height: 52)
            }
            .buttonStyle(TactileScaleButtonStyle())

            Button {
                controller.togglePlayPause()
                scheduleControlsAutoHide()
            } label: {
                Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 68, height: 68)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 1))
            }
            .buttonStyle(TactileScaleButtonStyle())

            Button {
                triggerSkip(side: .forward)
            } label: {
                Image(systemName: skipSymbolName(forward: true, step: controller.smoothnessConfig.skipStepSeconds))
                    .font(.title.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: 52, height: 52)
            }
            .buttonStyle(TactileScaleButtonStyle())

            Button {
                controller.seekRelative(seconds: 30)
                scheduleControlsAutoHide()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "goforward.30")
                        .font(.title2.weight(.semibold))
                    Text("+30s")
                        .font(.caption2.monospacedDigit())
                }
                .foregroundStyle(Color.white.opacity(0.9))
                .frame(width: 48, height: 48)
            }
            .buttonStyle(TactileScaleButtonStyle())
        }
    }

    private var bottomTimelineHUD: some View {
        VStack(spacing: 12) {
            timelineScrubberView
            quickControlsStrip
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 22)
    }

    private var timelineScrubberView: some View {
        let effectiveDuration = max(1.0, controller.duration)
        let displayedTime = isScrubbing ? scrubSliderTime : controller.currentTime

        return VStack(spacing: 6) {
            Slider(
                value: Binding(
                    get: { isScrubbing ? scrubSliderTime : controller.currentTime },
                    set: { newVal in
                        isScrubbing = true
                        scrubSliderTime = newVal
                        cancelAutoHide()
                    }
                ),
                in: 0.0...effectiveDuration,
                onEditingChanged: { editing in
                    if !editing {
                        controller.seek(toSeconds: scrubSliderTime)
                        isScrubbing = false
                        scheduleControlsAutoHide()
                    }
                }
            )
            .tint(.white)

            HStack {
                Text(OUTVideoPlayerController.formatTimestamp(displayedTime))
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(Color.white)

                Spacer()

                if controller.bufferedSecondsAhead > 0 {
                    Text("Tampon +\(Int(controller.bufferedSecondsAhead)) s")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.68))
                }

                Spacer()

                Button {
                    showingRemainingTime.toggle()
                } label: {
                    Text(
                        showingRemainingTime
                            ? "-\(OUTVideoPlayerController.formatTimestamp(max(0.0, controller.duration - displayedTime)))"
                            : OUTVideoPlayerController.formatTimestamp(controller.duration)
                    )
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(Color.white.opacity(0.85))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var quickControlsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                speedMenuButton

                Button {
                    let target: Float = controller.playbackRate >= 2.0 ? 1.0 : 2.0
                    controller.setPlaybackRate(target)
                    scheduleControlsAutoHide()
                } label: {
                    Label(controller.playbackRate >= 2.0 ? "Normal 1x" : "Avance 2x", systemImage: "forward.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(controller.playbackRate >= 2.0 ? Color.black : Color.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            controller.playbackRate >= 2.0 ? Color.yellow : Color.white.opacity(0.16),
                            in: Capsule()
                        )
                }
                .buttonStyle(TactileScaleButtonStyle())

                Button {
                    controller.boostAndStabilizeBuffer()
                    scheduleControlsAutoHide()
                } label: {
                    Label("Stabiliser connexion", systemImage: "bolt.horizontal.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.indigo.opacity(0.65), in: Capsule())
                }
                .buttonStyle(TactileScaleButtonStyle())

                Button {
                    showingSmoothnessSheet = true
                    cancelAutoHide()
                } label: {
                    Label("Options & Fluidité", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.16), in: Capsule())
                }
                .buttonStyle(TactileScaleButtonStyle())

                if !controller.audioOptions.isEmpty || !controller.subtitleOptions.isEmpty {
                    tracksMenuButton
                }

                if let url = controller.resolvedMediaURL {
                    ShareLink(item: url) {
                        Label("VLC / Partager", systemImage: "square.and.arrow.up")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.16), in: Capsule())
                    }
                }
            }
        }
    }

    private var speedMenuButton: some View {
        let speeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0]
        return Menu {
            ForEach(speeds, id: \.self) { rate in
                Button {
                    controller.setPlaybackRate(rate)
                    scheduleControlsAutoHide()
                } label: {
                    if controller.playbackRate == rate {
                        Label(OUTVideoPlayerController.formatRateText(rate), systemImage: "checkmark")
                    } else {
                        Text(OUTVideoPlayerController.formatRateText(rate))
                    }
                }
            }
        } label: {
            Label("Vitesse \(OUTVideoPlayerController.formatRateText(controller.playbackRate))", systemImage: "gauge.with.dots.needle.67percent")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.16), in: Capsule())
        }
    }

    private var tracksMenuButton: some View {
        Menu {
            if !controller.audioOptions.isEmpty {
                Section("Piste Audio") {
                    ForEach(controller.audioOptions) { opt in
                        Button {
                            controller.selectAudioTrack(index: opt.id)
                        } label: {
                            if controller.selectedAudioIndex == opt.id {
                                Label(opt.displayName, systemImage: "checkmark")
                            } else {
                                Text(opt.displayName)
                            }
                        }
                    }
                }
            }
            if !controller.subtitleOptions.isEmpty {
                Section("Sous-titres") {
                    Button {
                        controller.selectSubtitleTrack(index: nil)
                    } label: {
                        if controller.selectedSubtitleIndex == nil {
                            Label("Désactivés", systemImage: "checkmark")
                        } else {
                            Text("Désactivés")
                        }
                    }
                    ForEach(controller.subtitleOptions) { opt in
                        Button {
                            controller.selectSubtitleTrack(index: opt.id)
                        } label: {
                            if controller.selectedSubtitleIndex == opt.id {
                                Label(opt.displayName, systemImage: "checkmark")
                            } else {
                                Text(opt.displayName)
                            }
                        }
                    }
                }
            }
        } label: {
            Label("Audio / ST", systemImage: "captions.bubble")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.16), in: Capsule())
        }
    }

    // MARK: - Écrans secondaires

    private var lockedControlsOverlay: some View {
        VStack {
            HStack {
                Spacer()
                Button {
                    controller.isControlsLocked = false
                    scheduleControlsAutoHide()
                    AppHaptics.selection()
                } label: {
                    Label("Déverrouiller", systemImage: "lock.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(TactileScaleButtonStyle())
            }
            .padding(.top, 18)
            .padding(.horizontal, 16)
            Spacer()
        }
    }

    private var bufferingOverlay: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
                .tint(.white)

            Text(controller.isPreparingSource ? controller.preparingStatus : "Mise en mémoire tampon...")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.white)
                .multilineTextAlignment(.center)

            if controller.isP2PStream && controller.streamSpeedBytesPerSec > 0 {
                Text("\(controller.connectedPeersCount) pair(s) · \(OUTFormatters.formatSpeed(controller.streamSpeedBytesPerSec))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.75))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .allowsHitTesting(false)
    }

    private func skipFeedbackOverlay(side: SkipSide) -> some View {
        HStack {
            if side == .forward {
                Spacer()
            }
            VStack(spacing: 6) {
                Image(systemName: skipSymbolName(forward: side == .forward, step: controller.smoothnessConfig.skipStepSeconds))
                    .font(.system(size: 30, weight: .bold))
                Text("\(side == .backward ? "-" : "+")\(skipRippleCount * controller.smoothnessConfig.skipStepSeconds) s")
                    .font(.caption.monospacedDigit().weight(.bold))
            }
            .foregroundStyle(Color.white)
            .padding(24)
            .background(Color.black.opacity(0.55), in: Circle())
            .padding(.horizontal, 36)
            if side == .backward {
                Spacer()
            }
        }
        .allowsHitTesting(false)
    }

    private func errorOverlay(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(Color.orange)

            Text("Lecture impossible")
                .font(.headline)
                .foregroundStyle(Color.white)

            Text(message)
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.82))
                .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                if let url = controller.resolvedMediaURL {
                    ShareLink(item: url) {
                        Label("Ouvrir dans VLC / Partager", systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("Fermer") {
                    controller.shutdown()
                    dismiss()
                }
                .buttonStyle(.bordered)
                .tint(.white)
            }
        }
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(24)
    }

    // MARK: - Helpers gestes HUD

    private func skipSymbolName(forward: Bool, step: Int) -> String {
        let base = forward ? "goforward" : "gobackward"
        switch step {
        case 5, 10, 15, 30, 45, 60:
            return "\(base).\(step)"
        default:
            return "\(base).10"
        }
    }

    private func triggerSkip(side: SkipSide) {
        let step = Double(controller.smoothnessConfig.skipStepSeconds)
        controller.seekRelative(seconds: side == .backward ? -step : step)
        if skipRippleSide == side {
            skipRippleCount += 1
        } else {
            skipRippleSide = side
            skipRippleCount = 1
        }
        scheduleControlsAutoHide()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            if skipRippleSide == side {
                skipRippleSide = nil
                skipRippleCount = 0
            }
        }
    }

    private func toggleControlsVisibility() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls.toggle()
        }
        if showControls {
            scheduleControlsAutoHide()
        } else {
            cancelAutoHide()
        }
    }

    private func scheduleControlsAutoHide() {
        autoHideWorkItem?.cancel()
        let work = DispatchWorkItem {
            if controller.isPlaying && !isScrubbing && !showingSmoothnessSheet {
                withAnimation(.easeInOut(duration: 0.25)) {
                    showControls = false
                }
            }
        }
        autoHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: work)
    }

    private func cancelAutoHide() {
        autoHideWorkItem?.cancel()
    }
}

// MARK: - Feuille Options Fluidité de connexion & Avance rapide

struct VideoSmoothnessSettingsSheet: View {
    @ObservedObject var controller: OUTVideoPlayerController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                presetsSection
                networkSection
                fastForwardSection
            }
            .navigationTitle("Fluidité & Lecture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Terminer") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private var presetsSection: some View {
        let presets: [StreamFluidityPreset] = [.fastStart, .balanced, .antiStutter, .dataSaver]
        return Section("Profils de fluidité connexion") {
            ForEach(presets) { preset in
                let isSelected = controller.smoothnessConfig.preset == preset
                Button {
                    controller.applyPreset(preset)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: preset.symbolName)
                            .font(.title3)
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            .frame(width: 28)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.rawValue)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(preset.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
            }
        }
    }

    private var networkSection: some View {
        Section("Réglages avancés de connexion") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Mémoire tampon (Buffer)")
                    Spacer()
                    Text("\(Int(controller.smoothnessConfig.forwardBufferSeconds)) secondes")
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.indigo)
                }
                Slider(
                    value: Binding(
                        get: { controller.smoothnessConfig.forwardBufferSeconds },
                        set: { val in
                            controller.smoothnessConfig.preset = .custom
                            controller.smoothnessConfig.forwardBufferSeconds = val
                        }
                    ),
                    in: 2.0...90.0,
                    step: 1.0
                )
            }

            Picker(
                "Limite de débit",
                selection: Binding(
                    get: { controller.smoothnessConfig.peakBitRateMbps },
                    set: { val in
                        controller.smoothnessConfig.preset = .custom
                        controller.smoothnessConfig.peakBitRateMbps = val
                    }
                )
            ) {
                Text("Illimité (Qualité max)").tag(0.0)
                Text("15 Mbps (HD fluide)").tag(15.0)
                Text("8 Mbps (Équilibré)").tag(8.0)
                Text("4 Mbps (Connexion moyenne)").tag(4.0)
                Text("2 Mbps (Connexion très faible)").tag(2.0)
            }

            Toggle(
                "Précharger pendant la pause",
                isOn: Binding(
                    get: { controller.smoothnessConfig.preloadWhilePaused },
                    set: { val in
                        controller.smoothnessConfig.preset = .custom
                        controller.smoothnessConfig.preloadWhilePaused = val
                    }
                )
            )

            Toggle(
                "Attendre un tampon sûr (anti-micro-coupures)",
                isOn: Binding(
                    get: { controller.smoothnessConfig.automaticallyWaitsToMinimizeStalling },
                    set: { val in
                        controller.smoothnessConfig.preset = .custom
                        controller.smoothnessConfig.automaticallyWaitsToMinimizeStalling = val
                    }
                )
            )

            Picker(
                "Connexions P2P simultanées",
                selection: Binding(
                    get: { controller.smoothnessConfig.p2pPeerWorkers },
                    set: { val in
                        controller.smoothnessConfig.preset = .custom
                        controller.smoothnessConfig.p2pPeerWorkers = val
                    }
                )
            ) {
                Text("10 pairs (Léger)").tag(10)
                Text("14 pairs (Standard)").tag(14)
                Text("20 pairs (Turbo)").tag(20)
            }
        }
    }

    private var fastForwardSection: some View {
        Section("Avance rapide & Confort") {
            Picker(
                "Pas du double-tap / avance rapide",
                selection: Binding(
                    get: { controller.smoothnessConfig.skipStepSeconds },
                    set: { controller.smoothnessConfig.skipStepSeconds = $0 }
                )
            ) {
                Text("5 secondes").tag(5)
                Text("10 secondes").tag(10)
                Text("15 secondes").tag(15)
                Text("30 secondes").tag(30)
                Text("60 secondes").tag(60)
            }

            Picker(
                "Vitesse de lecture",
                selection: Binding(
                    get: { controller.playbackRate },
                    set: { controller.setPlaybackRate($0) }
                )
            ) {
                Text("0.5x").tag(Float(0.5))
                Text("0.75x").tag(Float(0.75))
                Text("1.0x (Normal)").tag(Float(1.0))
                Text("1.25x").tag(Float(1.25))
                Text("1.5x").tag(Float(1.5))
                Text("2.0x").tag(Float(2.0))
                Text("3.0x").tag(Float(3.0))
                Text("4.0x").tag(Float(4.0))
            }

            Toggle(
                "Reprendre la lecture au dernier point",
                isOn: Binding(
                    get: { controller.smoothnessConfig.rememberPlaybackPosition },
                    set: { controller.smoothnessConfig.rememberPlaybackPosition = $0 }
                )
            )
        }
    }
}
