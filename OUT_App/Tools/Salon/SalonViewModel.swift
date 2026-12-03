import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum SalonViewPhase: Equatable {
    case lobby
    case waiting(roomCode: String, status: SalonMemberStatus)
    case activeRoom(roomCode: String)
}

struct SalonFeedEntry: Identifiable, Equatable {
    var id: String { transferId }
    let transferId: String
    let roomCode: String
    let serverTransfer: SalonTransfer?
    let cachedItem: SalonCachedItem?
    let sortTimeMs: TimeInterval

    var kind: SalonTransferKind { cachedItem?.kind ?? serverTransfer?.kind ?? .text }
    var title: String {
        let t = cachedItem?.title ?? serverTransfer?.title ?? ""
        if !t.isEmpty { return t }
        let f = cachedItem?.fileName ?? serverTransfer?.fileName ?? ""
        return f.isEmpty ? "Élément partagé" : f
    }
    var fileName: String { cachedItem?.fileName ?? serverTransfer?.fileName ?? "" }
    var mimeType: String { cachedItem?.mimeType ?? serverTransfer?.mimeType ?? "application/octet-stream" }
    var language: String { cachedItem?.language ?? serverTransfer?.language ?? "texte" }
    var textBody: String { cachedItem?.textBody ?? serverTransfer?.textBody ?? "" }
    var byteSize: Int64 { cachedItem?.byteSize ?? serverTransfer?.byteSize ?? 0 }
    var senderUid: String { cachedItem?.senderUid ?? serverTransfer?.senderUid ?? "" }
    var senderName: String { cachedItem?.senderName ?? serverTransfer?.senderName ?? "Appareil" }
}

@MainActor
final class SalonViewModel: ObservableObject {
    private static let configStorageKey = "out.salon.firebase.config.v1"
    private static let authStorageKey = "out.salon.auth.session.v1"
    private static let displayNameStorageKey = "out.salon.displayName.v1"
    private static let codeAlphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
    private static let chunkRawBytes = 420 * 1024
    private static let maxFileBytes: Int64 = 20 * 1024 * 1024
    private static let maxTextChars = 250_000
    private static let activePeerWindowSec: TimeInterval = 80
    private static let staleHostWindowSec: TimeInterval = 125

    @Published private(set) var config: SalonFirebaseConfig?
    @Published private(set) var authUID: String?
    @Published var displayName: String {
        didSet {
            let trimmed = String(displayName.prefix(40))
            if trimmed != displayName {
                displayName = trimmed
                return
            }
            UserDefaults.standard.set(trimmed, forKey: Self.displayNameStorageKey)
        }
    }

    @Published private(set) var viewPhase: SalonViewPhase = .lobby
    @Published private(set) var activeRoom: SalonRoom?
    @Published private(set) var members: [SalonMember] = []
    @Published private(set) var serverTransfers: [SalonTransfer] = []
    @Published private(set) var cachedItems: [SalonCachedItem] = []
    @Published private(set) var archiveItems: [SalonCachedItem] = []

    @Published private(set) var isBusy = false
    @Published private(set) var uploadProgressText: String?
    @Published private(set) var uploadProgressFraction: Double = 0
    @Published private(set) var downloadProgressById: [String: String] = [:]

    @Published var statusNotice: String?
    @Published var errorMessage: String?
    @Published var activeVideoPlayerItem: OUTVideoPlayerLaunchItem?

    private let client = SalonFirebaseClient()
    let cacheStore = SalonCacheStore()
    let localFilesService: LocalFilesService

    private var pollingTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var processingTransferIds: Set<String> = []
    private var purgedAttemptedIds: Set<String> = []
    private var noticeTask: Task<Void, Never>?

