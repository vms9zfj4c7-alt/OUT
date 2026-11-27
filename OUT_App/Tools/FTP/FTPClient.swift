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

struct FTPReply {
    let code: Int
    let message: String
    let lines: [String]

    var isPositivePreliminary: Bool { (100...199).contains(code) }
    var isPositiveCompletion: Bool { (200...299).contains(code) }
    var isPositiveIntermediate: Bool { (300...399).contains(code) }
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

        // UTF-8 optionnel (certains serveurs répondent 500/502 sans impact)
        _ = try? await sendCommand("OPTS UTF8 ON")

        // Vérification capacité MLSD via FEAT
        if let featReply = try? await sendCommand("FEAT"), featReply.isPositiveCompletion {
            let joined = featReply.lines.joined(separator: "\n").uppercased()
            self.supportsMLSD = joined.contains("MLSD")
        }

        // Dossier initial
        let requestedInitial = profile.initialPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !requestedInitial.isEmpty && requestedInitial != "." {
            _ = try? await sendCommand("CWD \(requestedInitial)")
        }

        let pwdReply = try await sendCommand("PWD")
        if pwdReply.code == 257, let extracted = parsePWDPath(from: pwdReply.message) {
            currentRemotePath = FTPListingParser.normalizePath(extracted)
        } else {
            currentRemotePath = "/"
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

        let pwdReply = try await sendCommand("PWD")
        if pwdReply.code == 257, let extracted = parsePWDPath(from: pwdReply.message) {
            currentRemotePath = FTPListingParser.normalizePath(extracted)
        } else {
            currentRemotePath = normalized
        }
        return currentRemotePath
    }

    func listDirectory(path: String) async throws -> (resolvedPath: String, items: [FTPItem]) {
        let target = FTPListingParser.normalizePath(path)
        if target != currentRemotePath {
            _ = try await changeDirectory(to: target)
        }

        let preferMLSD = supportsMLSD
        let rawListing: String
        let usedMLSD: Bool

        if preferMLSD {
            do {
                rawListing = try await fetchDirectoryListing(command: "MLSD")
                usedMLSD = true
            } catch {
                rawListing = try await fetchDirectoryListing(command: "LIST")
                usedMLSD = false
            }
        } else {
            rawListing = try await fetchDirectoryListing(command: "LIST")
            usedMLSD = false
        }

        let items = FTPListingParser.parse(
            rawListing: rawListing,
            directoryPath: currentRemotePath,
            preferMLSD: usedMLSD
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

        var sentBytes: Int64 = 0
        var lastProgressEmit = CFAbsoluteTimeGetCurrent()
        onProgress(0, totalBytes)

        while true {
            if cancellationToken.isCancelled || Task.isCancelled {
                dataConn.cancel()
                throw FTPError.transferCancelled
            }

            let chunkData: Data?
            do {
                chunkData = try fileHandle.read(upToCount: 65_536)
            } catch {
                throw FTPError.fileAccessFailed(error.localizedDescription)
            }

            guard let chunk = chunkData, !chunk.isEmpty else {
                break
            }

            try await sendDataChunk(connection: dataConn, data: chunk)
            sentBytes += Int64(chunk.count)

            let now = CFAbsoluteTimeGetCurrent()
            if (now - lastProgressEmit) >= 0.08 {
                lastProgressEmit = now
                onProgress(sentBytes, totalBytes)
            }
        }

        onProgress(sentBytes, totalBytes)
        try await sendDataEOF(connection: dataConn)
        dataConn.cancel()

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

        let endpointHost: NWEndpoint.Host
        if let ipv4 = IPv4Address(host) {
            endpointHost = .ipv4(ipv4)
        } else if let ipv6 = IPv6Address(host) {
            endpointHost = .ipv6(ipv6)
        } else {
            endpointHost = NWEndpoint.Host(host)
        }

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.connectionTimeout = max(6, Int(timeout))
        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.includePeerToPeer = true
        let conn = NWConnection(host: endpointHost, port: nwPort, using: params)
        let logCallback = self.onLog

        return try await withCheckedThrowingContinuation { continuation in
            let oneShot = OneShotContinuation<NWConnection>(continuation)
            let stateBox = TCPConnectStateBox()

            let timeoutItem = DispatchWorkItem { [weak conn] in
                stateBox.cancelFastFail()
                conn?.cancel()
                if isDataChannel {
                    oneShot.resume(throwing: FTPError.passivePortTimeout(host, port))
                } else if let waitErr = stateBox.consumeLastWaitError(),
                          let mapped = Self.mapWaitingError(waitErr, host: host, port: port) {
                    oneShot.resume(throwing: mapped)
                } else {
                    oneShot.resume(throwing: FTPError.connectionTimeout)
                }
            }
            networkQueue.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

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
                    Task { @MainActor in
                        logCallback(.info, "Attente \(host):\(port) (\(desc))")
                    }
                    if let immediate = Self.mapImmediatePolicyError(error) {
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
                        networkQueue.asyncAfter(deadline: .now() + 2.2, execute: work)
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
            conn.start(queue: networkQueue)
        }
    }

    private static func mapImmediatePolicyError(_ error: NWError) -> FTPError? {
        switch error {
        case .dns(let dnsCode) where dnsCode == -65570:
            return .localNetworkDenied
        case .posix(let code) where code == .EPERM:
            return .localNetworkDenied
        default:
            return nil
        }
    }

    private static func mapWaitingError(_ error: NWError, host: String, port: UInt16) -> FTPError? {
        if let policy = mapImmediatePolicyError(error) {
            return policy
        }
        switch error {
        case .posix(let code):
            switch code {
            case .ECONNREFUSED:
                return .connectionRefused(host, port)
            case .ENETUNREACH, .EHOSTUNREACH, .EHOSTDOWN:
                return .hostUnreachable(host)
            default:
                return nil
            }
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

            let chunk = try await receiveChunk(from: conn, maxLength: 8192, timeout: 12.0)
            guard let data = chunk, !data.isEmpty else {
                throw FTPError.unexpectedDisconnect
            }
            controlRxBuffer.append(data)
        }
    }

    private func receiveChunk(from conn: NWConnection, maxLength: Int, timeout: TimeInterval? = nil) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            let oneShot = OneShotContinuation<Data?>(continuation)
            let timeoutItem: DispatchWorkItem? = timeout.map { seconds in
                let work = DispatchWorkItem {
                    oneShot.resume(throwing: FTPError.connectionTimeout)
                }
                networkQueue.asyncAfter(deadline: .now() + seconds, execute: work)
                return work
            }
            conn.receive(minimumIncompleteLength: 1, maximumLength: maxLength) { data, _, isComplete, error in
                timeoutItem?.cancel()
                if let data, !data.isEmpty {
                    oneShot.resume(returning: data)
                    return
                }
                if let error {
                    oneShot.resume(throwing: FTPError.connectionFailed(error.localizedDescription))
                    return
                }
                if isComplete {
                    oneShot.resume(returning: nil)
                } else {
                    oneShot.resume(returning: Data())
                }
            }
        }
    }

