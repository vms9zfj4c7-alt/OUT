import Foundation
import Network

/// Continuation thread-safe garantie à usage unique (évite tout crash en cas de timeout + erreur simultanés).
private final class OneShotContinuation<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(throwing: error)
    }
}

private final class TCPConnectStateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var fastFailItem: DispatchWorkItem?
    private var lastWaitError: NWError?

    func recordWaiting(_ error: NWError) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        lastWaitError = error
        return fastFailItem == nil
    }

    func setFastFail(_ item: DispatchWorkItem) {
        lock.lock()
        fastFailItem?.cancel()
        fastFailItem = item
        lock.unlock()
    }

    func cancelFastFail() {
        lock.lock()
        let item = fastFailItem
        fastFailItem = nil
        lock.unlock()
        item?.cancel()
    }

    func consumeLastWaitError() -> NWError? {
        lock.lock()
        defer { lock.unlock() }
        return lastWaitError
    }
}

/// Jeton d'annulation hors-actor permettant d'interrompre immédiatement un transfert en cours.
final class FTPTransferCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var activeDataConnection: NWConnection?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func attach(connection: NWConnection) {
        lock.lock()
        let alreadyCancelled = cancelled
        activeDataConnection = connection
        lock.unlock()
        if alreadyCancelled {
            connection.cancel()
        }
    }

    func detach() {
        lock.lock()
        activeDataConnection = nil
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let conn = activeDataConnection
        activeDataConnection = nil
        lock.unlock()
        conn?.cancel()
    }
}

private struct NWReceiveResult: Sendable {
    let data: Data
    let isEOF: Bool
}

struct FTPReply {
    let code: Int
    let message: String
    let lines: [String]

    var isPositivePreliminary: Bool { (100...199).contains(code) }
    var isPositiveCompletion: Bool { (200...299).contains(code) }
    var isPositiveIntermediate: Bool { (300...399).contains(code) }
}

/// Pipeline d'envoi TCP à fenêtre glissante (blocs de 128 Ko, jusqu'à 8 en vol, envoi groupé) sans attente par bloc.
private final class FTPUploadPipeline: @unchecked Sendable {
    private let connection: NWConnection
    private let fileHandle: FileHandle
    private let ioQueue: DispatchQueue
    private let totalBytes: Int64?
    private let cancellationToken: FTPTransferCancellationToken
    private let onProgress: @Sendable (Int64, Int64?) -> Void
    private let continuation: OneShotContinuation<Void>

    private let chunkSize = 131_072
    private let maxInFlight = 8
    private var inFlight = 0
    private var reachedEOF = false
    private var finished = false
    private var sentBytes: Int64 = 0
    private var lastProgressEmit = CFAbsoluteTimeGetCurrent()

    init(
        connection: NWConnection,
        fileHandle: FileHandle,
        ioQueue: DispatchQueue,
        totalBytes: Int64?,
        cancellationToken: FTPTransferCancellationToken,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void,
        continuation: OneShotContinuation<Void>
    ) {
        self.connection = connection
        self.fileHandle = fileHandle
        self.ioQueue = ioQueue
        self.totalBytes = totalBytes
        self.cancellationToken = cancellationToken
        self.onProgress = onProgress
        self.continuation = continuation
    }

    func start() {
        ioQueue.async {
            self.onProgress(0, self.totalBytes)
            self.pump()
        }
    }

    private func pump() {
        var pendingFailure: Error?
        var shouldSendEOF = false

        connection.batch {
            while inFlight < maxInFlight && !reachedEOF && !finished {
                if cancellationToken.isCancelled {
                    pendingFailure = FTPError.transferCancelled
                    break
                }

                let chunk: Data?
                do {
                    chunk = try fileHandle.read(upToCount: chunkSize)
                } catch {
                    pendingFailure = FTPError.fileAccessFailed(error.localizedDescription)
                    break
                }

                guard let data = chunk, !data.isEmpty else {
                    reachedEOF = true
                    if inFlight == 0 {
                        shouldSendEOF = true
                    }
                    break
                }

                inFlight += 1
                let byteCount = Int64(data.count)
                connection.send(content: data, completion: .contentProcessed { error in
                    self.ioQueue.async {
                        guard !self.finished else { return }
                        if let error {
                            self.fail(self.cancellationToken.isCancelled ? FTPError.transferCancelled : FTPError.connectionFailed(error.localizedDescription))
                            return
                        }
                        self.inFlight -= 1
                        self.sentBytes += byteCount
                        let now = CFAbsoluteTimeGetCurrent()
                        if (now - self.lastProgressEmit) >= 0.15 {
                            self.lastProgressEmit = now
                            self.onProgress(self.sentBytes, self.totalBytes)
                        }
                        if self.reachedEOF && self.inFlight == 0 {
                            self.sendEOF()
                        } else {
                            self.pump()
                        }
                    }
                })
            }
        }

        if let pendingFailure {
            fail(pendingFailure)
        } else if shouldSendEOF {
            sendEOF()
        }
    }