    init(localFilesService: LocalFilesService) {
        self.localFilesService = localFilesService
        let savedName = UserDefaults.standard.string(forKey: Self.displayNameStorageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.displayName = savedName.isEmpty ? String(UIDevice.current.name.prefix(40)) : savedName

        if let data = UserDefaults.standard.data(forKey: Self.configStorageKey),
           let cfg = try? JSONDecoder().decode(SalonFirebaseConfig.self, from: data) {
            self.config = cfg
        } else {
            self.config = SalonFirebaseConfig.defaultOUTSite
        }
        if let authData = UserDefaults.standard.data(forKey: Self.authStorageKey),
           let savedAuth = try? JSONDecoder().decode(SalonAuthSession.self, from: authData) {
            self.client.restoreAuthSession(savedAuth)
            self.authUID = savedAuth.uid
        }
        self.archiveItems = cacheStore.loadAll()
    }

    var isConfigured: Bool { config != nil }

    var currentRoomCode: String? {
        switch viewPhase {
        case .lobby: return nil
        case .waiting(let code, _): return code
        case .activeRoom(let code): return code
        }
    }

    var isHost: Bool {
        guard let room = activeRoom, let uid = authUID else { return false }
        return room.hostUid == uid
    }

    var pendingMembers: [SalonMember] {
        members.filter { $0.status == .pending }
    }

    var approvedMembers: [SalonMember] {
        members.filter { $0.status == .approved }
    }

    var feedEntries: [SalonFeedEntry] {
        guard let roomCode = currentRoomCode else { return [] }
        var map: [String: SalonFeedEntry] = [:]

        for item in cachedItems {
            map[item.transferId] = SalonFeedEntry(
                transferId: item.transferId,
                roomCode: roomCode,
                serverTransfer: nil,
                cachedItem: item,
                sortTimeMs: item.createdAtMs
            )
        }
        for srv in serverTransfers {
            let existing = map[srv.id]
            let tsMs = (srv.createdAt?.timeIntervalSince1970 ?? (existing?.sortTimeMs ?? Date().timeIntervalSince1970 * 1000.0) / 1000.0) * 1000.0
            map[srv.id] = SalonFeedEntry(
                transferId: srv.id,
                roomCode: roomCode,
                serverTransfer: srv,
                cachedItem: existing?.cachedItem,
                sortTimeMs: existing?.cachedItem?.createdAtMs ?? tsMs
            )
        }

        return map.values.sorted { $0.sortTimeMs > $1.sortTimeMs }
    }

    func activeApprovedMemberUIDs(now: Date = Date()) -> [String] {
        let uid = authUID
        return approvedMembers.compactMap { member in
            if member.uid == uid { return member.uid }
            guard let seen = member.lastSeen else { return member.uid }
            return now.timeIntervalSince(seen) <= Self.activePeerWindowSec ? member.uid : nil
        }
    }

    func isMemberOnline(_ member: SalonMember) -> Bool {
        if member.uid == authUID { return true }
        guard let seen = member.lastSeen else { return true }
        return Date().timeIntervalSince(seen) <= Self.activePeerWindowSec
    }

    func statusBadgeSummary() -> String {
        switch viewPhase {
        case .lobby:
            if let cfg = config {
                return cfg.projectId
            }
            return "Configurer"
        case .waiting(let code, _):
            return "Attente \(code)"
        case .activeRoom(let code):
            return "Salon \(code)"
        }
    }

    // MARK: - Configuration Firebase

    func applyConfig(_ newConfig: SalonFirebaseConfig) async throws {
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }

        if self.config?.projectId != newConfig.projectId {
            client.restoreAuthSession(nil)
            UserDefaults.standard.removeObject(forKey: Self.authStorageKey)
            authUID = nil
        }

        let session = try await client.ensureAuthenticated(config: newConfig)
        self.config = newConfig
        self.authUID = session.uid
        persistConfig(newConfig)
        persistAuth(session)
        showNotice("Connecté à \(newConfig.projectId).")
    }

    func importConfigFromWebURL(_ urlString: String) async throws -> SalonFirebaseConfig {
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        let fetched = try await SalonFirebaseConfig.fetchFromHostingURL(urlString)
        try await applyConfig(fetched)
        return fetched
    }

    func updateWebAppURL(_ rawURL: String) {
        guard var cfg = config else { return }
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.webAppURL = trimmed.isEmpty ? nil : trimmed
        config = cfg
        persistConfig(cfg)
    }

    func resetConfig() {
        leaveLocallyToLobby()
        config = nil
        authUID = nil
        client.restoreAuthSession(nil)
        UserDefaults.standard.removeObject(forKey: Self.configStorageKey)
        UserDefaults.standard.removeObject(forKey: Self.authStorageKey)
        showNotice("Configuration Firebase réinitialisée.")
    }

    private func requireConfigAndAuth() async throws -> (SalonFirebaseConfig, String) {
        guard let cfg = config else {
            throw SalonError.notConfigured
        }
        let session = try await client.ensureAuthenticated(config: cfg)
        if session.uid != authUID {
            authUID = session.uid
        }
        persistAuth(session)
        return (cfg, session.uid)
    }

    // MARK: - Création / Connexion Salon

    func createRoom(named rawName: String) async {
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }

