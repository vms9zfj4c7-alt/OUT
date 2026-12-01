import Darwin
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

/// Jeton d'annulation hors-actor permettant d'interrompre immédiatement un transfert en cours (NWConnection ou socket POSIX).
final class FTPTransferCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var activeDataConnection: NWConnection?
    private var activeSocketFD: Int32 = -1

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func attach(connection: NWConnection) {
        lock.lock()
        let alreadyCancelled = cancelled
        activeDataConnection = connection
        activeSocketFD = -1
        lock.unlock()
        if alreadyCancelled {
            connection.cancel()
        }
    }

    func attach(socketFD: Int32) {
        lock.lock()
        let alreadyCancelled = cancelled
        activeSocketFD = socketFD
        activeDataConnection = nil
        lock.unlock()
        if alreadyCancelled && socketFD >= 0 {
            _ = Darwin.shutdown(socketFD, SHUT_RDWR)
        }
    }

    func detach() {
        lock.lock()
        activeDataConnection = nil
        activeSocketFD = -1
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let conn = activeDataConnection
        let fd = activeSocketFD
        activeDataConnection = nil
        activeSocketFD = -1
        lock.unlock()
        conn?.cancel()
        if fd >= 0 {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
        }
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

/// Moteur de transfert TCP noyau (POSIX non-bloquant, SO_SNDBUF/SO_RCVBUF 2 Mo, zéro allocation par bloc).
private final class FTPDataSocket: @unchecked Sendable {
    private let stateLock = NSLock()
    private var sockFD: Int32
    private var aborted = false

    private init(sockFD: Int32) {
        self.sockFD = sockFD
    }

    deinit {
        stateLock.lock()
        let remaining = sockFD
        sockFD = -1
        stateLock.unlock()
        if remaining >= 0 {
            _ = Darwin.close(remaining)
        }
    }

    func attach(to cancellationToken: FTPTransferCancellationToken) {
        stateLock.lock()
        let fd = sockFD
        stateLock.unlock()
        if fd >= 0 {
            cancellationToken.attach(socketFD: fd)
        }
    }

    /// Interrompt immédiatement le socket sans fermer le descripteur tant que la boucle I/O s'exécute.
    func abort(cancellationToken: FTPTransferCancellationToken) {
        cancellationToken.detach()
        stateLock.lock()
        aborted = true
        let current = sockFD
        stateLock.unlock()
        if current >= 0 {
            _ = Darwin.shutdown(current, SHUT_RDWR)
        }
    }

    func detachAndClose(gracefulWriteShutdown: Bool, cancellationToken: FTPTransferCancellationToken) {
        cancellationToken.detach()
        stateLock.lock()
        let current = sockFD
        sockFD = -1
        stateLock.unlock()
        guard current >= 0 else { return }
        _ = Darwin.shutdown(current, gracefulWriteShutdown ? SHUT_WR : SHUT_RDWR)
        _ = Darwin.close(current)
    }

    private func isAborted() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return aborted
    }

    private func currentFD() -> Int32 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return sockFD
    }

    struct FastConnectResult: @unchecked Sendable {
        let socket: FTPDataSocket
        let candidateIndex: Int
    }

    private final class HappyEyeballsRaceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<FastConnectResult, Error>?
        private var finishedCount = 0
        private let totalCount: Int
        private var hasWinner = false
        private var secondStarted = false
        private var staggerWork: DispatchWorkItem?
        private var lastError: Error = FTPError.connectionTimeout

        init(totalCount: Int, continuation: CheckedContinuation<FastConnectResult, Error>) {
            self.totalCount = totalCount
            self.continuation = continuation
        }

        var isSettled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return hasWinner || continuation == nil
        }

        func markSecondStarted() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !secondStarted && !hasWinner else { return false }
            secondStarted = true
            return true
        }

        func setStaggerWork(_ work: DispatchWorkItem) {
            lock.lock()
            staggerWork = work
            lock.unlock()
        }

        func win(socket: FTPDataSocket, candidateIndex: Int) {
            lock.lock()
            hasWinner = true
            let stagger = staggerWork
            staggerWork = nil
            let cont = continuation
            continuation = nil
            lock.unlock()
            stagger?.cancel()
            if let cont {
                cont.resume(returning: FastConnectResult(socket: socket, candidateIndex: candidateIndex))
            } else {
                _ = Darwin.close(socket.takeDescriptorIfUnclaimed())
            }
        }

        func fail(error: Error, triggerSecondNow: (() -> Void)? = nil) {
            lock.lock()
            if !hasWinner {
                if case FTPError.transferCancelled = lastError {
                    // Conserve la priorité à l'annulation utilisateur
                } else {
                    lastError = error
                }
            }
            finishedCount += 1
            let shouldStartSecond = !secondStarted && !hasWinner && totalCount > 1
            let stagger = shouldStartSecond ? staggerWork : nil
            if shouldStartSecond {
                staggerWork = nil
                secondStarted = true
            }
            let shouldCompleteFailure = !hasWinner && finishedCount >= totalCount
            let cont = shouldCompleteFailure ? continuation : nil
            if shouldCompleteFailure {
                continuation = nil
            }
            let errToThrow = lastError
            lock.unlock()

            stagger?.cancel()
            if shouldStartSecond {
                triggerSecondNow?()
            }
            cont?.resume(throwing: errToThrow)
        }
    }

    private func takeDescriptorIfUnclaimed() -> Int32 {
        stateLock.lock()
        let fd = sockFD
        sockFD = -1
        stateLock.unlock()
        return fd
    }

    static func connectFirst(
        candidates: [(host: String, port: UInt16)],
        cancellationToken: FTPTransferCancellationToken
    ) async throws -> FastConnectResult {
        guard !candidates.isEmpty else {
            throw FTPError.connectionTimeout
        }
        if candidates.count == 1 {
            let target = candidates[0]
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let sock = try Self.openConnectedSocket(
                            host: target.host,
                            port: target.port,
                            timeout: 7.0,
                            shouldAbort: { cancellationToken.isCancelled }
                        )
                        continuation.resume(returning: FastConnectResult(socket: sock, candidateIndex: 0))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }

        return try await withCheckedThrowingContinuation { continuation in
            let queue = DispatchQueue.global(qos: .userInitiated)
            let box = HappyEyeballsRaceBox(totalCount: 2, continuation: continuation)

            let attempt: @Sendable (Int, TimeInterval, (@Sendable () -> Void)?) -> Void = { index, timeout, onFailFallback in
                let target = candidates[index]
                queue.async {
                    do {
                        let sock = try Self.openConnectedSocket(
                            host: target.host,
                            port: target.port,
                            timeout: timeout,
                            shouldAbort: { cancellationToken.isCancelled || box.isSettled }
                        )
                        if cancellationToken.isCancelled {
                            _ = Darwin.close(sock.takeDescriptorIfUnclaimed())
                            box.fail(error: FTPError.transferCancelled)
                        } else {
                            box.win(socket: sock, candidateIndex: index)
                        }
                    } catch {
                        box.fail(error: error, triggerSecondNow: onFailFallback)
                    }
                }
            }

            let launchFallback: @Sendable () -> Void = {
                attempt(1, 7.0, nil)
            }

            // Démarre le candidat principal immédiatement, puis lance le repli après 180 ms (Happy Eyeballs)
            attempt(0, 5.0, launchFallback)
            let stagger = DispatchWorkItem {
                if box.markSecondStarted() {
                    launchFallback()
                }
            }
            box.setStaggerWork(stagger)
            queue.asyncAfter(deadline: .now() + 0.18, execute: stagger)
        }
    }

    private static func openConnectedSocket(
        host: String,
        port: UInt16,
        timeout: TimeInterval,
        shouldAbort: () -> Bool
    ) throws -> FTPDataSocket {
        var v4 = in_addr()
        var v6 = in6_addr()
        let isNumeric = host.withCString { cstr in
            Darwin.inet_pton(AF_INET, cstr, &v4) == 1 || Darwin.inet_pton(AF_INET6, cstr, &v6) == 1
        }
        var hints = addrinfo(
            ai_flags: isNumeric ? (AI_NUMERICHOST | AI_NUMERICSERV) : AI_ADDRCONFIG,
            ai_family: AF_UNSPEC,
            ai_socktype: SOCK_STREAM,
            ai_protocol: IPPROTO_TCP,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var resPointer: UnsafeMutablePointer<addrinfo>?
        let gaiStatus = getaddrinfo(host, String(port), &hints, &resPointer)
        guard gaiStatus == 0, let firstInfo = resPointer else {
            throw FTPError.connectionFailed(String(cString: gai_strerror(gaiStatus)))
        }
        defer { freeaddrinfo(firstInfo) }

        var lastErrno: Int32 = ECONNREFUSED
        var cursor: UnsafeMutablePointer<addrinfo>? = firstInfo

        while let info = cursor {
            if shouldAbort() {
                throw FTPError.transferCancelled
            }

            let fd = Darwin.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            guard fd >= 0 else {
                lastErrno = errno
                cursor = info.pointee.ai_next
                continue
            }

            Self.tuneDataSocket(fd)

            let flags = Darwin.fcntl(fd, F_GETFL, 0)
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)

            let connResult = Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
            if connResult == 0 {
                return FTPDataSocket(sockFD: fd)
            }

            if errno == EINPROGRESS {
                let deadline = CFAbsoluteTimeGetCurrent() + timeout
                var connected = false
                while !connected {
                    if shouldAbort() {
                        _ = Darwin.close(fd)
                        throw FTPError.transferCancelled
                    }
                    let remainingMs = Int32(max(10.0, (deadline - CFAbsoluteTimeGetCurrent()) * 1000.0))
                    if CFAbsoluteTimeGetCurrent() >= deadline {
                        lastErrno = ETIMEDOUT
                        break
                    }
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let stepMs = min(40, remainingMs)
                    let pollRet = Darwin.poll(&pfd, 1, stepMs)
                    if pollRet > 0 {
                        var soErr: Int32 = 0
                        var len = socklen_t(MemoryLayout<Int32>.size)
                        _ = Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len)
                        if soErr == 0 {
                            connected = true
                        } else {
                            lastErrno = soErr
                            break
                        }
                    } else if pollRet < 0 && errno != EINTR {
                        lastErrno = errno
                        break
                    }
                }
                if connected {
                    return FTPDataSocket(sockFD: fd)
                }
            } else {
                lastErrno = errno
            }

            _ = Darwin.close(fd)
            cursor = info.pointee.ai_next
        }

        switch lastErrno {
        case ECONNREFUSED:
            throw FTPError.connectionRefused(host, port)
        case ENETUNREACH, EHOSTUNREACH, EHOSTDOWN:
            throw FTPError.hostUnreachable(host)
        case ETIMEDOUT:
            throw FTPError.passivePortTimeout(host, port)
        default:
            throw FTPError.connectionFailed(String(cString: strerror(lastErrno)))
        }
    }

    private static func tuneDataSocket(_ fd: Int32) {
        var one: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = Darwin.setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))

        var serviceType = Int32(NET_SERVICE_TYPE_RD)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NET_SERVICE_TYPE, &serviceType, socklen_t(MemoryLayout<Int32>.size))

        for target in [Int32(8_388_608), Int32(4_194_304), Int32(2_097_152), Int32(1_048_576), Int32(524_288), Int32(262_144)] {
            var val = target
            if Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &val, socklen_t(MemoryLayout<Int32>.size)) == 0 {
                break
            }
        }
        for target in [Int32(8_388_608), Int32(4_194_304), Int32(2_097_152), Int32(1_048_576), Int32(524_288), Int32(262_144)] {
            var val = target
            if Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &val, socklen_t(MemoryLayout<Int32>.size)) == 0 {
                break
            }
        }

        // Évite les réveils poll(POLLOUT) micro-fragmentés de 2 Ko lorsque le tampon d'envoi sature en Wi-Fi
        var actualSndBuf: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        if Darwin.getsockopt(fd, SOL_SOCKET, SO_SNDBUF, &actualSndBuf, &len) == 0, actualSndBuf >= 131_072 {
            var lowat = min(Int32(131_072), max(Int32(16_384), actualSndBuf / 8))
            _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDLOWAT, &lowat, socklen_t(MemoryLayout<Int32>.size))
        }
    }

    func uploadFile(
        from localURL: URL,
        totalBytes: Int64?,
        cancellationToken: FTPTransferCancellationToken,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try self.uploadSync(
                        from: localURL,
                        totalBytes: totalBytes,
                        cancellationToken: cancellationToken,
                        onProgress: onProgress
                    )
                    continuation.resume(returning: ())
                } catch {
                    self.detachAndClose(gracefulWriteShutdown: false, cancellationToken: cancellationToken)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func downloadFile(
        to destinationTempURL: URL,
        totalSize: Int64?,
        cancellationToken: FTPTransferCancellationToken,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try self.downloadSync(
                        to: destinationTempURL,
                        totalSize: totalSize,
                        cancellationToken: cancellationToken,
                        onProgress: onProgress
                    )
                    continuation.resume(returning: ())
                } catch {
                    self.detachAndClose(gracefulWriteShutdown: false, cancellationToken: cancellationToken)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func readAllData(cancellationToken: FTPTransferCancellationToken) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let fd = self.currentFD()
                    guard fd >= 0 else { throw FTPError.connectionFailed("Canal de données fermé") }
                    let cap = 262_144
                    let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
                    defer { buf.deallocate() }
                    var result = Data()
                    var lastActivity = CFAbsoluteTimeGetCurrent()

                    while true {
                        if cancellationToken.isCancelled || self.isAborted() {
                            throw FTPError.transferCancelled
                        }
                        let n = Darwin.recv(fd, buf, cap, 0)
                        if n > 0 {
                            result.append(buf, count: n)
                            lastActivity = CFAbsoluteTimeGetCurrent()
                        } else if n == 0 {
                            break
                        } else if errno == EINTR {
                            continue
                        } else if errno == EAGAIN || errno == EWOULDBLOCK {
                            try self.waitSocketReady(fd: fd, event: Int16(POLLIN), cancellationToken: cancellationToken, lastActivity: lastActivity)
                        } else {
                            throw FTPError.connectionFailed(String(cString: strerror(errno)))
                        }
                    }
                    self.detachAndClose(gracefulWriteShutdown: false, cancellationToken: cancellationToken)
                    continuation.resume(returning: result)
                } catch {
                    self.detachAndClose(gracefulWriteShutdown: false, cancellationToken: cancellationToken)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func uploadSync(
        from localURL: URL,
        totalBytes: Int64?,
        cancellationToken: FTPTransferCancellationToken,
        onProgress: @Sendable (Int64, Int64?) -> Void
    ) throws {
        let fd = currentFD()
        guard fd >= 0 else { throw FTPError.connectionFailed("Canal de données fermé") }

        let fileFD = Darwin.open(localURL.path, O_RDONLY)
        guard fileFD >= 0 else {
            throw FTPError.fileAccessFailed(String(cString: strerror(errno)))
        }
        defer { _ = Darwin.close(fileFD) }

        _ = Darwin.fcntl(fileFD, F_RDAHEAD, 1)

        var st = stat()
        let isRegular = (Darwin.fstat(fileFD, &st) == 0) && ((st.st_mode & S_IFMT) == S_IFREG)
        let fileLength = Int64(st.st_size)

        var sentBytes: Int64 = 0
        var lastEmit = CFAbsoluteTimeGetCurrent()
        var lastActivity = lastEmit
        onProgress(0, totalBytes)

        var fileOffset: Int64 = 0
        let sendSliceLimit = 2_097_152

        // Voie zéro-copie par projection mémoire (fenêtres glissantes de 32 Mo) pour gros fichiers locaux APFS.
        if isRegular && fileLength >= 262_144 {
            let windowSize: Int64 = 33_554_432
            let prefetchStep = 4_194_304
            while fileOffset < fileLength {
                if cancellationToken.isCancelled || isAborted() {
                    throw FTPError.transferCancelled
                }

                let mapLen = Int(min(windowSize, fileLength - fileOffset))
                let rawMap = Darwin.mmap(nil, mapLen, PROT_READ, MAP_PRIVATE | MAP_FILE, fileFD, off_t(fileOffset))
                if rawMap == MAP_FAILED {
                    _ = Darwin.lseek(fileFD, off_t(fileOffset), SEEK_SET)
                    break
                }
                defer { _ = Darwin.munmap(rawMap, mapLen) }

                guard let basePtr = rawMap else {
                    _ = Darwin.lseek(fileFD, off_t(fileOffset), SEEK_SET)
                    break
                }

                _ = Darwin.madvise(basePtr, mapLen, MADV_SEQUENTIAL)
                _ = Darwin.madvise(basePtr, min(mapLen, prefetchStep), MADV_WILLNEED)

                let bytePtr = basePtr.assumingMemoryBound(to: UInt8.self)
                var windowOffset = 0
                var nextPrefetchOffset = prefetchStep

                while windowOffset < mapLen {
                    if cancellationToken.isCancelled || isAborted() {
                        throw FTPError.transferCancelled
                    }

                    if windowOffset >= nextPrefetchOffset - 2_097_152 && nextPrefetchOffset < mapLen {
                        let aheadLen = min(prefetchStep, mapLen - nextPrefetchOffset)
                        _ = Darwin.madvise(basePtr.advanced(by: nextPrefetchOffset), aheadLen, MADV_WILLNEED)
                        nextPrefetchOffset += aheadLen
                    }

                    let toSend = min(sendSliceLimit, mapLen - windowOffset)
                    let sent = Darwin.send(fd, bytePtr.advanced(by: windowOffset), toSend, 0)
                    if sent > 0 {
                        windowOffset += sent
                        sentBytes += Int64(sent)
                        let now = CFAbsoluteTimeGetCurrent()
                        lastActivity = now
                        if (now - lastEmit) >= 0.25 {
                            lastEmit = now
                            onProgress(sentBytes, totalBytes)
                        }
                    } else if sent < 0 && errno == EINTR {
                        continue
                    } else if sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                        try waitSocketReady(fd: fd, event: Int16(POLLOUT), cancellationToken: cancellationToken, lastActivity: lastActivity)
                    } else {
                        if cancellationToken.isCancelled || isAborted() {
                            throw FTPError.transferCancelled
                        }
                        let msg = sent == 0 ? "Connexion interrompue" : String(cString: strerror(errno))
                        throw FTPError.connectionFailed(msg)
                    }
                }

                fileOffset += Int64(mapLen)
            }
        }

        // Repli lecture directe (petits fichiers < 256 Ko ou mmap indisponible).
        if !isRegular || fileLength < 262_144 || fileOffset < fileLength {
            let capacity = 1_048_576
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
            defer { buffer.deallocate() }

            while true {
                if cancellationToken.isCancelled || isAborted() {
                    throw FTPError.transferCancelled
                }

                let bytesRead = Darwin.read(fileFD, buffer, capacity)
                if bytesRead < 0 {
                    if errno == EINTR { continue }
                    throw FTPError.fileAccessFailed(String(cString: strerror(errno)))
                }
                if bytesRead == 0 {
                    break
                }

                var offset = 0
                while offset < bytesRead {
                    if cancellationToken.isCancelled || isAborted() {
                        throw FTPError.transferCancelled
                    }

                    let sent = Darwin.send(fd, buffer.advanced(by: offset), bytesRead - offset, 0)
                    if sent > 0 {
                        offset += sent
                        sentBytes += Int64(sent)
                        let now = CFAbsoluteTimeGetCurrent()
                        lastActivity = now
                        if (now - lastEmit) >= 0.25 {
                            lastEmit = now
                            onProgress(sentBytes, totalBytes)
                        }
                    } else if sent < 0 && errno == EINTR {
                        continue
                    } else if sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                        try waitSocketReady(fd: fd, event: Int16(POLLOUT), cancellationToken: cancellationToken, lastActivity: lastActivity)
                    } else {
                        if cancellationToken.isCancelled || isAborted() {
                            throw FTPError.transferCancelled
                        }
                        let msg = sent == 0 ? "Connexion interrompue" : String(cString: strerror(errno))
                        throw FTPError.connectionFailed(msg)
                    }
                }
            }
        }

        onProgress(sentBytes, totalBytes)
        detachAndClose(gracefulWriteShutdown: true, cancellationToken: cancellationToken)
    }

    private func downloadSync(
        to destinationTempURL: URL,
        totalSize: Int64?,
        cancellationToken: FTPTransferCancellationToken,
        onProgress: @Sendable (Int64, Int64?) -> Void
    ) throws {
        let fd = currentFD()
        guard fd >= 0 else { throw FTPError.connectionFailed("Canal de données fermé") }

        let outFD = Darwin.open(destinationTempURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard outFD >= 0 else {
            throw FTPError.fileAccessFailed(String(cString: strerror(errno)))
        }
        defer { _ = Darwin.close(outFD) }

        if let expected = totalSize, expected > 0 {
            var store = fstore_t(
                fst_flags: UInt32(F_ALLOCATECONTIG),
                fst_posmode: F_PEOFPOSMODE,
                fst_offset: 0,
                fst_length: off_t(expected),
                fst_bytesalloc: 0
            )
            if Darwin.fcntl(outFD, F_PREALLOCATE, &store) == -1 {
                store.fst_flags = UInt32(F_ALLOCATEALL)
                _ = Darwin.fcntl(outFD, F_PREALLOCATE, &store)
            }
        }

        let chunkCapacity = 1_048_576
        let bufferCount = 3
        let buffers = (0..<bufferCount).map { _ in UnsafeMutablePointer<UInt8>.allocate(capacity: chunkCapacity) }
        defer {
            for ptr in buffers {
                ptr.deallocate()
            }
        }

        let ioState = FTPIOTransferState(bufferCount: bufferCount)
        let writeGroup = DispatchGroup()
        let writeQueue = DispatchQueue(label: "com.out.app.ftp.sock.write.\(UUID().uuidString)", qos: .userInitiated)

        writeGroup.enter()
        writeQueue.async {
            defer { writeGroup.leave() }
            do {
                while let chunk = try ioState.nextReadyChunk() {
                    do {
                        try Self.writeAll(fd: outFD, ptr: buffers[chunk.bufferIndex], count: chunk.byteCount)
                        ioState.releaseBuffer(chunk.bufferIndex)
                    } catch {
                        ioState.releaseBuffer(chunk.bufferIndex)
                        ioState.fail(error)
                        return
                    }
                }
            } catch {
                // Propagé par ioState.checkFailure()
            }
        }

        var abortedByCleanup = true
        defer {
            if abortedByCleanup {
                ioState.stop()
            }
            writeGroup.wait()
        }

        var currentIdx = ioState.acquireFreeBuffer()
        var staged = 0
        var receivedBytes: Int64 = 0
        var lastEmit = CFAbsoluteTimeGetCurrent()
        var lastActivity = lastEmit
        onProgress(0, totalSize)

        while true {
            if cancellationToken.isCancelled || isAborted() {
                throw FTPError.transferCancelled
            }
            if currentIdx == nil {
                try ioState.checkFailure()
                currentIdx = ioState.acquireFreeBuffer()
                if currentIdx == nil {
                    try ioState.checkFailure()
                    throw FTPError.transferCancelled
                }
            }

            let idx = currentIdx!
            let ptr = buffers[idx]
            let received = Darwin.recv(fd, ptr.advanced(by: staged), chunkCapacity - staged, 0)
            if received > 0 {
                staged += received
                receivedBytes += Int64(received)
                let now = CFAbsoluteTimeGetCurrent()
                lastActivity = now

                if staged >= chunkCapacity {
                    ioState.enqueueReady(bufferIndex: idx, byteCount: staged)
                    staged = 0
                    currentIdx = nil
                }

                if (now - lastEmit) >= 0.25 {
                    lastEmit = now
                    onProgress(receivedBytes, totalSize)
                }
            } else if received == 0 {
                if isAborted() || cancellationToken.isCancelled {
                    throw FTPError.transferCancelled
                }
                break
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                if staged >= 131_072 {
                    ioState.enqueueReady(bufferIndex: idx, byteCount: staged)
                    staged = 0
                    currentIdx = nil
                }
                try waitSocketReady(fd: fd, event: Int16(POLLIN), cancellationToken: cancellationToken, lastActivity: lastActivity)
            } else {
                if cancellationToken.isCancelled || isAborted() {
                    throw FTPError.transferCancelled
                }
                throw FTPError.connectionFailed(String(cString: strerror(errno)))
            }
        }

        if let idx = currentIdx {
            if staged > 0 {
                ioState.enqueueReady(bufferIndex: idx, byteCount: staged)
            } else {
                ioState.releaseBuffer(idx)
            }
        }

        abortedByCleanup = false
        ioState.markEOF()
        writeGroup.wait()
        try ioState.checkFailure()

        onProgress(receivedBytes, totalSize)
        detachAndClose(gracefulWriteShutdown: false, cancellationToken: cancellationToken)
    }

    private func waitSocketReady(
        fd: Int32,
        event: Int16,
        cancellationToken: FTPTransferCancellationToken,
        lastActivity: CFAbsoluteTime
    ) throws {
        while true {
            if cancellationToken.isCancelled || isAborted() {
                throw FTPError.transferCancelled
            }
            if (CFAbsoluteTimeGetCurrent() - lastActivity) > 45.0 {
                throw FTPError.connectionTimeout
            }
            var pfd = pollfd(fd: fd, events: event, revents: 0)
            let ret = Darwin.poll(&pfd, 1, 100)
            if ret > 0 {
                if (pfd.revents & event) != 0 || (event == Int16(POLLIN) && (pfd.revents & Int16(POLLHUP)) != 0) {
                    return
                }
                if (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                    var soErr: Int32 = 0
                    var len = socklen_t(MemoryLayout<Int32>.size)
                    _ = Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len)
                    if cancellationToken.isCancelled {
                        throw FTPError.transferCancelled
                    }
                    let msg = soErr != 0 ? String(cString: strerror(soErr)) : "Connexion interrompue"
                    throw FTPError.connectionFailed(msg)
                }
            } else if ret < 0 && errno != EINTR {
                if cancellationToken.isCancelled {
                    throw FTPError.transferCancelled
                }
                throw FTPError.connectionFailed(String(cString: strerror(errno)))
            }
        }
    }

    private static func writeAll(fd: Int32, ptr: UnsafePointer<UInt8>, count: Int) throws {
        var offset = 0
        while offset < count {
            let written = Darwin.write(fd, ptr.advanced(by: offset), count - offset)
            if written > 0 {
                offset += written
            } else if written < 0 && errno == EINTR {
                continue
            } else {
                throw FTPError.fileAccessFailed(String(cString: strerror(errno)))
            }
        }
    }
}