    private func sendEOF() {
        guard !finished else { return }
        onProgress(sentBytes, totalBytes)
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { error in
            self.ioQueue.async {
                guard !self.finished else { return }
                self.finished = true
                if let error {
                    self.continuation.resume(throwing: self.cancellationToken.isCancelled ? FTPError.transferCancelled : FTPError.connectionFailed(error.localizedDescription))
                } else {
                    self.continuation.resume(returning: ())
                }
            }
        })
    }

    private func fail(_ error: Error) {
        guard !finished else { return }
        finished = true
        continuation.resume(throwing: error)
    }
}

/// Pipeline de réception TCP à tampon disque de 512 Ko (lectures jusqu'à 512 Ko sans saut de Task par paquet).
private final class FTPDownloadPipeline: @unchecked Sendable {
    private let connection: NWConnection
    private let fileHandle: FileHandle
    private let ioQueue: DispatchQueue
    private let totalSize: Int64?
    private let cancellationToken: FTPTransferCancellationToken
    private let onProgress: @Sendable (Int64, Int64?) -> Void
    private let continuation: OneShotContinuation<Void>

    private let readLength = 524_288
    private let flushThreshold = 524_288
    private var writeBuffer: Data
    private var receivedBytes: Int64 = 0
    private var lastEmit = CFAbsoluteTimeGetCurrent()
    private var finished = false

    init(
        connection: NWConnection,
        fileHandle: FileHandle,
        ioQueue: DispatchQueue,
        totalSize: Int64?,
        cancellationToken: FTPTransferCancellationToken,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void,
        continuation: OneShotContinuation<Void>
    ) {
        self.connection = connection
        self.fileHandle = fileHandle
        self.ioQueue = ioQueue
        self.totalSize = totalSize
        self.cancellationToken = cancellationToken
        self.onProgress = onProgress
        self.continuation = continuation
        var buf = Data()
        buf.reserveCapacity(1_048_576)
        self.writeBuffer = buf
    }

    func start() {
        ioQueue.async {
            self.onProgress(0, self.totalSize)
            self.receiveNext()
        }
    }

    private func receiveNext() {
        guard !finished else { return }
        if cancellationToken.isCancelled {
            fail(FTPError.transferCancelled)
            return
        }

        connection.receive(minimumIncompleteLength: 1, maximumLength: readLength) { data, _, isComplete, error in
            self.ioQueue.async {
                guard !self.finished else { return }
                if self.cancellationToken.isCancelled {
                    self.fail(FTPError.transferCancelled)
                    return
                }

                if let data, !data.isEmpty {
                    self.writeBuffer.append(data)
                    self.receivedBytes += Int64(data.count)
                    if self.writeBuffer.count >= self.flushThreshold {
                        do {
                            try self.fileHandle.write(contentsOf: self.writeBuffer)
                            self.writeBuffer.removeAll(keepingCapacity: true)
                        } catch {
                            self.fail(FTPError.fileAccessFailed(error.localizedDescription))
                            return
                        }
                    }

                    let now = CFAbsoluteTimeGetCurrent()
                    if (now - self.lastEmit) >= 0.08 {
                        self.lastEmit = now
                        self.onProgress(self.receivedBytes, self.totalSize)
                    }
                }

                let isEOFError = error.map { NetworkDiagnostics.isStreamEOFError($0) } ?? false

                if let error, !isEOFError {
                    self.fail(self.cancellationToken.isCancelled ? FTPError.transferCancelled : FTPError.connectionFailed(error.localizedDescription))
                    return
                }

                if isComplete || isEOFError {
                    if !self.writeBuffer.isEmpty {
                        do {
                            try self.fileHandle.write(contentsOf: self.writeBuffer)
                            self.writeBuffer.removeAll(keepingCapacity: true)
                        } catch {
                            self.fail(FTPError.fileAccessFailed(error.localizedDescription))
                            return
                        }
                    }
                    self.finished = true
                    self.onProgress(self.receivedBytes, self.totalSize)
                    self.continuation.resume(returning: ())
                    return
                }

                self.receiveNext()
            }
        }
    }

