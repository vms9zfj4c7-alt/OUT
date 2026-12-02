import AVFoundation
import AVKit
import Combine
import Foundation
import SwiftUI
import UIKit

// MARK: - Identification des fichiers vidéo & Profils de fluidité réseau

enum OUTVideoFormatSupport {
    static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "avi", "webm", "ts", "m2ts", "flv", "wmv", "mpg", "mpeg", "3gp", "m3u8"
    ]

    static let nativeAVPlayerExtensions: Set<String> = [
        "mp4", "m4v", "mov", "ts", "3gp", "m3u8"
    ]

    static func isVideoExtension(_ ext: String) -> Bool {
        videoExtensions.contains(ext.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased())
    }

    static func isLikelyNonNativeContainer(_ ext: String) -> Bool {
        let clean = ext.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return isVideoExtension(clean) && !nativeAVPlayerExtensions.contains(clean)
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
    @Published private(set) var isBoostHoldActive: Bool = false
    @Published var videoGravityMode: VideoGravityMode = .fit
    @Published var isControlsLocked: Bool = false

    @Published private(set) var sourceBadgeText: String = ""
    @Published private(set) var streamSpeedBytesPerSec: Double = 0
    @Published private(set) var connectedPeersCount: Int = 0
    @Published private(set) var isP2PStream: Bool = false
    @Published private(set) var statusBannerMessage: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var resolvedMediaURL: URL?

    @Published private(set) var audioOptions: [MediaTrackChoice] = []
    @Published private(set) var subtitleOptions: [MediaTrackChoice] = []
    @Published var selectedAudioIndex: Int? = nil
    @Published var selectedSubtitleIndex: Int? = nil

    struct MediaTrackChoice: Identifiable, Hashable {
        let id: Int
        let displayName: String
        let option: AVMediaSelectionOption
    }

    let player = AVPlayer()
    private let item: OUTVideoPlayerLaunchItem

    private var p2pSession: DirectTorrentEngine.P2PVideoStreamSession?
    private var startupTask: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?
    private var periodicTimeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var bufferEmptyObservation: NSKeyValueObservation?
    private var keepUpObservation: NSKeyValueObservation?
    private var rangesObservation: NSKeyValueObservation?
    private var waitReasonObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?

    private var resumeSavedAt: Date = .distantPast
    private var rateBeforeBoost: Float = 1.0
    private var didStart = false

    init(item: OUTVideoPlayerLaunchItem) {
        self.item = item
        self.smoothnessConfig = VideoStreamSmoothnessConfig.load()
        configureAudioSession()
    }

    deinit {
        startupTask?.cancel()
        telemetryTask?.cancel()
        p2pSession?.stop()
    }

    func startIfNeeded() {
        guard !didStart else { return }
        didStart = true
        startupTask = Task { [weak self] in
            await self?.prepareAndPlay()
        }
    }

    func shutdown() {
        persistResumePositionIfNeeded()
        startupTask?.cancel()
        telemetryTask?.cancel()
        if let token = periodicTimeObserver {
            player.removeTimeObserver(token)
            periodicTimeObserver = nil
        }
        statusObservation?.invalidate()
        bufferEmptyObservation?.invalidate()
        keepUpObservation?.invalidate()
        rangesObservation?.invalidate()
        waitReasonObservation?.invalidate()
        timeControlObservation?.invalidate()
        if let endObserver = endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
        p2pSession?.stop()
        p2pSession = nil
    }

    // MARK: - Contrôles lecture & Avance rapide

    func togglePlayPause() {
        if isPlaying {
            player.pause()
        } else {
            if duration > 0 && currentTime >= duration - 1.0 {
                seek(toSeconds: 0)
            }
            player.playImmediately(atRate: playbackRate)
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
        let cm = CMTime(seconds: clamped, preferredTimescale: 600)
        let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
        currentTime = clamped
        player.seek(to: cm, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshBufferedEstimate()
            }
        }
    }

    func setPlaybackRate(_ newRate: Float) {
        playbackRate = newRate
        if isPlaying {
            player.rate = newRate
        }
        showTemporaryBanner("Vitesse \(formatRate(newRate))")
        AppHaptics.selection()
    }

    func beginFastForwardBoost() {
        guard !isBoostHoldActive else { return }
        rateBeforeBoost = playbackRate
        isBoostHoldActive = true
        let boosted: Float = playbackRate >= 2.0 ? 3.0 : 2.0
        playbackRate = boosted
        if !isPlaying {
            player.playImmediately(atRate: boosted)
        } else {
            player.rate = boosted
        }
        AppHaptics.light()
    }

    func endFastForwardBoost() {
        guard isBoostHoldActive else { return }
        isBoostHoldActive = false
        playbackRate = rateBeforeBoost
        if isPlaying {
            player.rate = rateBeforeBoost
        }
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
        seek(toSeconds: resumeAt)
        if !isPlaying {
            player.playImmediately(atRate: playbackRate)
        } else {
            player.rate = playbackRate
        }
        showTemporaryBanner("Tampon optimisé (\(Int(next.forwardBufferSeconds)) s)")
        AppHaptics.success()
    }

    func selectAudioTrack(index: Int) {
        guard let item = player.currentItem,
              let choice = audioOptions.first(where: { $0.id == index }) else {
            return
        }
        Task {
            if let group = try? await item.asset.loadMediaSelectionGroup(for: .audible) {
                item.select(choice.option, in: group)
                selectedAudioIndex = index
            }
        }
    }

    func selectSubtitleTrack(index: Int?) {
        guard let item = player.currentItem else { return }
        Task {
            if let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) {
                if let index = index, let choice = subtitleOptions.first(where: { $0.id == index }) {
                    item.select(choice.option, in: group)
                    selectedSubtitleIndex = index
                } else {
                    item.select(nil, in: group)
                    selectedSubtitleIndex = nil
                }
            }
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
                self.p2pSession = session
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
        if let raw = manifest?.rawTorrentData {
            return raw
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
        } else if let hash = manifest?.infoHash {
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

        throw TorrentToolError.invalidTorrentFormat("Données torrent introuvables pour streamer cette vidéo.")
    }

    private func startPlayer(with url: URL, isLocalFile: Bool) {
        resolvedMediaURL = url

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
        loadMediaTracks(from: asset)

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

    private func attachObservers(for playerItem: AVPlayerItem) {
        if let token = periodicTimeObserver {
            player.removeTimeObserver(token)
        }
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        periodicTimeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let sec = time.seconds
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
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch observed.status {
                case .readyToPlay:
                    self.isPreparingSource = false
                    if observed.duration.seconds.isFinite && observed.duration.seconds > 0 {
                        self.duration = observed.duration.seconds
                    }
                    self.loadMediaTracks(from: observed.asset)
                case .failed:
                    self.isPreparingSource = false
                    self.isBuffering = false
                    let ext = (self.item.fileName as NSString).pathExtension.lowercased()
                    let rawErr = observed.error?.localizedDescription ?? "Format ou connexion incompatible."
                    if OUTVideoFormatSupport.isLikelyNonNativeContainer(ext) {
                        self.errorMessage = "iOS ne lit pas nativement les conteneurs .\(ext.uppercased()) (\(rawErr)). Utilisez un fichier .MP4/.MOV ou ouvrez-le via Partager dans VLC / Infuse."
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
            Task { @MainActor [weak self] in
                self?.isBuffering = observed.isPlaybackBufferEmpty
            }
        }

        keepUpObservation = playerItem.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                if observed.isPlaybackLikelyToKeepUp {
                    self?.isBuffering = false
                }
            }
        }

        rangesObservation = playerItem.observe(\.loadedTimeRanges, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshBufferedEstimate()
            }
        }

        timeControlObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] p, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch p.timeControlStatus {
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
            forName: .AVPlayerItemDidPlayToEndTime,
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
        telemetryTask?.cancel()
        telemetryTask = Task { [weak self] in
            while !Task.isCancelled {
                let stats = await session.telemetry()
                await MainActor.run {
                    guard let self else { return }
                    self.streamSpeedBytesPerSec = stats.speedBytesPerSec
                    self.connectedPeersCount = stats.activePeers
                    if self.isPreparingSource {
                        if stats.activePeers > 0 {
                            self.preparingStatus = "Flux P2P actif · \(stats.activePeers) pair(s) · Mise en tampon..."
                        } else {
                            self.preparingStatus = "Recherche de pairs P2P (Trackers & DHT)..."
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: 900_000_000)
            }
        }
    }

    private func loadMediaTracks(from asset: AVAsset) {
        Task {
            if let audioGroup = try? await asset.loadMediaSelectionGroup(for: .audible) {
                var list: [MediaTrackChoice] = []
                for (i, opt) in audioGroup.options.enumerated() {
                    let name = opt.displayName
                    list.append(MediaTrackChoice(id: i, displayName: name, option: opt))
                }
                let selected = player.currentItem?.currentMediaSelection.selectedMediaOption(in: audioGroup)
                await MainActor.run {
                    self.audioOptions = list
                    self.selectedAudioIndex = list.first(where: { $0.option == selected })?.id
                }
            }
            if let subGroup = try? await asset.loadMediaSelectionGroup(for: .legible) {
                var list: [MediaTrackChoice] = []
                for (i, opt) in subGroup.options.enumerated() {
                    list.append(MediaTrackChoice(id: i, displayName: opt.displayName, option: opt))
                }
                let selected = player.currentItem?.currentMediaSelection.selectedMediaOption(in: subGroup)
                await MainActor.run {
                    self.subtitleOptions = list
                    self.selectedSubtitleIndex = list.first(where: { $0.option == selected })?.id
                }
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
        try? session.setCategory(.playback, mode: .moviePlayback, options: [.allowAirPlay])
        try? session.setActive(true)
    }

    private func showTemporaryBanner(_ text: String) {
        statusBannerMessage = text
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run {
                if self?.statusBannerMessage == text {
                    self?.statusBannerMessage = nil
                }
            }
        }
    }

    private func formatRate(_ r: Float) -> String {
        if r == Float(Int(r)) {
            return "\(Int(r))x"
        }
        return String(format: "%.2gx", r)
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

private struct OUTAVPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let videoGravity: AVLayerVideoGravity

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.backgroundColor = .black
        view.playerLayer.player = player
        view.playerLayer.videoGravity = videoGravity
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        if uiView.playerLayer.videoGravity != videoGravity {
            uiView.playerLayer.videoGravity = videoGravity
        }
    }

    final class PlayerContainerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer {
            guard let layer = self.layer as? AVPlayerLayer else {
                fatalError("Expected AVPlayerLayer")
            }
            return layer
        }
    }
}

// MARK: - Interface Lecteur Vidéo Cinéma Style Apple TV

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

            OUTAVPlayerLayerView(
                player: controller.player,
                videoGravity: controller.videoGravityMode.layerGravity
            )
            .ignoresSafeArea()

            // Zones gestuelles : double-tap gauche (-10s) / droite (+10s), tap simple HUD, maintien x2
            if !controller.isControlsLocked {
                gestureLayer
            }

            // Halo visuel avance / recul rapide
            if let side = skipRippleSide {
                skipFeedbackOverlay(side: side)
            }

            // HUD principal
            if showControls {
                if controller.isControlsLocked {
                    lockedControlsOverlay
                } else {
                    mainControlsOverlay
                }
            }

            // Indicateur chargement / P2P buffer initial
            if controller.isPreparingSource || (controller.isBuffering && !isScrubbing && controller.errorMessage == nil) {
                bufferingOverlay
            }

            // Bandeau temporaire (vitesse / fluidité / reprise)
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

            // Erreur lecture / codec avec partage rapide VLC / Infuse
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

    // MARK: - Couche gestes cinéma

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
                    .onLongPressGesture(minimumDuration: 0.35, perform: {}, onPressingChanged: { pressing in
                        if pressing {
                            controller.beginFastForwardBoost()
                        } else {
                            controller.endFastForwardBoost()
                        }
                    })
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

            // Bouton Fluidité / Connexion temps réel
            Button {
                showingSmoothnessSheet = true
                cancelAutoHide()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: controller.smoothnessConfig.preset.symbolName)
                    Text(controller.smoothnessConfig.preset == .custom ? "\(Int(controller.smoothnessConfig.forwardBufferSeconds)) s" : controller.smoothnessConfig.preset.rawValue)
                        .lineLimit(1)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.16), in: Capsule())
            }
            .buttonStyle(TactileScaleButtonStyle())

            // Format d'image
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

            // Verrouillage tactile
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
                VStack(spacing: 3) {
                    Image(systemName: "gobackward.\(controller.smoothnessConfig.skipStepSeconds)")
                        .font(.title.weight(.semibold))
                }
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
                VStack(spacing: 3) {
                    Image(systemName: "goforward.\(controller.smoothnessConfig.skipStepSeconds)")
                        .font(.title.weight(.semibold))
                }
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
            // Barre temporelle avec jauge de tampon en arrière-plan
            VStack(spacing: 6) {
                let effectiveDuration = max(1, controller.duration)
                let displayedTime = isScrubbing ? scrubSliderTime : controller.currentTime

                Slider(
                    value: Binding(
                        get: { isScrubbing ? scrubSliderTime : controller.currentTime },
                        set: { newVal in
                            isScrubbing = true
                            scrubSliderTime = newVal
                            cancelAutoHide()
                        }
                    ),
                    in: 0...effectiveDuration,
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

                    if controller.isBoostHoldActive {
                        Label("Avance rapide \(formatRateText(controller.playbackRate))", systemImage: "forward.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.yellow)
                    } else if controller.bufferedSecondsAhead > 0 {
                        Text("Tampon +\(Int(controller.bufferedSecondsAhead)) s")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.68))
                    }

                    Spacer()

                    Button {
                        showingRemainingTime.toggle()
                    } label: {
                        Text(showingRemainingTime
                             ? "-\(OUTVideoPlayerController.formatTimestamp(max(0, controller.duration - displayedTime)))"
                             : OUTVideoPlayerController.formatTimestamp(controller.duration))
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(Color.white.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                }
            }

            // Barre d'options rapides : Vitesse, Boost Fluidité, Pistes Audio/ST, Partager
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    Menu {
                        ForEach([Float(0.5), 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0], id: \.self) { rate in
                            Button {
                                controller.setPlaybackRate(rate)
                                scheduleControlsAutoHide()
                            } label: {
                                if controller.playbackRate == rate {
                                    Label(formatRateText(rate), systemImage: "checkmark")
                                } else {
                                    Text(formatRateText(rate))
                                }
                            }
                        }
                    } label: {
                        Label("Vitesse \(formatRateText(controller.playbackRate))", systemImage: "gauge.with.dots.needle.67percent")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.16), in: Capsule())
                    }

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
        .padding(.horizontal, 16)
        .padding(.bottom, 22)
    }

    // MARK: - Écrans secondaires (Verrouillé / Chargement / Erreur / Double-Tap Feedback)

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
                Image(systemName: side == .backward ? "gobackward.\(controller.smoothnessConfig.skipStepSeconds)" : "goforward.\(controller.smoothnessConfig.skipStepSeconds)")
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
        let item = DispatchWorkItem {
            if controller.isPlaying && !isScrubbing && !showingSmoothnessSheet {
                withAnimation(.easeInOut(duration: 0.25)) {
                    showControls = false
                }
            }
        }
        autoHideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: item)
    }

    private func cancelAutoHide() {
        autoHideWorkItem?.cancel()
    }

    private func formatRateText(_ rate: Float) -> String {
        if rate == Float(Int(rate)) {
            return "\(Int(rate))x"
        }
        return String(format: "%.2gx", rate)
    }
}

// MARK: - Feuille Options Fluidité de connexion & Avance rapide

struct VideoSmoothnessSettingsSheet: View {
    @ObservedObject var controller: OUTVideoPlayerController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach([StreamFluidityPreset.fastStart, .balanced, .antiStutter, .dataSaver]) { preset in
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
                } header: {
                    Text("Profils de fluidité connexion")
                }

                Section {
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
                            in: 2...90,
                            step: 1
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
                } header: {
                    Text("Réglages avancés de connexion")
                }

                Section {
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

                    Picker("Vitesse de lecture", selection: Binding(
                        get: { controller.playbackRate },
                        set: { controller.setPlaybackRate($0) }
                    )) {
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
                } header: {
                    Text("Avance rapide & Confort")
                }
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
}