/// État producteur/consommateur borné pour recouvrir les lectures/écritures disque avec les échanges réseau.
private final class FTPIOTransferState: @unchecked Sendable {
    struct Chunk {
        let bufferIndex: Int
        let byteCount: Int
    }

    private let condition = NSCondition()
    private var freeIndices: [Int]
    private var readyQueue: [Chunk] = []
    private var eofReached = false
    private var stopped = false
    private var failure: Error?

    init(bufferCount: Int) {
        self.freeIndices = Array(0..<bufferCount)
    }

    func acquireFreeBuffer() -> Int? {
        condition.lock()
        defer { condition.unlock() }
        while freeIndices.isEmpty && !stopped && failure == nil {
            condition.wait()
        }
        guard !stopped, failure == nil, !freeIndices.isEmpty else { return nil }
        return freeIndices.removeFirst()
    }

    func enqueueReady(bufferIndex: Int, byteCount: Int) {
        condition.lock()
        readyQueue.append(Chunk(bufferIndex: bufferIndex, byteCount: byteCount))
        condition.signal()
        condition.unlock()
    }

    func markEOF() {
        condition.lock()
        eofReached = true
        condition.broadcast()
        condition.unlock()
    }

    func fail(_ error: Error) {
        condition.lock()
        if failure == nil {
            failure = error
        }
        condition.broadcast()
        condition.unlock()
    }