        do {
            let (cfg, uid) = try await requireConfigAndAuth()
            let cleanName = String((rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Salon éphémère" : rawName.trimmingCharacters(in: .whitespacesAndNewlines)).prefix(60))
            let deviceName = cleanDeviceName()

            var chosenCode: String?
            for _ in 0..<8 {
                let candidate = Self.generateRoomCode()
                if try await client.getRoom(config: cfg, code: candidate) == nil {
                    chosenCode = candidate
                    break
                }
            }
            guard let roomCode = chosenCode else {
                throw SalonError.networkFailure("Impossible de réserver un code salon libre.")
            }

            let expires = Date().addingTimeInterval(6 * 3600)
            try await client.createRoom(
                config: cfg,
                code: roomCode,
                roomName: cleanName,
                hostUid: uid,
                expiresAt: expires
            )
            try await client.createOrUpdateSelfMemberOnJoin(
                config: cfg,
                roomCode: roomCode,
                uid: uid,
                displayName: deviceName,
                role: .host,
                status: .approved,
                alreadyExists: false
            )

            await enterActiveRoom(roomCode: roomCode, config: cfg, uid: uid)
            showNotice("Salon \(roomCode) créé.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func joinRoom(rawCode: String) async {
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }

        do {
            let code = Self.normalizeRoomCode(rawCode)
            guard Self.isValidRoomCode(code) else {
                throw SalonError.invalidInput("Saisissez un code valide à 6 caractères.")
            }

            let (cfg, uid) = try await requireConfigAndAuth()
            guard let room = try await client.getRoom(config: cfg, code: code) else {
                throw SalonError.roomNotFound
            }
            if room.status != "open" || (room.expiresAt.map { $0 <= Date() } ?? false) {
                throw SalonError.roomClosedOrExpired
            }

            let deviceName = cleanDeviceName()
            let existingMember = try? await client.getMember(config: cfg, roomCode: code, uid: uid)

            if let existing = existingMember {
                if existing.status == .rejected {
                    activeRoom = room
                    startWaitingLoop(roomCode: code, initialStatus: .rejected, config: cfg, uid: uid)
                    return
                }
                try await client.createOrUpdateSelfMemberOnJoin(
                    config: cfg,
                    roomCode: code,
                    uid: uid,
                    displayName: deviceName,
                    role: existing.role,
                    status: existing.status,
                    alreadyExists: true
                )
                if existing.status == .approved && (room.approvedUids.contains(uid) || room.hostUid == uid) {
                    await enterActiveRoom(roomCode: code, config: cfg, uid: uid)
                    return
                }
            } else {
                try await client.createOrUpdateSelfMemberOnJoin(
                    config: cfg,
                    roomCode: code,
                    uid: uid,
                    displayName: deviceName,
                    role: .guest,
                    status: .pending,
                    alreadyExists: false
                )
            }

            activeRoom = room
            startWaitingLoop(roomCode: code, initialStatus: .pending, config: cfg, uid: uid)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func startWaitingLoop(
        roomCode: String,
        initialStatus: SalonMemberStatus,
        config: SalonFirebaseConfig,
        uid: String
    ) {
        stopBackgroundLoops()
        viewPhase = .waiting(roomCode: roomCode, status: initialStatus)

        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    async let roomFetch = self.client.getRoom(config: config, code: roomCode)
                    async let memberFetch = self.client.getMember(config: config, roomCode: roomCode, uid: uid)
                    let (room, member) = try await (roomFetch, memberFetch)
                    guard !Task.isCancelled else { return }

                    let roomExpired = room?.expiresAt.map { $0 <= Date() } ?? false
                    guard let room, room.status == "open", !roomExpired else {
                        self.leaveLocallyToLobby(clearingRoomCache: roomCode)
                        self.showNotice("Le salon \(roomCode) a été fermé. Tout le cache local a été vidé.")
                        return
                    }
                    self.activeRoom = room

                    guard let member else {
                        self.leaveLocallyToLobby(clearingRoomCache: roomCode)
                        return
                    }
                    if member.status == .approved && (room.approvedUids.contains(uid) || room.hostUid == uid) {
                        await self.enterActiveRoom(roomCode: roomCode, config: config, uid: uid)
                        return
                    }
                    self.viewPhase = .waiting(roomCode: roomCode, status: member.status)
                } catch {
                    // Retry cleanly next tick
                }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            }
        }
    }

    private func enterActiveRoom(roomCode: String, config: SalonFirebaseConfig, uid: String) async {
        stopBackgroundLoops()
        processingTransferIds.removeAll()
        purgedAttemptedIds.removeAll()
        downloadProgressById.removeAll()

        cachedItems = cacheStore.items(forRoom: roomCode)
        viewPhase = .activeRoom(roomCode: roomCode)

        // Synchronisation initiale immédiate
        await syncActiveRoomTick(roomCode: roomCode, config: config, uid: uid)

        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_300_000_000)
                guard !Task.isCancelled, let self else { return }
                await self.syncActiveRoomTick(roomCode: roomCode, config: config, uid: uid)
            }
        }

        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                try? await self.client.sendHeartbeat(
                    config: config,
                    roomCode: roomCode,
                    uid: uid,
                    displayName: self.cleanDeviceName()
                )
                try? await Task.sleep(nanoseconds: 22_000_000_000)
            }
        }
    }

    private func syncActiveRoomTick(roomCode: String, config: SalonFirebaseConfig, uid: String) async {
        guard case .activeRoom(let activeCode) = viewPhase, activeCode == roomCode else { return }

        do {
            let roomOpt = try await client.getRoom(config: config, code: roomCode)
            guard !Task.isCancelled else { return }
            let isExpired = roomOpt?.expiresAt.map { $0 <= Date() } ?? false
            guard let room = roomOpt, room.status == "open", !isExpired else {
                leaveLocallyToLobby(clearingRoomCache: roomCode)
                showNotice("Salon \(roomCode) fermé. Tout le cache local a été vidé.")
                return
            }
            activeRoom = room

            if room.hostUid != uid && !room.approvedUids.contains(uid) {
                leaveLocallyToLobby(clearingRoomCache: roomCode)
                errorMessage = "Votre accès à ce salon a été retiré par l'hôte. Le cache local du salon a été vidé."
                return
            }

            async let fetchedMembers = client.listMembers(config: config, roomCode: roomCode)
            async let fetchedTransfers = client.listTransfers(config: config, roomCode: roomCode)
            let (newMembers, newTransfers) = try await (fetchedMembers, fetchedTransfers)
            guard !Task.isCancelled else { return }

            members = newMembers

            let newIds = Set(newTransfers.map(\.id))
            for oldTr in serverTransfers where !newIds.contains(oldTr.id) {
                cacheStore.markPurged(roomCode: roomCode, transferId: oldTr.id)
            }
            serverTransfers = newTransfers
            cachedItems = cacheStore.items(forRoom: roomCode)

            for tr in newTransfers where tr.ready {
                await processIncomingTransfer(tr, roomCode: roomCode, config: config, uid: uid)
            }
        } catch {
            // Keep smooth loop even on transient network dropouts
        }
    }

    // MARK: - Actions Hôte & Départ

    func approveMember(_ member: SalonMember) async {
        guard let cfg = config, let code = currentRoomCode, isHost else { return }
        do {
            try await client.approveMember(config: cfg, roomCode: code, candidateUid: member.uid)
            await refreshCurrentRoomOnce()
            showNotice("\(member.displayName) validé.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func rejectMember(_ member: SalonMember) async {
        guard let cfg = config, let code = currentRoomCode, isHost else { return }
        do {
            try await client.rejectMember(config: cfg, roomCode: code, candidateUid: member.uid)
            await refreshCurrentRoomOnce()
            showNotice("\(member.displayName) refusé.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func cancelWaiting() async {
        let code = currentRoomCode
        leaveLocallyToLobby(clearingRoomCache: code)
        if let code, let cfg = config, let uid = authUID {
            if let m = try? await client.getMember(config: cfg, roomCode: code, uid: uid), m.status == .pending {
                try? await client.leaveRoom(config: cfg, roomCode: code, uid: uid)
            }
        }
        await reconcileStaleLobbyCaches()
    }

    func leaveRoom() async {
        guard let code = currentRoomCode else {
            leaveLocallyToLobby()
            return
        }
        let cfg = config
        let uid = authUID
        leaveLocallyToLobby(clearingRoomCache: code)

        var purgedWholeRoom = false
        if let cfg, let uid {
            if let freshRoom = try? await client.getRoom(config: cfg, code: code),
               freshRoom.hostUid != uid,
               freshRoom.approvedUids.count == 2,
               freshRoom.approvedUids.contains(uid) {
                let hostOffline = await isHostOffline(config: cfg, roomCode: code, hostUid: freshRoom.hostUid)
                if hostOffline {
                    try? await client.closeAndPurgeRoom(config: cfg, roomCode: code)
                    purgedWholeRoom = true
                } else {
                    try? await client.leaveRoom(config: cfg, roomCode: code, uid: uid)
                }
            } else {
                try? await client.leaveRoom(config: cfg, roomCode: code, uid: uid)
            }
        }
        await reconcileStaleLobbyCaches()
        if purgedWholeRoom {
            showNotice("Tout le monde a quitté le salon \(code). Le serveur et le cache local ont été vidés.")
        } else {
            showNotice("Vous avez quitté le salon \(code). Le cache local du salon a été vidé.")
        }
    }

    func closeAndPurgeRoom() async {
        guard let code = currentRoomCode, let cfg = config, isHost else { return }
        isBusy = true
        defer { isBusy = false }
        leaveLocallyToLobby(clearingRoomCache: code)
        try? await client.closeAndPurgeRoom(config: cfg, roomCode: code)
        await reconcileStaleLobbyCaches()
        showNotice("Salon \(code) fermé. Le serveur et tout le cache local ont été vidés.")
    }

    func reconcileStaleLobbyCaches() async {
        guard viewPhase == .lobby, let cfg = config else { return }
        let roomCodes = cacheStore.allCachedRoomCodes()
        guard !roomCodes.isEmpty else {
            archiveItems = []
            return
        }

        let uid: String
        if let existing = authUID {
            uid = existing
        } else if let session = try? await client.ensureAuthenticated(config: cfg) {
            uid = session.uid
            authUID = session.uid
            persistAuth(session)
        } else {
            return
        }

        for cachedCode in roomCodes {
            if let room = try? await client.getRoom(config: cfg, code: cachedCode) {
                let expired = room.expiresAt.map { $0 <= Date() } ?? false
                let closedOrRemoved = room.status != "open" || expired || (room.hostUid != uid && !room.approvedUids.contains(uid))
                if closedOrRemoved {
                    if room.hostUid == uid {
                        try? await client.closeAndPurgeRoom(config: cfg, roomCode: cachedCode)
                    }
                    cacheStore.clearRoom(cachedCode)
                    continue
                }

                // En accueil : l'ancien salon abandonné doit être proprement nettoyé.
                if room.hostUid == uid {
                    if room.approvedUids.count <= 1 {
                        try? await client.closeAndPurgeRoom(config: cfg, roomCode: cachedCode)
                    }
                    cacheStore.clearRoom(cachedCode)
                } else {
                    if room.approvedUids.count == 2 && room.approvedUids.contains(uid),
                       await isHostOffline(config: cfg, roomCode: cachedCode, hostUid: room.hostUid) {
                        try? await client.closeAndPurgeRoom(config: cfg, roomCode: cachedCode)
                    } else {
                        try? await client.leaveRoom(config: cfg, roomCode: cachedCode, uid: uid)
                    }
                    cacheStore.clearRoom(cachedCode)
                }
            } else {
                // Salon inexistant ou déjà purgé côté serveur
                cacheStore.clearRoom(cachedCode)
            }
        }
        archiveItems = cacheStore.loadAll()
    }

    private func isHostOffline(config: SalonFirebaseConfig, roomCode: String, hostUid: String) async -> Bool {
        guard let hostMember = try? await client.getMember(config: config, roomCode: roomCode, uid: hostUid) else {
            return true
        }
        guard let seen = hostMember.lastSeen else {
            return false
        }
        return Date().timeIntervalSince(seen) > Self.staleHostWindowSec
    }

    private func leaveLocallyToLobby(clearingRoomCache roomToClear: String? = nil) {
        stopBackgroundLoops()
        processingTransferIds.removeAll()
        purgedAttemptedIds.removeAll()
        if let code = roomToClear {
            cacheStore.clearRoom(code)
            if activeVideoPlayerItem != nil {
                activeVideoPlayerItem = nil
            }
        }
        viewPhase = .lobby
        activeRoom = nil
        members = []
        serverTransfers = []
        cachedItems = []
        uploadProgressText = nil
        uploadProgressFraction = 0
        downloadProgressById.removeAll()
        archiveItems = cacheStore.loadAll()
    }

    private func stopBackgroundLoops() {
        pollingTask?.cancel()
        pollingTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
    }

    private func refreshCurrentRoomOnce() async {
        guard let cfg = config, let uid = authUID, let code = currentRoomCode else { return }
        await syncActiveRoomTick(roomCode: code, config: cfg, uid: uid)
    }

    // MARK: - Envoi Texte / Code / Fichiers

    func sendTextOrCode(kind: SalonTransferKind, title rawTitle: String, language: String, body: String) async -> Bool {
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty else {
            errorMessage = "Saisissez un contenu avant d'envoyer."
            return false
        }
        guard body.count <= Self.maxTextChars else {
            errorMessage = "Contenu trop long (max \(Self.maxTextChars) caractères)."
            return false
        }
        guard let code = currentRoomCode else { return false }

        isBusy = true
        errorMessage = nil
        defer { isBusy = false }

        do {
            let (cfg, uid) = try await requireConfigAndAuth()
            let cleanLang = kind == .code ? (language.isEmpty ? "texte" : String(language.prefix(40))) : "texte"
            let cleanTitle = String((rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (kind == .code ? "Code (\(cleanLang))" : "Texte partagé")
                : rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)).prefix(120))
            let fileName = kind == .code && !rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? String(rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
                : ""
            let transferId = Self.generateTransferId()
            let senderName = cleanDeviceName()
            let byteSize = Int64(body.utf8.count)
            let nowMs = Date().timeIntervalSince1970 * 1000.0
            let recipients = intendedRecipientUIDs(senderUid: uid)

            _ = try cacheStore.save(
                roomCode: code,
                transferId: transferId,
                kind: kind,
                title: cleanTitle,
                fileName: fileName,
                mimeType: "text/plain;charset=utf-8",
                language: cleanLang,
                byteSize: byteSize,
                senderUid: uid,
                senderName: senderName,
                textBody: body,
                fileData: nil,
                createdAtMs: nowMs,
                purgedFromServer: false
            )
            cachedItems = cacheStore.items(forRoom: code)

            try await client.createTransfer(
                config: cfg,
                roomCode: code,
                transferId: transferId,
                senderUid: uid,
                senderName: senderName,
                kind: kind,
                title: cleanTitle,
                fileName: fileName,
                mimeType: "text/plain;charset=utf-8",
                language: cleanLang,
                textBody: body,
                byteSize: byteSize,
                chunkCount: 0,
                ready: true,
                recipientUids: recipients,
                expiresAt: Date().addingTimeInterval(45 * 60)
            )
            await refreshCurrentRoomOnce()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func sendFile(at url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
            if let size = values?.fileSize, Int64(size) > Self.maxFileBytes {
                throw SalonError.fileTooLarge("Le fichier dépasse la limite de 20 Mo.")
            }
            let data = try Data(contentsOf: url)
            let mime = values?.contentType?.preferredMIMEType ?? Self.inferMimeType(for: url.pathExtension)
            await sendFileData(data, fileName: url.lastPathComponent, mimeType: mime)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func sendFileData(_ data: Data, fileName rawName: String, mimeType rawMime: String) async {
        guard !data.isEmpty else {
            errorMessage = "Le fichier est vide."
            return
        }
        guard Int64(data.count) <= Self.maxFileBytes else {
            errorMessage = "Le fichier dépasse la limite de 20 Mo."
            return
        }
        guard let code = currentRoomCode else { return }

        let safeName = String((rawName.isEmpty ? "fichier.bin" : rawName).prefix(160))
        let safeMime = String((rawMime.isEmpty ? "application/octet-stream" : rawMime).prefix(100))
        let chunkCount = max(1, Int(ceil(Double(data.count) / Double(Self.chunkRawBytes))))
        guard chunkCount <= 60 else {
            errorMessage = "Trop de segments pour ce fichier."
            return
        }

        isBusy = true
        errorMessage = nil
        uploadProgressFraction = 0
        uploadProgressText = "Préparation de \(safeName)..."
        defer {
            isBusy = false
            uploadProgressText = nil
        }

        do {
            let (cfg, uid) = try await requireConfigAndAuth()
            let transferId = Self.generateTransferId()
            let senderName = cleanDeviceName()
            let nowMs = Date().timeIntervalSince1970 * 1000.0
            let recipients = intendedRecipientUIDs(senderUid: uid)

            _ = try cacheStore.save(
                roomCode: code,
                transferId: transferId,
                kind: .file,
                title: safeName,
                fileName: safeName,
                mimeType: safeMime,
                language: "texte",
                byteSize: Int64(data.count),
                senderUid: uid,
                senderName: senderName,
                textBody: "",
                fileData: data,
                createdAtMs: nowMs,
                purgedFromServer: false
            )
            cachedItems = cacheStore.items(forRoom: code)

            try await client.createTransfer(
                config: cfg,
                roomCode: code,
                transferId: transferId,
                senderUid: uid,
                senderName: senderName,
                kind: .file,
                title: safeName,
                fileName: safeName,
                mimeType: safeMime,
                language: "texte",
                textBody: "",
                byteSize: Int64(data.count),
                chunkCount: chunkCount,
                ready: false,
                recipientUids: recipients,
                expiresAt: Date().addingTimeInterval(45 * 60)
            )

            for idx in 0..<chunkCount {
                let start = idx * Self.chunkRawBytes
                let end = min(start + Self.chunkRawBytes, data.count)
                let sliceB64 = data[start..<end].base64EncodedString()
                uploadProgressText = "Envoi de \(safeName) (\(idx + 1)/\(chunkCount))"
                uploadProgressFraction = Double(idx) / Double(chunkCount)
                try await client.uploadChunk(
                    config: cfg,
                    roomCode: code,
                    transferId: transferId,
                    index: idx,
                    base64Data: sliceB64
                )
            }

            try await client.markTransferReady(config: cfg, roomCode: code, transferId: transferId)
            uploadProgressFraction = 1.0
            await refreshCurrentRoomOnce()
            showNotice("\(safeName) envoyé.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Réception, Cache & Purge Automatique

    private func processIncomingTransfer(
        _ transfer: SalonTransfer,
        roomCode: String,
        config: SalonFirebaseConfig,
        uid: String
    ) async {
        guard !processingTransferIds.contains(transfer.id) else { return }

        let existing = cacheStore.item(roomCode: roomCode, transferId: transfer.id)
        let alreadyAcked = transfer.ackedBy.contains(uid)

        if existing != nil {
            if !alreadyAcked {
                processingTransferIds.insert(transfer.id)
                defer { processingTransferIds.remove(transfer.id) }
                if let updated = try? await client.ackTransfer(
                    config: config,
                    roomCode: roomCode,
                    transferId: transfer.id,
                    uid: uid
                ) {
                    await maybePurgeIfComplete(updated, roomCode: roomCode, config: config, uid: uid)
                }
            } else {
                await maybePurgeIfComplete(transfer, roomCode: roomCode, config: config, uid: uid)
            }
            return
        }

        processingTransferIds.insert(transfer.id)
        defer { processingTransferIds.remove(transfer.id) }

        do {
            var binaryData: Data? = nil
            if transfer.kind == .file {
                downloadProgressById[transfer.id] = "Téléchargement des segments..."
                let chunks = try await client.listChunks(config: config, roomCode: roomCode, transferId: transfer.id)
                guard chunks.count >= transfer.chunkCount else {
                    downloadProgressById.removeValue(forKey: transfer.id)
                    return
                }
                var assembled = Data()
                assembled.reserveCapacity(Int(transfer.byteSize))
                for ch in chunks {
                    if let decoded = Data(base64Encoded: ch.data) {
                        assembled.append(decoded)
                    }
                }
                binaryData = assembled
                downloadProgressById.removeValue(forKey: transfer.id)
            }

            let createdMs = (transfer.createdAt?.timeIntervalSince1970 ?? Date().timeIntervalSince1970) * 1000.0
            _ = try cacheStore.save(
                roomCode: roomCode,
                transferId: transfer.id,
                kind: transfer.kind,
                title: transfer.title,
                fileName: transfer.fileName,
                mimeType: transfer.mimeType,
                language: transfer.language,
                byteSize: transfer.byteSize,
                senderUid: transfer.senderUid,
                senderName: transfer.senderName,
                textBody: transfer.textBody,
                fileData: binaryData,
                createdAtMs: createdMs,
                purgedFromServer: false
            )
            cachedItems = cacheStore.items(forRoom: roomCode)

            if let updated = try await client.ackTransfer(
                config: config,
                roomCode: roomCode,
                transferId: transfer.id,
                uid: uid
            ) {
                await maybePurgeIfComplete(updated, roomCode: roomCode, config: config, uid: uid)
            }
        } catch {
            downloadProgressById.removeValue(forKey: transfer.id)
        }
    }

    private func isTransferReadyToPurge(_ transfer: SalonTransfer, uid: String) -> Bool {
        guard transfer.ready else { return false }
        let acked = Set(transfer.ackedBy)
        let activeUids = activeApprovedMemberUIDs()
        let approvedSet = Set(activeRoom?.approvedUids ?? [])

        let intendedCovered = !transfer.recipientUids.isEmpty && transfer.recipientUids.allSatisfy { acked.contains($0) }
        let stillApprovedIntended = transfer.recipientUids.filter { approvedSet.contains($0) }
        let remainingIntendedCovered = stillApprovedIntended.count >= 2 && stillApprovedIntended.allSatisfy { acked.contains($0) }
        let activeCovered = activeUids.allSatisfy { acked.contains($0) }
        let canForce = isHost || transfer.senderUid == uid

        return acked.count >= 2 && activeCovered && (intendedCovered || (canForce && remainingIntendedCovered))
    }

    private func maybePurgeIfComplete(
        _ transfer: SalonTransfer,
        roomCode: String,
        config: SalonFirebaseConfig,
        uid: String
    ) async {
        guard !purgedAttemptedIds.contains(transfer.id),
              isTransferReadyToPurge(transfer, uid: uid),
              cacheStore.item(roomCode: roomCode, transferId: transfer.id) != nil else {
            return
        }
        purgedAttemptedIds.insert(transfer.id)
        await client.purgeTransferDocs(
            config: config,
            roomCode: roomCode,
            transferId: transfer.id,
            chunkCount: transfer.chunkCount
        )
        cacheStore.markPurged(roomCode: roomCode, transferId: transfer.id)
        cachedItems = cacheStore.items(forRoom: roomCode)
        serverTransfers.removeAll { $0.id == transfer.id }
    }

    // MARK: - Actions sur les éléments reçus (Copie, Coffre OUT, Lecteur Vidéo MKV, Purge)

    func copyText(_ text: String, label: String = "Contenu copié.") {
        UIPasteboard.general.string = text
        AppHaptics.success()
        showNotice(label)
    }

    func copyInviteLink(for roomCode: String) {
        if let base = config?.normalizedWebAppBaseURL,
           var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) {
            comps.queryItems = [URLQueryItem(name: "code", value: roomCode)]
            if let full = comps.url?.absoluteString {
                UIPasteboard.general.string = full
                AppHaptics.success()
                showNotice("Lien d'invitation copié.")
                return
            }
        }
        UIPasteboard.general.string = roomCode
        AppHaptics.success()
        showNotice("Code \(roomCode) copié.")
    }

    func cachedFileURL(for entry: SalonFeedEntry) -> URL? {
        guard let item = entry.cachedItem else { return nil }
        return cacheStore.fileURL(for: item)
    }

    func cachedFileURL(for item: SalonCachedItem) -> URL? {
        cacheStore.fileURL(for: item)
    }

    func canPlayInVideoPlayer(fileName: String) -> Bool {
        let ext = (fileName as NSString).pathExtension.lowercased()
        return OUTVideoFormatSupport.isVideoExtension(ext)
    }

    func openVideoFromEntry(_ entry: SalonFeedEntry) {
        guard let url = cachedFileURL(for: entry) else { return }
        activeVideoPlayerItem = OUTVideoPlayerLaunchItem(
            title: entry.title,
            fileName: entry.fileName.isEmpty ? entry.title : entry.fileName,
            fileSizeBytes: entry.byteSize,
            source: .direct(url: url, isLocalFile: true, sourceLabel: "Cache Salon")
        )
    }

    func openVideoFromArchive(_ item: SalonCachedItem) {
        guard let url = cacheStore.fileURL(for: item) else { return }
        activeVideoPlayerItem = OUTVideoPlayerLaunchItem(
            title: item.title,
            fileName: item.fileName.isEmpty ? item.title : item.fileName,
            fileSizeBytes: item.byteSize,
            source: .direct(url: url, isLocalFile: true, sourceLabel: "Cache Salon")
        )
    }

    func saveToLocalVault(_ entry: SalonFeedEntry) {
        if let cached = entry.cachedItem {
            saveCachedItemToLocalVault(cached)
            return
        }
        guard let data = entry.textBody.data(using: .utf8) else { return }
        writeToLocalVault(data: data, preferredName: defaultExportName(for: entry))
    }

    func saveCachedItemToLocalVault(_ item: SalonCachedItem) {
        if let srcURL = cacheStore.fileURL(for: item),
           let data = try? Data(contentsOf: srcURL) {
            let name = item.fileName.isEmpty ? item.title : item.fileName
            writeToLocalVault(data: data, preferredName: name)
        } else if !item.textBody.isEmpty, let data = item.textBody.data(using: .utf8) {
            let ext = item.kind == .code ? defaultExtension(for: item.language) : "txt"
            let base = item.fileName.isEmpty ? item.title : item.fileName
            let finalName = base.contains(".") ? base : "\(base).\(ext)"
            writeToLocalVault(data: data, preferredName: finalName)
        }
    }

    private func writeToLocalVault(data: Data, preferredName: String) {
        let sanitized = preferredName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let dest = uniqueVaultDestination(for: sanitized.isEmpty ? "salon_partage.bin" : sanitized)
        do {
            try data.write(to: dest, options: .atomic)
            localFilesService.refresh()
            AppHaptics.success()
            showNotice("Enregistré dans Fichiers OUT : \(dest.lastPathComponent)")
        } catch {
            errorMessage = "Impossible d'enregistrer dans le coffre : \(error.localizedDescription)"
        }
    }

    private func uniqueVaultDestination(for fileName: String) -> URL {
        let dir = localFilesService.rootDirectory
        let ext = (fileName as NSString).pathExtension
        let stem = (fileName as NSString).deletingPathExtension
        var candidate = dir.appendingPathComponent(fileName)
        var counter = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let suffixName = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            candidate = dir.appendingPathComponent(suffixName)
            counter += 1
        }
        return candidate
    }

    func purgeServerEntry(_ entry: SalonFeedEntry) async {
        guard let cfg = config, let srv = entry.serverTransfer else { return }
        await client.purgeTransferDocs(
            config: cfg,
            roomCode: entry.roomCode,
            transferId: srv.id,
            chunkCount: srv.chunkCount
        )
        cacheStore.markPurged(roomCode: entry.roomCode, transferId: srv.id)
        serverTransfers.removeAll { $0.id == srv.id }
        cachedItems = cacheStore.items(forRoom: entry.roomCode)
        showNotice("Élément supprimé du serveur.")
    }

    func deleteCachedEntry(roomCode: String, transferId: String) {
        cacheStore.delete(roomCode: roomCode, transferId: transferId)
        if let current = currentRoomCode, current == roomCode {
            cachedItems = cacheStore.items(forRoom: current)
        }
        archiveItems = cacheStore.loadAll()
    }

    func clearCurrentRoomCache() {
        guard let code = currentRoomCode else { return }
        cacheStore.clearRoom(code)
        cachedItems = []
        archiveItems = cacheStore.loadAll()
        showNotice("Cache local du salon vidé.")
    }

    func clearAllLocalCache() {
        cacheStore.clearAll()
        cachedItems = []
        archiveItems = []
        showNotice("Tout le cache local a été effacé.")
    }

    // MARK: - Helpers

    private func intendedRecipientUIDs(senderUid: String) -> [String] {
        var set = Set(activeApprovedMemberUIDs())
        set.insert(senderUid)
        return Array(set.prefix(25))
    }

    private func cleanDeviceName() -> String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return String((trimmed.isEmpty ? UIDevice.current.name : trimmed).prefix(40))
    }

    private func persistConfig(_ cfg: SalonFirebaseConfig) {
        if let data = try? JSONEncoder().encode(cfg) {
            UserDefaults.standard.set(data, forKey: Self.configStorageKey)
        }
    }

    private func persistAuth(_ session: SalonAuthSession) {
        if let data = try? JSONEncoder().encode(session) {
            UserDefaults.standard.set(data, forKey: Self.authStorageKey)
        }
    }

    private func showNotice(_ message: String) {
        statusNotice = message
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled && self?.statusNotice == message {
                self?.statusNotice = nil
            }
        }
    }

    private func defaultExportName(for entry: SalonFeedEntry) -> String {
        if !entry.fileName.isEmpty { return entry.fileName }
        let ext = entry.kind == .code ? defaultExtension(for: entry.language) : "txt"
        return entry.title.contains(".") ? entry.title : "\(entry.title).\(ext)"
    }

    private func defaultExtension(for lang: String) -> String {
        switch lang.lowercased() {
        case "javascript": return "js"
        case "typescript": return "ts"
        case "python": return "py"
        case "swift": return "swift"
        case "html": return "html"
        case "css": return "css"
        case "json": return "json"
        case "bash": return "sh"
        case "sql": return "sql"
        case "c": return "cpp"
        default: return "txt"
        }
    }

    static func normalizeRoomCode(_ raw: String) -> String {
        let allowed = Set("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let upper = raw.uppercased().filter { allowed.contains($0) }
        return String(upper.prefix(6))
    }

    static func isValidRoomCode(_ code: String) -> Bool {
        guard code.count == 6 else { return false }
        let allowed = Set("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
        return code.allSatisfy { allowed.contains($0) }
    }

    static func generateRoomCode() -> String {
        String((0..<6).compactMap { _ in codeAlphabet.randomElement() })
    }

    static func generateTransferId() -> String {
        "tr_ios_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(20))"
    }

    static func inferMimeType(for ext: String) -> String {
        if let utType = UTType(filenameExtension: ext), let mime = utType.preferredMIMEType {
            return mime
        }
        switch ext.lowercased() {
        case "mkv": return "video/x-matroska"
        case "webm": return "video/webm"
        case "avi": return "video/x-msvideo"
        default: return "application/octet-stream"
        }
    }
}