    private func fail(_ error: Error) {
        guard !finished else { return }
        finished = true
        writeBuffer.removeAll(keepingCapacity: false)
        continuation.resume(throwing: error)
    }
}

/// Client FTP RFC 959 natif en Swift pur basé sur Network.framework (sans dépendance tierce).
actor FTPClient {
    private let networkQueue = DispatchQueue(label: "com.out.app.ftp.network", qos: .userInitiated)
    private var controlConnection: NWConnection?
    private var controlRxBuffer = Data()
    private var activeProfile: FTPServerProfile?
    private var supportsMLSD: Bool = false
    private var currentRemotePath: String = "/"

    private let onLog: @MainActor @Sendable (FTPLogEntry.Direction, String) -> Void

    init(onLog: @escaping @MainActor @Sendable (FTPLogEntry.Direction, String) -> Void) {
        self.onLog = onLog
    }

    // MARK: - Connexion & Session

    func connect(profile: FTPServerProfile) async throws -> String {
        disconnect()

        let cleanHost = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else { throw FTPError.invalidHost }
        guard profile.port > 0 else { throw FTPError.invalidPort }

        await log(.info, "Connexion vers \(cleanHost):\(profile.port)...")

        let conn = try await openTCPConnection(host: cleanHost, port: profile.port, timeout: 14.0, isDataChannel: false)
        self.controlConnection = conn
        self.activeProfile = profile
        self.controlRxBuffer.removeAll(keepingCapacity: true)
        self.supportsMLSD = false

        let greeting = try await readReply()
        guard greeting.code == 220 else {
            disconnect()
            throw FTPError.connectionFailed(greeting.message)
        }

        // Authentification
        let cleanUser = profile.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveUser = cleanUser.isEmpty ? "anonymous" : cleanUser
        let effectivePass = (effectiveUser == "anonymous" && profile.password.isEmpty) ? "out@ios.local" : profile.password

        let userReply = try await sendCommand("USER \(effectiveUser)")
        if userReply.code == 331 {
            let passReply = try await sendCommand("PASS \(effectivePass)", redactedLog: "PASS ****")
            guard passReply.isPositiveCompletion else {
                disconnect()
                throw FTPError.authenticationFailed(passReply.message)
            }
        } else if !userReply.isPositiveCompletion {
            disconnect()
            throw FTPError.authenticationFailed(userReply.message)
        }

        // Mode binaire indispensable pour préserver archives, images et binaires
        let typeReply = try await sendCommand("TYPE I")
        guard typeReply.isPositiveCompletion else {
            disconnect()
            throw FTPError.serverError(typeReply.code, typeReply.message)
        }

        // Dossier initial (uniquement si un sous-dossier spécifique est demandé)
        let requestedInitial = profile.initialPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !requestedInitial.isEmpty && requestedInitial != "." && requestedInitial != "/" {
            _ = try? await sendCommand("CWD \(requestedInitial)")
        }

        if let pwdReply = try? await sendCommand("PWD"),
           pwdReply.code == 257,
           let extracted = parsePWDPath(from: pwdReply.message) {
            currentRemotePath = FTPListingParser.normalizePath(extracted)
        } else {
            currentRemotePath = requestedInitial.isEmpty ? "/" : FTPListingParser.normalizePath(requestedInitial)
        }

        await log(.info, "Session FTP ouverte dans \(currentRemotePath)")
        return currentRemotePath
    }

    func disconnect() {
        controlConnection?.cancel()
        controlConnection = nil
        controlRxBuffer.removeAll(keepingCapacity: true)
        activeProfile = nil
        supportsMLSD = false
        currentRemotePath = "/"
    }

    // MARK: - Exploration & Opérations Dossiers/Fichiers

    func changeDirectory(to path: String) async throws -> String {
        let normalized = FTPListingParser.normalizePath(path)
        let cwdReply = try await sendCommand("CWD \(normalized)")
        guard cwdReply.isPositiveCompletion else {
            throw FTPError.serverError(cwdReply.code, cwdReply.message)
        }
        currentRemotePath = normalized
        return currentRemotePath
    }

    func listDirectory(path: String) async throws -> (resolvedPath: String, items: [FTPItem]) {
        let target = FTPListingParser.normalizePath(path)
        if target != currentRemotePath {
            _ = try await changeDirectory(to: target)
        }

        let rawListing = try await fetchDirectoryListing(command: "LIST")
        let items = FTPListingParser.parse(
            rawListing: rawListing,
            directoryPath: currentRemotePath,
            preferMLSD: false
        )
        return (currentRemotePath, items)
    }

    func searchRecursive(
        query: String,
        rootPath: String,
        maxDirectories: Int = 50,
        maxResults: Int = 250
    ) async throws -> [FTPItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let savedPath = currentRemotePath
        defer {
            // La restauration du dossier courant est effectuée si possible lors des lectures suivantes
        }

        var queue: [String] = [FTPListingParser.normalizePath(rootPath)]
        var visited: Set<String> = []
        var matches: [FTPItem] = []

        while !queue.isEmpty && visited.count < maxDirectories && matches.count < maxResults {
            if Task.isCancelled { break }
            let dir = queue.removeFirst()
            guard visited.insert(dir).inserted else { continue }

            guard let result = try? await listDirectory(path: dir) else { continue }
            for item in result.items {
                if item.name.localizedCaseInsensitiveContains(trimmed) {
                    matches.append(item)
                    if matches.count >= maxResults { break }
                }
                if item.isDirectory && !visited.contains(item.fullPath) {
                    queue.append(item.fullPath)
                }
            }
        }

        if currentRemotePath != savedPath {
            _ = try? await changeDirectory(to: savedPath)
        }

        return matches
    }

    func makeDirectory(name: String, inside parentPath: String) async throws {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        let fullPath = FTPListingParser.joinPath(parentPath, cleanName)
        let reply = try await sendCommand("MKD \(fullPath)")
        guard reply.isPositiveCompletion else {
            throw FTPError.serverError(reply.code, reply.message)
        }
    }

    func renameItem(from oldPath: String, toNewName newName: String) async throws {
        let cleanName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        let parent = FTPListingParser.parentPath(of: oldPath)
        let newPath = FTPListingParser.joinPath(parent, cleanName)

        let rnfr = try await sendCommand("RNFR \(oldPath)")
        guard rnfr.isPositiveIntermediate || rnfr.isPositiveCompletion else {
            throw FTPError.serverError(rnfr.code, rnfr.message)
        }
        let rnto = try await sendCommand("RNTO \(newPath)")
        guard rnto.isPositiveCompletion else {
            throw FTPError.serverError(rnto.code, rnto.message)
        }
    }

    func deleteItem(_ item: FTPItem) async throws {
        let cmd = item.isDirectory ? "RMD \(item.fullPath)" : "DELE \(item.fullPath)"
        let reply = try await sendCommand(cmd)
        guard reply.isPositiveCompletion else {
            throw FTPError.serverError(reply.code, reply.message)
        }
    }

    // MARK: - Transferts Streaming (Download / Upload)

    func downloadFile(
        remotePath: String,
        expectedSize: Int64?,
        destinationTempURL: URL,
        cancellationToken: FTPTransferCancellationToken,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        var totalSize = expectedSize
        if totalSize == nil, let sizeReply = try? await sendCommand("SIZE \(remotePath)"), sizeReply.code == 213 {
            let digits = sizeReply.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if let parsed = Int64(digits) {
                totalSize = parsed
            }
        }

        let dataConn = try await openPassiveDataConnection()
        cancellationToken.attach(connection: dataConn)
        defer {
            cancellationToken.detach()
            dataConn.cancel()
        }

        FileManager.default.createFile(atPath: destinationTempURL.path, contents: nil)
        let fileHandle: FileHandle
        do {
            fileHandle = try FileHandle(forWritingTo: destinationTempURL)
        } catch {
            throw FTPError.fileAccessFailed(error.localizedDescription)
        }
        defer {
            try? fileHandle.close()
        }

        let dataTask = Task<Void, Error> {
            try await receiveToFileHandle(
                connection: dataConn,
                fileHandle: fileHandle,
                totalSize: totalSize,
                cancellationToken: cancellationToken,
                onProgress: onProgress
            )
        }

        do {
            let initReply = try await sendCommand("RETR \(remotePath)")
            guard initReply.isPositivePreliminary || initReply.isPositiveCompletion else {
                dataConn.cancel()
                _ = try? await dataTask.value
                throw FTPError.serverError(initReply.code, initReply.message)
            }

            try await dataTask.value

            if initReply.isPositivePreliminary {
                let doneReply = try await readReply()
                guard doneReply.isPositiveCompletion else {
                    throw FTPError.serverError(doneReply.code, doneReply.message)
                }
            }
        } catch {
            dataConn.cancel()
            dataTask.cancel()
            _ = try? await dataTask.value
            throw error
        }
    }

    func uploadFile(
        localURL: URL,
        remotePath: String,
        totalBytes: Int64?,
        cancellationToken: FTPTransferCancellationToken,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        let fileHandle: FileHandle
        do {
            fileHandle = try FileHandle(forReadingFrom: localURL)
        } catch {
            throw FTPError.fileAccessFailed(error.localizedDescription)
        }
        defer {
            try? fileHandle.close()
        }

        let dataConn = try await openPassiveDataConnection()
        cancellationToken.attach(connection: dataConn)
        defer {
            cancellationToken.detach()
            dataConn.cancel()
        }

        let initReply = try await sendCommand("STOR \(remotePath)")
        guard initReply.isPositivePreliminary || initReply.isPositiveCompletion else {
            throw FTPError.serverError(initReply.code, initReply.message)
        }

        try await streamUploadPipelined(
            connection: dataConn,
            fileHandle: fileHandle,
            totalBytes: totalBytes,
            cancellationToken: cancellationToken,
            onProgress: onProgress
        )

        if initReply.isPositivePreliminary {
            let doneReply = try await readReply()
            guard doneReply.isPositiveCompletion else {
                throw FTPError.serverError(doneReply.code, doneReply.message)
            }
        }
    }

    // MARK: - Méthodes internes protocole & sockets

    private func fetchDirectoryListing(command: String) async throws -> String {
        let dataConn = try await openPassiveDataConnection()
        defer { dataConn.cancel() }

        let collectTask = Task<Data, Error> {
            try await receiveAllData(connection: dataConn)
        }

        do {
            let initReply = try await sendCommand(command)
            guard initReply.isPositivePreliminary || initReply.isPositiveCompletion else {
                dataConn.cancel()
                _ = try? await collectTask.value
                throw FTPError.serverError(initReply.code, initReply.message)
            }

            let rawData = try await collectTask.value

            if initReply.isPositivePreliminary {
                let doneReply = try await readReply()
                guard doneReply.isPositiveCompletion else {
                    throw FTPError.serverError(doneReply.code, doneReply.message)
                }
            }

            if let utf8 = String(data: rawData, encoding: .utf8) {
                return utf8
            }
            return String(data: rawData, encoding: .isoLatin1) ?? String(decoding: rawData, as: UTF8.self)
        } catch {
            dataConn.cancel()
            collectTask.cancel()
            _ = try? await collectTask.value
            throw error
        }
    }

    private func openPassiveDataConnection() async throws -> NWConnection {
        guard let profile = activeProfile else { throw FTPError.notConnected }
        let controlHost = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)

        let pasvReply = try await sendCommand("PASV")
        if pasvReply.code == 227, let parsed = parsePASVResponse(pasvReply.message, controlHost: controlHost, forceControlHost: profile.forceControlHostForPassive) {
            if parsed.host != controlHost {
                do {
                    return try await openTCPConnection(host: parsed.host, port: parsed.port, timeout: 4.5, isDataChannel: true)
                } catch {
                    await log(.info, "Canal passif \(parsed.host):\(parsed.port) indisponible, repli sur \(controlHost):\(parsed.port)")
                    return try await openTCPConnection(host: controlHost, port: parsed.port, timeout: 8.0, isDataChannel: true)
                }
            }
            return try await openTCPConnection(host: parsed.host, port: parsed.port, timeout: 10.0, isDataChannel: true)
        }

        // Repli IPv6 / serveurs modernes : EPSV
        let epsvReply = try await sendCommand("EPSV")
        if epsvReply.code == 229, let port = parseEPSVPort(epsvReply.message) {
            return try await openTCPConnection(host: controlHost, port: port, timeout: 10.0, isDataChannel: true)
        }

        throw FTPError.passiveModeFailed(pasvReply.message)
    }

    private func openTCPConnection(
        host: String,
        port: UInt16,
        timeout: TimeInterval,
        isDataChannel: Bool
    ) async throws -> NWConnection {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw FTPError.invalidPort
        }

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = !isDataChannel
        tcpOptions.connectionTimeout = max(6, Int(timeout))
        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.includePeerToPeer = true
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        let queue = self.networkQueue
        let logCallback = self.onLog

        return try await withCheckedThrowingContinuation { continuation in
            let oneShot = OneShotContinuation<NWConnection>(continuation)
            let stateBox = TCPConnectStateBox()

            let timeoutItem = DispatchWorkItem { [weak conn] in
                stateBox.cancelFastFail()
                let deniedByPath = (conn?.currentPath?.unsatisfiedReason == .localNetworkDenied)
                conn?.cancel()
                if deniedByPath {
                    oneShot.resume(throwing: FTPError.localNetworkDenied)
                } else if isDataChannel {
                    oneShot.resume(throwing: FTPError.passivePortTimeout(host, port))
                } else if let waitErr = stateBox.consumeLastWaitError(),
                          let mapped = Self.mapWaitingError(waitErr, host: host, port: port) {
                    oneShot.resume(throwing: mapped)
                } else {
                    oneShot.resume(throwing: FTPError.connectionTimeout)
                }
            }
            queue.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    timeoutItem.cancel()
                    stateBox.cancelFastFail()
                    conn.stateUpdateHandler = nil
                    oneShot.resume(returning: conn)
                case .waiting(let error):
                    let shouldScheduleFastFail = stateBox.recordWaiting(error)
                    let desc = error.localizedDescription
                    let pathDenied = (conn.currentPath?.unsatisfiedReason == .localNetworkDenied)
                    Task { @MainActor in
                        logCallback(.info, pathDenied ? "Accès réseau local bloqué par iOS" : "Attente \(host):\(port) (\(desc))")
                    }
                    if pathDenied {
                        timeoutItem.cancel()
                        stateBox.cancelFastFail()
                        conn.stateUpdateHandler = nil
                        conn.cancel()
                        oneShot.resume(throwing: FTPError.localNetworkDenied)
                    } else if let immediate = Self.mapImmediatePolicyError(error) {
                        timeoutItem.cancel()
                        stateBox.cancelFastFail()
                        conn.stateUpdateHandler = nil
                        conn.cancel()
                        oneShot.resume(throwing: immediate)
                    } else if shouldScheduleFastFail, let mapped = Self.mapWaitingError(error, host: host, port: port) {
                        let work = DispatchWorkItem { [weak conn] in
                            timeoutItem.cancel()
                            conn?.stateUpdateHandler = nil
                            conn?.cancel()
                            oneShot.resume(throwing: mapped)
                        }
                        stateBox.setFastFail(work)
                        queue.asyncAfter(deadline: .now() + 2.2, execute: work)
                    }
                case .failed(let error):
                    timeoutItem.cancel()
                    stateBox.cancelFastFail()
                    conn.stateUpdateHandler = nil
                    conn.cancel()
                    oneShot.resume(throwing: Self.mapWaitingError(error, host: host, port: port) ?? FTPError.connectionFailed(error.localizedDescription))
                case .cancelled:
                    timeoutItem.cancel()
                    stateBox.cancelFastFail()
                    conn.stateUpdateHandler = nil
                    oneShot.resume(throwing: isDataChannel ? FTPError.passivePortTimeout(host, port) : FTPError.connectionTimeout)
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
    }

    private static func mapImmediatePolicyError(_ error: NWError) -> FTPError? {
        NetworkDiagnostics.isLocalNetworkDeniedError(error) ? .localNetworkDenied : nil
    }

    private static func mapWaitingError(_ error: NWError, host: String, port: UInt16) -> FTPError? {
        if let policy = mapImmediatePolicyError(error) {
            return policy
        }
        guard let code = NetworkDiagnostics.posixErrorCode(from: error) else { return nil }
        switch code {
        case 61: // ECONNREFUSED
            return .connectionRefused(host, port)
        case 51, 64, 65: // ENETUNREACH, EHOSTDOWN, EHOSTUNREACH
            return .hostUnreachable(host)
        default:
            return nil
        }
    }

    private func sendCommand(_ command: String, redactedLog: String? = nil) async throws -> FTPReply {
        guard let conn = controlConnection else { throw FTPError.notConnected }
        await log(.cmd, redactedLog ?? command)

        let wireData = Data((command + "\r\n").utf8)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let oneShot = OneShotContinuation<Void>(continuation)
            conn.send(content: wireData, completion: .contentProcessed { error in
                if let error {
                    oneShot.resume(throwing: FTPError.connectionFailed(error.localizedDescription))
                } else {
                    oneShot.resume(returning: ())
                }
            })
        }

        return try await readReply()
    }

    private func readReply() async throws -> FTPReply {
        var collectedLines: [String] = []
        var expectedCode: Int?

        while true {
            let line = try await readControlLine()
            await log(.rsp, line)
            collectedLines.append(line)

            if let activeCode = expectedCode {
                if line.count >= 4,
                   let lineCode = Int(line.prefix(3)),
                   lineCode == activeCode,
                   line[line.index(line.startIndex, offsetBy: 3)] == " " {
                    let message = String(line.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
                    return FTPReply(code: activeCode, message: message, lines: collectedLines)
                }
            } else if line.count >= 3, let firstCode = Int(line.prefix(3)) {
                if line.count >= 4 && line[line.index(line.startIndex, offsetBy: 3)] == "-" {
                    expectedCode = firstCode
                } else {
                    let msg = line.count > 4 ? String(line.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines) : ""
                    return FTPReply(code: firstCode, message: msg, lines: collectedLines)
                }
            }
        }
    }

    private func readControlLine() async throws -> String {
        guard let conn = controlConnection else { throw FTPError.notConnected }

        while true {
            if let newlineIdx = controlRxBuffer.firstIndex(of: 0x0A) {
                var lineEnd = newlineIdx
                if lineEnd > controlRxBuffer.startIndex && controlRxBuffer[controlRxBuffer.index(before: lineEnd)] == 0x0D {
                    lineEnd = controlRxBuffer.index(before: lineEnd)
                }
                let lineData = controlRxBuffer[controlRxBuffer.startIndex ..< lineEnd]
                controlRxBuffer.removeSubrange(...newlineIdx)
                if let str = String(data: lineData, encoding: .utf8) {
                    return str
                }
                return String(data: lineData, encoding: .isoLatin1) ?? String(decoding: lineData, as: UTF8.self)
            }

            let result = try await receiveChunk(from: conn, maxLength: 8192, timeout: 12.0)
            if !result.data.isEmpty {
                controlRxBuffer.append(result.data)
                if controlRxBuffer.contains(0x0A) {
                    continue
                }
            }
            if result.isEOF {
                throw FTPError.unexpectedDisconnect
            }
        }
    }

    private func receiveChunk(from conn: NWConnection, maxLength: Int, timeout: TimeInterval? = nil) async throws -> NWReceiveResult {
        let queue = self.networkQueue
        return try await withCheckedThrowingContinuation { continuation in
            let oneShot = OneShotContinuation<NWReceiveResult>(continuation)
            let timeoutItem: DispatchWorkItem? = timeout.map { seconds in
                let work = DispatchWorkItem {
                    oneShot.resume(throwing: FTPError.connectionTimeout)
                }
                queue.asyncAfter(deadline: .now() + seconds, execute: work)
                return work
            }
            conn.receive(minimumIncompleteLength: 1, maximumLength: maxLength) { data, _, isComplete, error in
                timeoutItem?.cancel()
                let chunkData = data ?? Data()
                let eofByError = error.map { NetworkDiagnostics.isStreamEOFError($0) } ?? false
                if let error, !eofByError {
                    oneShot.resume(throwing: FTPError.connectionFailed(error.localizedDescription))
                    return
                }
                if isComplete || eofByError {
                    oneShot.resume(returning: NWReceiveResult(data: chunkData, isEOF: true))
                    return
                }
                oneShot.resume(returning: NWReceiveResult(data: chunkData, isEOF: false))
            }
        }
    }

    private func receiveAllData(connection: NWConnection) async throws -> Data {
        var buffer = Data()
        while true {
            if Task.isCancelled { throw FTPError.transferCancelled }
            let result = try await receiveChunk(from: connection, maxLength: 262_144, timeout: 25.0)
            if !result.data.isEmpty {
                buffer.append(result.data)
            }
            if result.isEOF {
                break
            }
        }
        return buffer
    }

    private func receiveToFileHandle(
        connection: NWConnection,
        fileHandle: FileHandle,
        totalSize: Int64?,
        cancellationToken: FTPTransferCancellationToken,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        let queue = DispatchQueue(label: "com.out.app.ftp.dl.\(UUID().uuidString)", qos: .userInitiated)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let oneShot = OneShotContinuation<Void>(continuation)
            let pipeline = FTPDownloadPipeline(
                connection: connection,
                fileHandle: fileHandle,
                ioQueue: queue,
                totalSize: totalSize,
                cancellationToken: cancellationToken,
                onProgress: onProgress,
                continuation: oneShot
            )
            pipeline.start()
        }
    }

    private func streamUploadPipelined(
        connection: NWConnection,
        fileHandle: FileHandle,
        totalBytes: Int64?,
        cancellationToken: FTPTransferCancellationToken,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        let queue = DispatchQueue(label: "com.out.app.ftp.ul.\(UUID().uuidString)", qos: .userInitiated)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let oneShot = OneShotContinuation<Void>(continuation)
            let pipeline = FTPUploadPipeline(
                connection: connection,
                fileHandle: fileHandle,
                ioQueue: queue,
                totalBytes: totalBytes,
                cancellationToken: cancellationToken,
                onProgress: onProgress,
                continuation: oneShot
            )
            pipeline.start()
        }
    }

    private func parsePWDPath(from message: String) -> String? {
        guard let firstQuote = message.firstIndex(of: "\"") else { return nil }
        let afterFirst = message.index(after: firstQuote)
        guard afterFirst < message.endIndex else { return nil }
        guard let secondQuote = message[afterFirst...].firstIndex(of: "\"") else { return nil }
        let raw = String(message[afterFirst..<secondQuote]).replacingOccurrences(of: "\"\"", with: "\"")
        return raw.isEmpty ? "/" : raw
    }

    private func parsePASVResponse(_ message: String, controlHost: String, forceControlHost: Bool) -> (host: String, port: UInt16)? {
        guard let openParen = message.firstIndex(of: "("),
              let closeParen = message[openParen...].firstIndex(of: ")") else {
            return nil
        }
        let inner = message[message.index(after: openParen)..<closeParen]
        let nums = inner.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard nums.count == 6 else { return nil }

        let p1 = nums[4]
        let p2 = nums[5]
        let portInt = (p1 << 8) + p2
        guard portInt > 0, portInt <= 65535 else { return nil }

        let serverIP = "\(nums[0]).\(nums[1]).\(nums[2]).\(nums[3])"
        let useControlIP = forceControlHost
            || serverIP == "0.0.0.0"
            || (serverIP.hasPrefix("127.") && controlHost != "127.0.0.1" && controlHost.lowercased() != "localhost")

        return (host: useControlIP ? controlHost : serverIP, port: UInt16(portInt))
    }

    private func parseEPSVPort(_ message: String) -> UInt16? {
        guard let openParen = message.firstIndex(of: "("),
              let closeParen = message[openParen...].firstIndex(of: ")") else {
            return nil
        }
        let inner = String(message[message.index(after: openParen)..<closeParen])
        let digits = inner.filter(\.isNumber)
        guard let portInt = Int(digits), portInt > 0, portInt <= 65535 else { return nil }
        return UInt16(portInt)
    }

    private func log(_ direction: FTPLogEntry.Direction, _ message: String) async {
        await MainActor.run {
            onLog(direction, message)
        }
    }
}