    func stop() {
        condition.lock()
        stopped = true
        condition.broadcast()
        condition.unlock()
    }

    func nextReadyChunk() throws -> Chunk? {
        condition.lock()
        defer { condition.unlock() }
        while readyQueue.isEmpty && !eofReached && !stopped && failure == nil {
            condition.wait()
        }
        if let err = failure {
            throw err
        }
        if !readyQueue.isEmpty {
            return readyQueue.removeFirst()
        }
        return nil
    }

    func releaseBuffer(_ index: Int) {
        condition.lock()
        freeIndices.append(index)
        condition.signal()
        condition.unlock()
    }

    func checkFailure() throws {
        condition.lock()
        defer { condition.unlock() }
        if let err = failure {
            throw err
        }
    }
}

/// Pipeline de repli NWConnection à fenêtre glissante (blocs de 256 Ko, jusqu'à 8 en vol, file unique).
private final class FTPUploadPipeline: @unchecked Sendable {
    private let connection: NWConnection
    private let fileHandle: FileHandle
    private let ioQueue: DispatchQueue
    private let totalBytes: Int64?
    private let cancellationToken: FTPTransferCancellationToken
    private let onProgress: @Sendable (Int64, Int64?) -> Void
    private let continuation: OneShotContinuation<Void>

    private let chunkSize = 524_288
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
            guard !self.finished else { return }
            self.finished = true
            if let error {
                self.continuation.resume(throwing: self.cancellationToken.isCancelled ? FTPError.transferCancelled : FTPError.connectionFailed(error.localizedDescription))
            } else {
                self.continuation.resume(returning: ())
            }
        })
    }

    private func fail(_ error: Error) {
        guard !finished else { return }
        finished = true
        continuation.resume(throwing: error)
    }
}