    private func receiveAllData(connection: NWConnection) async throws -> Data {
        var buffer = Data()
        while true {
            if Task.isCancelled { throw FTPError.transferCancelled }
            let chunk = try await receiveChunk(from: connection, maxLength: 65_536)
            guard let data = chunk else { break }
            if !data.isEmpty {
                buffer.append(data)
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
        var receivedBytes: Int64 = 0
        var lastEmit = CFAbsoluteTimeGetCurrent()
        onProgress(0, totalSize)

        while true {
            if cancellationToken.isCancelled || Task.isCancelled {
                throw FTPError.transferCancelled
            }
            let chunk = try await receiveChunk(from: connection, maxLength: 65_536)
            guard let data = chunk else { break }
            if !data.isEmpty {
                do {
                    try fileHandle.write(contentsOf: data)
                } catch {
                    throw FTPError.fileAccessFailed(error.localizedDescription)
                }
                receivedBytes += Int64(data.count)
                let now = CFAbsoluteTimeGetCurrent()
                if (now - lastEmit) >= 0.08 {
                    lastEmit = now
                    onProgress(receivedBytes, totalSize)
                }
            }
        }
        onProgress(receivedBytes, totalSize)
    }

    private func sendDataChunk(connection: NWConnection, data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let oneShot = OneShotContinuation<Void>(continuation)
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    oneShot.resume(throwing: FTPError.connectionFailed(error.localizedDescription))
                } else {
                    oneShot.resume(returning: ())
                }
            })
        }
    }

    private func sendDataEOF(connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let oneShot = OneShotContinuation<Void>(continuation)
            connection.send(content: nil, contentContext: .defaultMessage, isComplete: true, completion: .contentProcessed { error in
                if let error {
                    oneShot.resume(throwing: FTPError.connectionFailed(error.localizedDescription))
                } else {
                    oneShot.resume(returning: ())
                }
            })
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