/// Pipeline de repli NWConnection à tampon disque de 1 Mo (lectures 1 Mo, file unique sans saut).
private final class FTPDownloadPipeline: @unchecked Sendable {
    private let connection: NWConnection
    private let fileHandle: FileHandle
    private let ioQueue: DispatchQueue
    private let totalSize: Int64?
    private let cancellationToken: FTPTransferCancellationToken
    private let onProgress: @Sendable (Int64, Int64?) -> Void
    private let continuation: OneShotContinuation<Void>

    private let readLength = 2_097_152
    private let flushThreshold = 2_097_152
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
                if (now - self.lastEmit) >= 0.15 {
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
    private var preferEPSVForPassive: Bool = false
    private var preferControlHostForPassiveSession: Bool = false
    private var currentRemotePath: String = "/"

    private let onLog: @MainActor @Sendable (FTPLogEntry.Direction, String) -> Void

    init(onLog: @escaping @MainActor @Sendable (FTPLogEntry.Direction, String) -> Void) {
        self.onLog = onLog
    }

    private static func isNumericIPAddress(_ host: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        return host.withCString { cstr in
            Darwin.inet_pton(AF_INET, cstr, &v4) == 1 || Darwin.inet_pton(AF_INET6, cstr, &v6) == 1
        }
    }

    // MARK: - Connexion & Session

    func connect(profile: FTPServerProfile) async throws -> String {
        disconnect()

        let cleanHost = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else { throw FTPError.invalidHost }
        guard profile.port > 0 else { throw FTPError.invalidPort }

        log(.info, "Connexion vers \(cleanHost):\(profile.port)...")

        let connectTimeout: TimeInterval = Self.isNumericIPAddress(cleanHost) ? 8.0 : 14.0
        let conn = try await openTCPConnection(host: cleanHost, port: profile.port, timeout: connectTimeout, isDataChannel: false)
        self.controlConnection = conn
        self.activeProfile = profile
        self.controlRxBuffer.removeAll(keepingCapacity: true)
        self.supportsMLSD = false
        self.preferEPSVForPassive = false
        self.preferControlHostForPassiveSession = profile.forceControlHostForPassive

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

        // Dossier initial : évite un aller-retour PWD superflu si CWD confirme déjà un chemin absolu
        let requestedInitial = profile.initialPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !requestedInitial.isEmpty && requestedInitial != "." && requestedInitial != "/" {
            if let cwdReply = try? await sendCommand("CWD \(requestedInitial)"),
               cwdReply.isPositiveCompletion {
                if let embedded = parsePWDPath(from: cwdReply.message) {
                    currentRemotePath = FTPListingParser.normalizePath(embedded)
                } else if requestedInitial.hasPrefix("/") {
                    currentRemotePath = FTPListingParser.normalizePath(requestedInitial)
                } else if let pwdReply = try? await sendCommand("PWD"),
                          pwdReply.code == 257,
                          let extracted = parsePWDPath(from: pwdReply.message) {
                    currentRemotePath = FTPListingParser.normalizePath(extracted)
                } else {
                    currentRemotePath = FTPListingParser.normalizePath(requestedInitial)
                }
                log(.info, "Session FTP ouverte dans \(currentRemotePath)")
                return currentRemotePath
            }
        }

        if let pwdReply = try? await sendCommand("PWD"),
           pwdReply.code == 257,
           let extracted = parsePWDPath(from: pwdReply.message) {
            currentRemotePath = FTPListingParser.normalizePath(extracted)
        } else {
            currentRemotePath = requestedInitial.isEmpty ? "/" : FTPListingParser.normalizePath(requestedInitial)
        }

        log(.info, "Session FTP ouverte dans \(currentRemotePath)")
        return currentRemotePath
    }

    func disconnect() {
        controlConnection?.cancel()
        controlConnection = nil
        controlRxBuffer.removeAll(keepingCapacity: true)
        activeProfile = nil
        supportsMLSD = false
        preferEPSVForPassive = false
        preferControlHostForPassiveSession = false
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
        let targetPath = FTPListingParser.normalizePath(item.fullPath)
        if item.isDirectory {
            guard targetPath != "/" else {
                throw FTPError.serverError(550, "Impossible de supprimer le dossier racine.")
            }
            var visited: Set<String> = []
            try await deleteDirectory(path: targetPath, visited: &visited)
        } else {
            try await deleteFile(path: targetPath)
        }
    }

    private func deleteFile(path: String) async throws {
        let reply = try await sendCommand("DELE \(path)")
        if reply.isPositiveCompletion {
            return
        }

        // Repli pour serveurs FTP exigeant CWD dans le dossier parent puis DELE relatif
        let parent = FTPListingParser.parentPath(of: path)
        let name = (path as NSString).lastPathComponent
        if !name.isEmpty {
            let savedPath = currentRemotePath
            if (try? await changeDirectory(to: parent)) != nil {
                let relReply = try? await sendCommand("DELE \(name)")
                if currentRemotePath != savedPath {
                    _ = try? await changeDirectory(to: savedPath)
                }
                if let relReply, relReply.isPositiveCompletion {
                    return
                }
            }
        }

        throw FTPError.serverError(reply.code, reply.message)
    }

    private func deleteDirectory(path: String, visited: inout Set<String>) async throws {
        let normalized = FTPListingParser.normalizePath(path)
        guard normalized != "/" else { return }
        guard visited.insert(normalized).inserted else { return }

        let parent = FTPListingParser.parentPath(of: normalized)
        let savedPath = currentRemotePath

        // Quitte le dossier avant RMD pour éviter le refus « dossier actif » sur certains serveurs
        if currentRemotePath == normalized || currentRemotePath.hasPrefix(normalized + "/") {
            _ = try? await changeDirectory(to: parent)
        }

        let quickReply = try await sendCommand("RMD \(normalized)")
        if quickReply.isPositiveCompletion {
            if currentRemotePath != savedPath && savedPath != normalized && !savedPath.hasPrefix(normalized + "/") {
                _ = try? await changeDirectory(to: savedPath)
            }
            return
        }

        // Suppression récursive du contenu si le dossier n'est pas vide
        let listing = try await listDirectory(path: normalized)
        for child in listing.items {
            if child.isDirectory {
                try await deleteDirectory(path: child.fullPath, visited: &visited)
            } else {
                try await deleteFile(path: child.fullPath)
            }
        }

        _ = try? await changeDirectory(to: parent)
        let finalReply = try await sendCommand("RMD \(normalized)")
        if !finalReply.isPositiveCompletion {
            let folderName = (normalized as NSString).lastPathComponent
            if !folderName.isEmpty, currentRemotePath == parent {
                let relReply = try? await sendCommand("RMD \(folderName)")
                if let relReply, relReply.isPositiveCompletion {
                    return
                }
            }
            throw FTPError.serverError(finalReply.code, finalReply.message)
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
        var queriedSize = expectedSize
        if queriedSize == nil, let sizeReply = try? await sendCommand("SIZE \(remotePath)"), sizeReply.code == 213 {
            let digits = sizeReply.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if let parsed = Int64(digits) {
                queriedSize = parsed
            }
        }
        let totalSize = queriedSize

        if let fastSocket = try await openFastDataSocket(cancellationToken: cancellationToken) {
            fastSocket.attach(to: cancellationToken)
            defer {
                fastSocket.detachAndClose(gracefulWriteShutdown: false, cancellationToken: cancellationToken)
            }

            let dataTask = Task<Void, Error> {
                try await fastSocket.downloadFile(
                    to: destinationTempURL,
                    totalSize: totalSize,
                    cancellationToken: cancellationToken,
                    onProgress: onProgress
                )
            }

            do {
                let initReply = try await sendCommand("RETR \(remotePath)")
                guard initReply.isPositivePreliminary || initReply.isPositiveCompletion else {
                    fastSocket.abort(cancellationToken: cancellationToken)
                    _ = try? await dataTask.value
                    fastSocket.detachAndClose(gracefulWriteShutdown: false, cancellationToken: cancellationToken)
                    throw FTPError.serverError(initReply.code, initReply.message)
                }

                try await dataTask.value

                if initReply.isPositivePreliminary {
                    let doneReply = try await readReply()
                    guard doneReply.isPositiveCompletion else {
                        throw FTPError.serverError(doneReply.code, doneReply.message)
                    }
                }
                return
            } catch {
                fastSocket.abort(cancellationToken: cancellationToken)
                dataTask.cancel()
                _ = try? await dataTask.value
                fastSocket.detachAndClose(gracefulWriteShutdown: false, cancellationToken: cancellationToken)
                throw error
            }
        }

        if cancellationToken.isCancelled {
            throw FTPError.transferCancelled
        }

        // Repli NWConnection si l'ouverture socket POSIX directe est bloquée (ex: VPN applicatif)
        let nwQueue = DispatchQueue(label: "com.out.app.ftp.dl.\(UUID().uuidString)", qos: .userInitiated)
        let dataConn = try await openPassiveDataConnection(queue: nwQueue)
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
                queue: nwQueue,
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
        if let fastSocket = try await openFastDataSocket(cancellationToken: cancellationToken) {
            fastSocket.attach(to: cancellationToken)
            defer {
                fastSocket.detachAndClose(gracefulWriteShutdown: false, cancellationToken: cancellationToken)
            }

            let initReply = try await sendCommand("STOR \(remotePath)")
            guard initReply.isPositivePreliminary || initReply.isPositiveCompletion else {
                throw FTPError.serverError(initReply.code, initReply.message)
            }

            try await fastSocket.uploadFile(
                from: localURL,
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
            return
        }

        if cancellationToken.isCancelled {
            throw FTPError.transferCancelled
        }

        // Repli NWConnection si l'ouverture socket POSIX directe est bloquée (ex: VPN applicatif)
        let fileHandle: FileHandle
        do {
            fileHandle = try FileHandle(forReadingFrom: localURL)
        } catch {
            throw FTPError.fileAccessFailed(error.localizedDescription)
        }
        defer {
            try? fileHandle.close()
        }

        let nwQueue = DispatchQueue(label: "com.out.app.ftp.ul.\(UUID().uuidString)", qos: .userInitiated)
        let dataConn = try await openPassiveDataConnection(queue: nwQueue)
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
            queue: nwQueue,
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
        let rawData = try await fetchRawListingData(command: command)
        if let utf8 = String(data: rawData, encoding: .utf8) {
            return utf8
        }
        return String(data: rawData, encoding: .isoLatin1) ?? String(decoding: rawData, as: UTF8.self)
    }

    private func fetchRawListingData(command: String) async throws -> Data {
        let listingToken = FTPTransferCancellationToken()

        if let fastSocket = try await openFastDataSocket(cancellationToken: listingToken) {
            fastSocket.attach(to: listingToken)
            defer {
                fastSocket.detachAndClose(gracefulWriteShutdown: false, cancellationToken: listingToken)
            }

            let collectTask = Task<Data, Error> {
                try await fastSocket.readAllData(cancellationToken: listingToken)
            }

            do {
                return try await executeListingTransfer(command: command, collectTask: collectTask)
            } catch {
                fastSocket.abort(cancellationToken: listingToken)
                collectTask.cancel()
                _ = try? await collectTask.value
                throw error
            }
        }

        let dataConn = try await openPassiveDataConnection()
        defer { dataConn.cancel() }

        let collectTask = Task<Data, Error> {
            try await receiveAllData(connection: dataConn)
        }

        do {
            return try await executeListingTransfer(command: command, collectTask: collectTask)
        } catch {
            dataConn.cancel()
            collectTask.cancel()
            _ = try? await collectTask.value
            throw error
        }
    }

    private func executeListingTransfer(command: String, collectTask: Task<Data, Error>) async throws -> Data {
        let initReply = try await sendCommand(command)
        guard initReply.isPositivePreliminary || initReply.isPositiveCompletion else {
            throw FTPError.serverError(initReply.code, initReply.message)
        }

        let rawData = try await collectTask.value
        if initReply.isPositivePreliminary {
            let doneReply = try await readReply()
            guard doneReply.isPositiveCompletion else {
                throw FTPError.serverError(doneReply.code, doneReply.message)
            }
        }
        return rawData
    }

    private func openFastDataSocket(cancellationToken: FTPTransferCancellationToken) async throws -> FTPDataSocket? {
        let candidates = try await resolvePassiveEndpoints()
        do {
            let fast = try await FTPDataSocket.connectFirst(candidates: candidates, cancellationToken: cancellationToken)
            if fast.candidateIndex > 0 && !preferControlHostForPassiveSession {
                preferControlHostForPassiveSession = true
                if let host = activeProfile?.host {
                    log(.info, "Repli passif optimisé mémorisé sur \(host) pour la session.")
                }
            }
            return fast.socket
        } catch let ftpErr as FTPError {
            switch ftpErr {
            case .transferCancelled, .connectionRefused:
                throw ftpErr
            default:
                return nil
            }
        } catch {
            return nil
        }
    }

    private func resolvePassiveEndpoints() async throws -> [(host: String, port: UInt16)] {
        guard let profile = activeProfile else { throw FTPError.notConnected }
        let controlHost = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)

        if preferEPSVForPassive {
            let epsvReply = try await sendCommand("EPSV")
            if epsvReply.code == 229, let port = parseEPSVPort(epsvReply.message) {
                return [(controlHost, port)]
            }
            preferEPSVForPassive = false
        }

        let pasvReply = try await sendCommand("PASV")
        let useControl = preferControlHostForPassiveSession || profile.forceControlHostForPassive
        if pasvReply.code == 227,
           let parsed = parsePASVResponse(pasvReply.message, controlHost: controlHost, forceControlHost: useControl) {
            if parsed.host != controlHost {
                return [(parsed.host, parsed.port), (controlHost, parsed.port)]
            }
            return [(parsed.host, parsed.port)]
        }

        // Repli IPv6 / serveurs modernes : EPSV (mémorisé pour les prochains transferts)
        let epsvReply = try await sendCommand("EPSV")
        if epsvReply.code == 229, let port = parseEPSVPort(epsvReply.message) {
            preferEPSVForPassive = true
            return [(controlHost, port)]
        }

        throw FTPError.passiveModeFailed(pasvReply.message)
    }

    private func openPassiveDataConnection(queue: DispatchQueue? = nil) async throws -> NWConnection {
        let candidates = try await resolvePassiveEndpoints()
        var lastError: Error = FTPError.connectionTimeout
        for (index, target) in candidates.enumerated() {
            let timeout: TimeInterval = (candidates.count > 1 && index == 0) ? 3.5 : 8.0
            do {
                let conn = try await openTCPConnection(host: target.host, port: target.port, timeout: timeout, isDataChannel: true, queue: queue)
                if index > 0 && !preferControlHostForPassiveSession {
                    preferControlHostForPassiveSession = true
                }
                return conn
            } catch {
                lastError = error
                if candidates.count > 1 && index == 0 {
                    log(.info, "Canal passif \(target.host):\(target.port) indisponible, repli sur \(candidates[1].host):\(candidates[1].port)")
                }
            }
        }
        throw lastError
    }

    private func openTCPConnection(
        host: String,
        port: UInt16,
        timeout: TimeInterval,
        isDataChannel: Bool,
        queue overrideQueue: DispatchQueue? = nil
    ) async throws -> NWConnection {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw FTPError.invalidPort
        }

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.disableECN = true
        tcpOptions.disableAckStretching = isDataChannel
        tcpOptions.connectionTimeout = max(2, Int(timeout))
        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.includePeerToPeer = false
        params.preferNoProxies = true
        params.serviceClass = .responsiveData
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        let queue = overrideQueue ?? self.networkQueue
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
                        let delay: TimeInterval = (NetworkDiagnostics.posixErrorCode(from: error) == 61) ? 0.35 : 1.0
                        queue.asyncAfter(deadline: .now() + delay, execute: work)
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
        log(.cmd, redactedLog ?? command)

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
            log(.rsp, line)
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
        queue: DispatchQueue,
        totalSize: Int64?,
        cancellationToken: FTPTransferCancellationToken,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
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
            queue.async {
                pipeline.start()
            }
        }
    }

    private func streamUploadPipelined(
        connection: NWConnection,
        fileHandle: FileHandle,
        queue: DispatchQueue,
        totalBytes: Int64?,
        cancellationToken: FTPTransferCancellationToken,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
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
            queue.async {
                pipeline.start()
            }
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

    private func log(_ direction: FTPLogEntry.Direction, _ message: String) {
        let cb = onLog
        Task { @MainActor in
            cb(direction, message)
        }
    }
}
