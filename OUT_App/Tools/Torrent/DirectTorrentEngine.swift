import Foundation
import Network

// MARK: - Moteur BitTorrent P2P natif (Trackers HTTP/UDP + DHT BEP 5 + BEP 9 Magnet + Téléchargement ciblé par pièces SHA-1)

enum DirectTorrentEngine {

    // MARK: - Modèles internes réseau

    struct PeerEndpoint: Hashable, Sendable {
        let host: String
        let port: UInt16
    }

    private enum WireMessage {
        case keepAlive
        case choke
        case unchoke
        case interested
        case notInterested
        case have(Int)
        case bitfield([UInt8])
        case haveAll
        case haveNone
        case piece(index: Int, begin: Int, block: [UInt8])
        case rejectRequest(index: Int, begin: Int, length: Int)
        case extended(id: UInt8, payload: [UInt8])
        case other(UInt8)
    }

    // Trackers publics fiables (UDP + HTTPS + HTTP) utilisés en renfort si le magnet en a peu ou aucun
    private static let fallbackPublicTrackers: [String] = [
        "udp://tracker.opentrackr.org:1337/announce",
        "https://tracker.opentrackr.org:443/announce",
        "udp://open.stealth.si:80/announce",
        "udp://tracker.torrent.eu.org:451/announce",
        "udp://exodus.desync.com:6969/announce",
        "udp://explodie.org:6969/announce",
        "https://tracker.tamersunion.org:443/announce",
        "https://tracker.gbitt.info:443/announce",
        "http://tracker.openbittorrent.com:80/announce",
        "udp://tracker.bittor.pw:1337/announce"
    ]

    private static let dhtBootstrapNodes: [(host: String, port: UInt16)] = [
        ("router.bittorrent.com", 6881),
        ("dht.transmissionbt.com", 6881),
        ("router.utorrent.com", 6881),
        ("dht.libtorrent.org", 25401)
    ]

    private static let blockSize = 16_384

    // MARK: - API publique : Récupération métadonnées Magnet (BEP 9)

    static func fetchMagnetMetadata(
        infoHashHex: String,
        trackers: [String],
        displayName: String?,
        onStatus: @escaping (String) -> Void
    ) async throws -> TorrentSourceManifest {
        guard let infoHashBytes = TorrentBencodeParser.hexTo20Bytes(infoHashHex) else {
            throw TorrentToolError.invalidMagnet("Empreinte info_hash invalide.")
        }

        let peerID = generatePeerID()
        onStatus("Recherche de pairs (Trackers & DHT)...")
        let discovered = await discoverPeers(
            infoHashBytes: infoHashBytes,
            peerID: peerID,
            trackers: trackers,
            maxPeers: 60
        )

        guard !discovered.isEmpty else {
            throw TorrentToolError.networkFailure("Aucun pair P2P trouvé pour ce magnet via les trackers ou la DHT.")
        }

        onStatus("Récupération de l'arborescence (\(discovered.count) pairs trouvés)...")
        let rawInfoData = try await fetchUtMetadataFromPeers(
            peers: discovered,
            infoHashBytes: infoHashBytes,
            peerID: peerID
        )

        let fullTorrentData = TorrentBencodeParser.wrapRawInfoDictionary(rawInfoData, trackers: trackers)
        let manifest = try TorrentBencodeParser.parseTorrentFile(data: fullTorrentData, fileNameHint: displayName)
        return TorrentSourceManifest(
            id: manifest.id,
            title: manifest.title,
            kind: .magnet,
            infoHash: manifest.infoHash,
            magnetURI: manifest.magnetURI,
            rawTorrentData: fullTorrentData,
            trackers: Array(Set(manifest.trackers + trackers)),
            files: manifest.files,
            rootFolders: manifest.rootFolders,
            rootFiles: manifest.rootFiles,
            totalBytes: manifest.totalBytes,
            debridProvider: nil,
            debridTorrentID: nil,
            debridStatus: "Prêt en P2P direct (\(discovered.count) pairs)",
            createdAt: Date(),
            notes: "Métadonnées P2P · \(manifest.files.count) fichier(s)"
        )
    }

    // MARK: - API publique : Téléchargement ciblé P2P d'UN SEUL fichier

    static func downloadSingleFile(
        torrentData: Data,
        extraTrackers: [String],
        targetFileIndex: Int,
        targetPath: String,
        targetSizeBytes: Int64,
        destinationDirectory: URL,
        outputFileName: String,
        onStatus: @escaping (String) -> Void,
        onProgress: @escaping (Int64, Int64, Double, Int) -> Void
    ) async throws -> URL {
        let layout = try TorrentBencodeParser.parseBitTorrentLayout(from: torrentData)

        let matchedSpan = layout.files.first(where: { $0.fileIndex == targetFileIndex })
            ?? layout.files.first(where: { $0.path.caseInsensitiveCompare(targetPath) == .orderedSame })
            ?? layout.files.first(where: {
                ($0.path as NSString).lastPathComponent.caseInsensitiveCompare(outputFileName) == .orderedSame
                    && (targetSizeBytes <= 0 || $0.length == targetSizeBytes)
            })
            ?? layout.files.first

        guard let targetSpan = matchedSpan else {
            throw TorrentToolError.noDownloadLinkFound
        }

        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        if targetSpan.length == 0 {
            let finalURL = uniqueDestinationURL(in: destinationDirectory, fileName: sanitizeFileName(outputFileName))
            FileManager.default.createFile(atPath: finalURL.path, contents: Data())
            onProgress(0, 0, 0, 0)
            return finalURL
        }

        let targetStart = targetSpan.byteOffset
        let targetEnd = targetStart + targetSpan.length
        let firstPiece = Int(targetStart / layout.pieceLength)
        let lastPiece = Int((targetEnd - 1) / layout.pieceLength)

        let peerID = generatePeerID()
        let mergedTrackers = Array(Set(layout.trackers + extraTrackers))

        onStatus("Recherche des sources P2P...")
        let initialPeers = await discoverPeers(
            infoHashBytes: layout.infoHashBytes,
            peerID: peerID,
            trackers: mergedTrackers,
            maxPeers: 90
        )

        guard !initialPeers.isEmpty else {
            throw TorrentToolError.networkFailure("Aucun pair disponible sur ce torrent pour le moment.")
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("out_p2p_\(UUID().uuidString).part")
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        let handle = try FileHandle(forUpdating: tempURL)

        let coordinator = PieceDownloadCoordinator(
            layout: layout,
            firstPiece: firstPiece,
            lastPiece: lastPiece,
            targetStart: targetStart,
            targetEnd: targetEnd,
            outputHandle: handle,
            initialPeers: initialPeers
        )

        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: tempURL)
        }

        let workerCount = min(14, max(4, initialPeers.count))
        var latestReannounce = Date()
        var discoveryRetries = 0
        let transferStartedAt = Date()

        onStatus("Connexion aux pairs P2P...")

        try await withThrowingTaskGroup(of: Void.self) { group in
            // Boucle de supervision / progression
            group.addTask {
                var lastBytes: Int64 = 0
                var lastSample = Date()
                var smoothSpeed: Double = 0

                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds: 350_000_000)
                    await coordinator.reclaimStalledPieces()

                    let snap = await coordinator.snapshot()
                    let now = Date()
                    let dt = now.timeIntervalSince(lastSample)
                    if dt >= 0.3 {
                        let inst = Double(max(0, snap.verifiedTargetBytes - lastBytes)) / dt
                        smoothSpeed = smoothSpeed <= 0 ? inst : (smoothSpeed * 0.6 + inst * 0.4)
                        lastBytes = snap.verifiedTargetBytes
                        lastSample = now
                    }

                    onProgress(snap.verifiedTargetBytes, snap.totalTargetBytes, smoothSpeed, snap.activePeers)

                    if snap.isFinished {
                        return
                    }

                    if snap.activePeers == 0 && snap.pendingPeerCount == 0 && snap.verifiedTargetBytes == 0
                        && discoveryRetries >= 2 && now.timeIntervalSince(transferStartedAt) > 60 {
                        throw TorrentToolError.networkFailure("Aucun pair P2P disponible pour envoyer ce fichier actuellement.")
                    }

                    // Ré-interroge les trackers/DHT si on manque de pairs en cours de route
                    if snap.pendingPeerCount == 0 && snap.activePeers < 2 && now.timeIntervalSince(latestReannounce) > 10 {
                        latestReannounce = now
                        discoveryRetries += 1
                        let fresh = await discoverPeers(
                            infoHashBytes: layout.infoHashBytes,
                            peerID: peerID,
                            trackers: mergedTrackers,
                            maxPeers: 80
                        )
                        await coordinator.enqueuePeers(fresh)
                    }
                }
            }

            for _ in 0..<workerCount {
                group.addTask {
                    await runPeerDownloadWorker(
                        coordinator: coordinator,
                        infoHashBytes: layout.infoHashBytes,
                        peerID: peerID,
                        totalPiecesCount: layout.pieceHashes.count
                    )
                }
            }

            // Attend la tâche de supervision : dès qu'elle sort sans erreur, tout le fichier est vérifié
            for try await _ in group {
                let done = await coordinator.isCompleted()
                if done {
                    group.cancelAll()
                    break
                }
            }
        }

        let completed = await coordinator.isCompleted()
        guard completed else {
            throw TorrentToolError.networkFailure("Transfert interrompu avant la fin des pièces requises.")
        }

        try handle.synchronize()
        try handle.close()

        let finalName = sanitizeFileName(outputFileName)
        let destURL = uniqueDestinationURL(in: destinationDirectory, fileName: finalName)
        if FileManager.default.fileExists(atPath: destURL.path) {
            try FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.moveItem(at: tempURL, to: destURL)
        return destURL
    }

    // MARK: - Découverte des pairs (Trackers HTTP/HTTPS + Trackers UDP + DHT BEP 5)

    static func discoverPeers(
        infoHashBytes: [UInt8],
        peerID: [UInt8],
        trackers: [String],
        maxPeers: Int
    ) async -> [PeerEndpoint] {
        var combinedTrackers = trackers
        for pub in fallbackPublicTrackers where !combinedTrackers.contains(pub) {
            combinedTrackers.append(pub)
        }

        let limitedTrackers = Array(combinedTrackers.prefix(16))
        var discovered: Set<PeerEndpoint> = []

        await withTaskGroup(of: [PeerEndpoint].self) { group in
            for tr in limitedTrackers {
                group.addTask {
                    await announceToTracker(trackerURLString: tr, infoHashBytes: infoHashBytes, peerID: peerID)
                }
            }
            group.addTask {
                await queryMainlineDHT(infoHashBytes: infoHashBytes, maxNodesToFollow: 14)
            }

            for await batch in group {
                for p in batch {
                    discovered.insert(p)
                }
            }
        }

        return Array(discovered.prefix(maxPeers))
    }

    private static func announceToTracker(
        trackerURLString: String,
        infoHashBytes: [UInt8],
        peerID: [UInt8]
    ) async -> [PeerEndpoint] {
        let lower = trackerURLString.lowercased()
        if lower.hasPrefix("udp://") {
            guard let url = URL(string: trackerURLString),
                  let host = url.host else { return [] }
            let port = UInt16(url.port ?? 80)
            return (try? await announceUDPTracker(host: host, port: port, infoHashBytes: infoHashBytes, peerID: peerID)) ?? []
        } else if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return (try? await announceHTTPTracker(baseURLString: trackerURLString, infoHashBytes: infoHashBytes, peerID: peerID)) ?? []
        }
        return []
    }

    private static func announceHTTPTracker(
        baseURLString: String,
        infoHashBytes: [UInt8],
        peerID: [UInt8]
    ) async throws -> [PeerEndpoint] {
        let sep = baseURLString.contains("?") ? "&" : "?"
        let hashPct = percentEncodeRawBytes(infoHashBytes)
        let peerPct = percentEncodeRawBytes(peerID)
        let fullURLString = "\(baseURLString)\(sep)info_hash=\(hashPct)&peer_id=\(peerPct)&port=6881&uploaded=0&downloaded=0&left=1000000&compact=1&numwant=60&event=started"

        guard let url = URL(string: fullURLString) else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        req.setValue("OUT/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return []
        }

        let (root, _) = try TorrentBencodeParser.decodePrefix([UInt8](data))
        var result: [PeerEndpoint] = []

        if let compact = root.dictValue(for: "peers")?.rawBytesValue() {
            result.append(contentsOf: parseCompactIPv4Peers(compact))
        } else if let peerDicts = root.dictValue(for: "peers")?.listValue() {
            for item in peerDicts {
                if let ip = item.dictValue(for: "ip")?.stringValue(),
                   let portInt = item.dictValue(for: "port")?.int64Value(),
                   portInt > 0 && portInt <= 65535 {
                    result.append(PeerEndpoint(host: ip, port: UInt16(portInt)))
                }
            }
        }
        return result
    }

    private static func announceUDPTracker(
        host: String,
        port: UInt16,
        infoHashBytes: [UInt8],
        peerID: [UInt8]
    ) async throws -> [PeerEndpoint] {
        let txID = UInt32.random(in: 1...UInt32.max)
        var connectReq = Data()
        appendBigEndian(UInt64(0x41727101980), to: &connectReq)
        appendBigEndian(UInt32(0), to: &connectReq)
        appendBigEndian(txID, to: &connectReq)

        let connSocket = UDPExchangeSocket(host: host, port: port)
        defer { connSocket.close() }
        try await connSocket.connect(timeoutSeconds: 3.5)

        let connectResp = try await connSocket.sendAndReceive(connectReq, timeoutSeconds: 3.5)
        let cb = [UInt8](connectResp)
        guard cb.count >= 16,
              readUInt32(cb, at: 0) == 0,
              readUInt32(cb, at: 4) == txID else {
            return []
        }
        let connectionID = readUInt64(cb, at: 8)

        let announceTx = UInt32.random(in: 1...UInt32.max)
        var ann = Data()
        appendBigEndian(connectionID, to: &ann)
        appendBigEndian(UInt32(1), to: &ann)
        appendBigEndian(announceTx, to: &ann)
        ann.append(contentsOf: infoHashBytes)
        ann.append(contentsOf: peerID)
        appendBigEndian(UInt64(0), to: &ann) // downloaded
        appendBigEndian(UInt64(1_000_000), to: &ann) // left
        appendBigEndian(UInt64(0), to: &ann) // uploaded
        appendBigEndian(UInt32(2), to: &ann) // started
        appendBigEndian(UInt32(0), to: &ann) // ip
        appendBigEndian(UInt32.random(in: 1...UInt32.max), to: &ann) // key
        appendBigEndian(UInt32(bitPattern: -1), to: &ann) // num_want = -1
        appendBigEndian(UInt16(6881), to: &ann) // port

        let annResp = try await connSocket.sendAndReceive(ann, timeoutSeconds: 4.0)
        let ab = [UInt8](annResp)
        guard ab.count >= 20,
              readUInt32(ab, at: 0) == 1,
              readUInt32(ab, at: 4) == announceTx else {
            return []
        }
        return parseCompactIPv4Peers(Array(ab[20...]))
    }

    private static func queryMainlineDHT(infoHashBytes: [UInt8], maxNodesToFollow: Int) async -> [PeerEndpoint] {
        let myNodeID = (0..<20).map { _ in UInt8.random(in: 0...255) }
        var foundPeers: Set<PeerEndpoint> = []
        var visitedNodes: Set<PeerEndpoint> = []
        var frontier: [(nodeID: [UInt8]?, endpoint: PeerEndpoint)] = []

        func buildGetPeersPacket() -> Data {
            let args: TorrentBencodeParser.BencodeNode = .dictionary([
                (key: Array("id".utf8), value: .bytes(myNodeID)),
                (key: Array("info_hash".utf8), value: .bytes(infoHashBytes))
            ], rawStart: 0, rawEnd: 0)
            let msg: TorrentBencodeParser.BencodeNode = .dictionary([
                (key: Array("a".utf8), value: args),
                (key: Array("q".utf8), value: .bytes(Array("get_peers".utf8))),
                (key: Array("t".utf8), value: .bytes(Array("ot".utf8))),
                (key: Array("y".utf8), value: .bytes(Array("q".utf8)))
            ], rawStart: 0, rawEnd: 0)
            return TorrentBencodeParser.encode(msg)
        }

        func xorCloser(_ a: [UInt8]?, _ b: [UInt8]?) -> Bool {
            guard let lhs = a, lhs.count == 20 else { return false }
            guard let rhs = b, rhs.count == 20 else { return true }
            for i in 0..<20 {
                let da = lhs[i] ^ infoHashBytes[i]
                let db = rhs[i] ^ infoHashBytes[i]
                if da != db { return da < db }
            }
            return false
        }

        let queryPayload = buildGetPeersPacket()

        // Étape 1 : Noeuds bootstrap Mainline DHT
        await withTaskGroup(of: (peers: [PeerEndpoint], nodes: [(nodeID: [UInt8], endpoint: PeerEndpoint)]).self) { group in
            for bootstrap in dhtBootstrapNodes {
                group.addTask {
                    await singleDHTQuery(host: bootstrap.host, port: bootstrap.port, payload: queryPayload)
                }
            }
            for await res in group {
                res.peers.forEach { foundPeers.insert($0) }
                for n in res.nodes where !visitedNodes.contains(n.endpoint) {
                    frontier.append((n.nodeID, n.endpoint))
                }
            }
        }

        // Étapes 2 à 4 : Descente itérative Kademlia vers les noeuds les plus proches de l'infoHash
        for _ in 0..<3 {
            if foundPeers.count >= 45 || frontier.isEmpty { break }
            let sorted = frontier.sorted { xorCloser($0.nodeID, $1.nodeID) }
            var batch: [PeerEndpoint] = []
            var remaining: [(nodeID: [UInt8]?, endpoint: PeerEndpoint)] = []

            for candidate in sorted {
                if visitedNodes.contains(candidate.endpoint) { continue }
                if batch.count < maxNodesToFollow {
                    visitedNodes.insert(candidate.endpoint)
                    batch.append(candidate.endpoint)
                } else {
                    remaining.append(candidate)
                }
            }
            frontier = remaining
            if batch.isEmpty { break }

            await withTaskGroup(of: (peers: [PeerEndpoint], nodes: [(nodeID: [UInt8], endpoint: PeerEndpoint)]).self) { group in
                for ep in batch {
                    group.addTask {
                        await singleDHTQuery(host: ep.host, port: ep.port, payload: queryPayload)
                    }
                }
                for await res in group {
                    res.peers.forEach { foundPeers.insert($0) }
                    for n in res.nodes where !visitedNodes.contains(n.endpoint) {
                        frontier.append((n.nodeID, n.endpoint))
                    }
                }
            }
        }

        return Array(foundPeers)
    }

    private static func singleDHTQuery(
        host: String,
        port: UInt16,
        payload: Data
    ) async -> (peers: [PeerEndpoint], nodes: [(nodeID: [UInt8], endpoint: PeerEndpoint)]) {
        let sock = UDPExchangeSocket(host: host, port: port)
        defer { sock.close() }
        do {
            try await sock.connect(timeoutSeconds: 2.5)
            let resp = try await sock.sendAndReceive(payload, timeoutSeconds: 2.5)
            let (root, _) = try TorrentBencodeParser.decodePrefix([UInt8](resp))
            guard let rDict = root.dictValue(for: "r") else { return ([], []) }

            var peers: [PeerEndpoint] = []
            if let vals = rDict.dictValue(for: "values")?.listValue() {
                for v in vals {
                    if let raw = v.rawBytesValue() {
                        peers.append(contentsOf: parseCompactIPv4Peers(raw))
                    }
                }
            }

            var nodes: [(nodeID: [UInt8], endpoint: PeerEndpoint)] = []
            if let compactNodes = rDict.dictValue(for: "nodes")?.rawBytesValue() {
                var idx = 0
                while idx + 26 <= compactNodes.count {
                    let nid = Array(compactNodes[idx..<(idx + 20)])
                    let ip0 = compactNodes[idx + 20]
                    let ip1 = compactNodes[idx + 21]
                    let ip2 = compactNodes[idx + 22]
                    let ip3 = compactNodes[idx + 23]
                    let p = (UInt16(compactNodes[idx + 24]) << 8) | UInt16(compactNodes[idx + 25])
                    if p > 0 && ip0 != 0 && ip0 != 127 {
                        nodes.append((nid, PeerEndpoint(host: "\(ip0).\(ip1).\(ip2).\(ip3)", port: p)))
                    }
                    idx += 26
                }
            }
            return (peers, nodes)
        } catch {
            return ([], [])
        }
    }

    // MARK: - BEP 9 ut_metadata : Extraction complète du dictionnaire info d'un Magnet

    private static func fetchUtMetadataFromPeers(
        peers: [PeerEndpoint],
        infoHashBytes: [UInt8],
        peerID: [UInt8]
    ) async throws -> Data {
        let maxTry = min(peers.count, 50)
        let batchSize = 12
        var cursor = 0

        while cursor < maxTry {
            let end = min(cursor + batchSize, maxTry)
            let batch = Array(peers[cursor..<end])

            let found: Data? = await withTaskGroup(of: Data?.self) { group in
                for peer in batch {
                    group.addTask {
                        try? await fetchMetadataFromSinglePeer(
                            peer: peer,
                            infoHashBytes: infoHashBytes,
                            peerID: peerID
                        )
                    }
                }
                for await candidate in group {
                    if let validData = candidate {
                        group.cancelAll()
                        return validData
                    }
                }
                return nil
            }

            if let validData = found {
                return validData
            }
            cursor = end
        }

        throw TorrentToolError.networkFailure("Aucun pair joignable n'a fourni les métadonnées de ce magnet.")
    }

    private static func fetchMetadataFromSinglePeer(
        peer: PeerEndpoint,
        infoHashBytes: [UInt8],
        peerID: [UInt8]
    ) async throws -> Data {
        let socket = TCPPeerSocket(host: peer.host, port: peer.port)
        defer { socket.close() }

        try await socket.connect(timeoutSeconds: 4.5)
        let handshake = buildBitTorrentHandshake(infoHashBytes: infoHashBytes, peerID: peerID)
        try await socket.send(handshake)

        let peerHandshake = try await socket.readExact(68, timeoutSeconds: 4.5)
        guard peerHandshake.count == 68,
              peerHandshake[0] == 19,
              Array(peerHandshake[28..<48]) == infoHashBytes else {
            throw TorrentToolError.networkFailure("Handshake incompatible.")
        }

        // Vérifie support BEP 10 Extension Protocol
        guard (peerHandshake[25] & 0x10) != 0 else {
            throw TorrentToolError.networkFailure("Pair sans support ut_metadata.")
        }

        let ourExtID: UInt8 = 1
        try await socket.send(buildExtendedHandshakeMessage(utMetadataID: ourExtID, utPexID: 2))

        var remoteUtMetadataID: UInt8?
        var metadataSize: Int = 0
        var piecesReceived: [Int: [UInt8]] = [:]
        var expectedPieceCount = 0

        let deadline = Date().addingTimeInterval(14.0)
        while Date() < deadline {
            let remaining = max(1.0, deadline.timeIntervalSinceNow)
            guard let msg = try await socket.readWireMessage(timeoutSeconds: remaining) else { continue }

            if case .extended(let extID, let payload) = msg {
                if extID == 0 {
                    let (dict, _) = try TorrentBencodeParser.decodePrefix(payload)
                    guard let mDict = dict.dictValue(for: "m"),
                          let utMeta = mDict.dictValue(for: "ut_metadata")?.int64Value(),
                          utMeta > 0 && utMeta <= 255,
                          let size64 = dict.dictValue(for: "metadata_size")?.int64Value(),
                          size64 > 0, size64 < 32_000_000 else {
                        throw TorrentToolError.networkFailure("Métadonnées absentes sur ce pair.")
                    }
                    remoteUtMetadataID = UInt8(utMeta)
                    metadataSize = Int(size64)
                    expectedPieceCount = (metadataSize + blockSize - 1) / blockSize

                    if let peerMetaID = remoteUtMetadataID {
                        for idx in 0..<expectedPieceCount {
                            try await socket.send(buildUtMetadataRequest(peerUtMetadataID: peerMetaID, pieceIndex: idx))
                        }
                    }
                } else if extID == ourExtID && expectedPieceCount > 0 {
                    let (header, dataOffset) = try TorrentBencodeParser.decodePrefix(payload)
                    let msgType = header.dictValue(for: "msg_type")?.int64Value() ?? -1
                    let pieceIdx = Int(header.dictValue(for: "piece")?.int64Value() ?? -1)
                    if msgType == 2 {
                        throw TorrentToolError.networkFailure("Requête ut_metadata refusée.")
                    }
                    if msgType == 1 && pieceIdx >= 0 && pieceIdx < expectedPieceCount && dataOffset <= payload.count {
                        piecesReceived[pieceIdx] = Array(payload[dataOffset...])
                        if piecesReceived.count == expectedPieceCount {
                            var assembled: [UInt8] = []
                            assembled.reserveCapacity(metadataSize)
                            for i in 0..<expectedPieceCount {
                                guard let chunk = piecesReceived[i] else {
                                    throw TorrentToolError.networkFailure("Pièce metadata manquante.")
                                }
                                assembled.append(contentsOf: chunk)
                            }
                            guard assembled.count == metadataSize else {
                                throw TorrentToolError.networkFailure("Taille metadata incorrecte.")
                            }
                            let digest = TorrentBencodeParser.sha1Bytes(of: assembled[0..<assembled.count])
                            guard digest == infoHashBytes else {
                                throw TorrentToolError.networkFailure("Empreinte SHA-1 metadata invalide.")
                            }
                            return Data(assembled)
                        }
                    }
                }
            }
        }

        throw TorrentToolError.networkFailure("Délai dépassé pour ut_metadata.")
    }

    // MARK: - Coordinateur & Workers de téléchargement par pièces ciblées

    fileprivate actor PieceDownloadCoordinator {
        struct ProgressSnapshot {
            let verifiedTargetBytes: Int64
            let totalTargetBytes: Int64
            let activePeers: Int
            let pendingPeerCount: Int
            let isFinished: Bool
        }

        private struct InFlightPiece {
            var buffer: [UInt8]
            var expectedLength: Int
            var requestedOffsets: Set<Int>
            var receivedOffsets: Set<Int>
            var lastActivityAt: Date
        }

        let layout: TorrentBencodeParser.BitTorrentLayout
        let firstPiece: Int
        let lastPiece: Int
        let targetStart: Int64
        let targetEnd: Int64
        private let outputHandle: FileHandle

        private var pendingPeers: [PeerEndpoint]
        private var seenPeers: Set<PeerEndpoint>
        private var missingPieces: [Int]
        private var verifiedPieces: Set<Int> = []
        private var inFlight: [Int: InFlightPiece] = [:]
        private var activePeerIDs: Set<UUID> = []
        private var verifiedTargetBytes: Int64 = 0
        private var isCancelled: Bool = false
        private var rangeWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]

        init(
            layout: TorrentBencodeParser.BitTorrentLayout,
            firstPiece: Int,
            lastPiece: Int,
            targetStart: Int64,
            targetEnd: Int64,
            outputHandle: FileHandle,
            initialPeers: [PeerEndpoint]
        ) {
            self.layout = layout
            self.firstPiece = firstPiece
            self.lastPiece = lastPiece
            self.targetStart = targetStart
            self.targetEnd = targetEnd
            self.outputHandle = outputHandle
            self.pendingPeers = initialPeers
            self.seenPeers = Set(initialPeers)
            self.missingPieces = Array(firstPiece...lastPiece)
        }

        func takeNextPeer() -> PeerEndpoint? {
            guard !pendingPeers.isEmpty else { return nil }
            return pendingPeers.removeFirst()
        }

        func enqueuePeers(_ newPeers: [PeerEndpoint]) {
            for p in newPeers where !seenPeers.contains(p) {
                seenPeers.insert(p)
                pendingPeers.append(p)
            }
        }

        func registerActivePeer(_ id: UUID) {
            activePeerIDs.insert(id)
        }

        func unregisterActivePeer(_ id: UUID) {
            activePeerIDs.remove(id)
        }

        func isCompleted() -> Bool {
            verifiedPieces.count >= (lastPiece - firstPiece + 1)
        }

        func snapshot() -> ProgressSnapshot {
            ProgressSnapshot(
                verifiedTargetBytes: min(verifiedTargetBytes, targetEnd - targetStart),
                totalTargetBytes: max(0, targetEnd - targetStart),
                activePeers: activePeerIDs.count,
                pendingPeerCount: pendingPeers.count,
                isFinished: isCompleted()
            )
        }

        func reclaimStalledPieces() {
            let now = Date()
            var stalled: [Int] = []
            for (idx, state) in inFlight {
                if now.timeIntervalSince(state.lastActivityAt) > 14.0 {
                    stalled.append(idx)
                }
            }
            for idx in stalled {
                inFlight.removeValue(forKey: idx)
                if !verifiedPieces.contains(idx) && !missingPieces.contains(idx) {
                    missingPieces.insert(idx, at: 0)
                }
            }
            wakeRangeWaiters()
        }

        func cancelAllWaiters() {
            isCancelled = true
            wakeRangeWaiters()
        }

        private func wakeRangeWaiters() {
            guard !rangeWaiters.isEmpty else { return }
            let pending = Array(rangeWaiters.values)
            rangeWaiters.removeAll()
            for cont in pending {
                cont.resume(returning: !isCancelled)
            }
        }

        /// Prépare l'ordre de téléchargement optimal pour le streaming vidéo : début du fichier + fin (atome moov MP4).
        func prepareVideoStreamingOrder() {
            guard firstPiece <= lastPiece else { return }
            var priority: [Int] = []
            let headEnd = min(lastPiece, firstPiece + 3)
            for p in firstPiece...headEnd {
                priority.append(p)
            }
            if lastPiece > headEnd {
                let tailStart = max(headEnd + 1, lastPiece - 1)
                for p in tailStart...lastPiece {
                    priority.append(p)
                }
            }
            for p in priority.reversed() {
                if let pos = missingPieces.firstIndex(of: p) {
                    missingPieces.remove(at: pos)
                    missingPieces.insert(p, at: 0)
                }
            }
        }

        /// Priorise immédiatement les pièces correspondant à un déplacement (seek / avance rapide) du lecteur vidéo.
        func prioritizeByteRange(fileOffset: Int64, byteCount: Int64) {
            guard firstPiece <= lastPiece, layout.pieceLength > 0 else { return }
            let clampedStart = max(targetStart, targetStart + fileOffset)
            let clampedEnd = min(targetEnd, clampedStart + max(1, byteCount))
            guard clampedEnd > clampedStart else { return }

            let pStart = max(firstPiece, Int(clampedStart / layout.pieceLength))
            let pEnd = min(lastPiece, Int((clampedEnd - 1) / layout.pieceLength))
            guard pStart <= pEnd else { return }

            for p in (pStart...pEnd).reversed() {
                if verifiedPieces.contains(p) || inFlight[p] != nil {
                    continue
                }
                if let pos = missingPieces.firstIndex(of: p) {
                    missingPieces.remove(at: pos)
                }
                missingPieces.insert(p, at: 0)
            }
        }

        func isByteRangeVerified(fileOffset: Int64, length: Int) -> Bool {
            guard length > 0, layout.pieceLength > 0 else { return true }
            let globalStart = max(targetStart, targetStart + fileOffset)
            let globalEnd = min(targetEnd, globalStart + Int64(length))
            guard globalEnd > globalStart else { return true }

            let pStart = max(firstPiece, Int(globalStart / layout.pieceLength))
            let pEnd = min(lastPiece, Int((globalEnd - 1) / layout.pieceLength))
            guard pStart <= pEnd else { return true }

            for p in pStart...pEnd {
                if !verifiedPieces.contains(p) {
                    return false
                }
            }
            return true
        }

        func waitForByteRange(fileOffset: Int64, length: Int, timeoutSeconds: TimeInterval) async -> Bool {
            if isCancelled { return false }
            prioritizeByteRange(fileOffset: fileOffset, byteCount: max(Int64(length), layout.pieceLength * 3))
            if isByteRangeVerified(fileOffset: fileOffset, length: length) {
                return true
            }

            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while !isCancelled && !Task.isCancelled && Date() < deadline {
                let keepWaiting = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                    if self.isCancelled || self.isByteRangeVerified(fileOffset: fileOffset, length: length) {
                        cont.resume(returning: !self.isCancelled)
                        return
                    }
                    self.rangeWaiters[UUID()] = cont
                }
                if !keepWaiting { return false }
                if isByteRangeVerified(fileOffset: fileOffset, length: length) {
                    return true
                }
            }
            return isByteRangeVerified(fileOffset: fileOffset, length: length)
        }

        /// Assigne un prochain bloc `(pieceIndex, begin, length)` disponible sur le bitfield du pair.
        func nextBlockRequests(for availablePieces: Set<Int>, peerHasAll: Bool, maxRequests: Int) -> [(index: Int, begin: Int, length: Int)] {
            var tasks: [(Int, Int, Int)] = []

            // 1. Complète d'abord les pièces déjà commencées pour valider le SHA-1 au plus vite
            for (pieceIdx, var state) in inFlight {
                guard peerHasAll || availablePieces.contains(pieceIdx) else { continue }
                var offset = 0
                while offset < state.expectedLength && tasks.count < maxRequests {
                    if !state.receivedOffsets.contains(offset) && !state.requestedOffsets.contains(offset) {
                        let reqLen = min(blockSize, state.expectedLength - offset)
                        state.requestedOffsets.insert(offset)
                        state.lastActivityAt = Date()
                        inFlight[pieceIdx] = state
                        tasks.append((pieceIdx, offset, reqLen))
                    }
                    offset += blockSize
                }
                if tasks.count >= maxRequests { return tasks }
            }

            // 2. Sinon démarre une nouvelle pièce encore manquante
            while tasks.count < maxRequests,
                  let pickPos = missingPieces.firstIndex(where: { peerHasAll || availablePieces.contains($0) }) {
                let pieceIdx = missingPieces.remove(at: pickPos)
                let len = pieceByteLength(pieceIdx)
                var state = InFlightPiece(
                    buffer: [UInt8](repeating: 0, count: len),
                    expectedLength: len,
                    requestedOffsets: [],
                    receivedOffsets: [],
                    lastActivityAt: Date()
                )
                var offset = 0
                while offset < len && tasks.count < maxRequests {
                    let reqLen = min(blockSize, len - offset)
                    state.requestedOffsets.insert(offset)
                    tasks.append((pieceIdx, offset, reqLen))
                    offset += blockSize
                }
                inFlight[pieceIdx] = state
            }

            return tasks
        }

        func releaseRequestedBlock(pieceIndex: Int, begin: Int) {
            guard var state = inFlight[pieceIndex] else { return }
            state.requestedOffsets.remove(begin)
            inFlight[pieceIndex] = state
        }

        func storeReceivedBlock(pieceIndex: Int, begin: Int, block: [UInt8]) {
            guard !verifiedPieces.contains(pieceIndex),
                  var state = inFlight[pieceIndex],
                  begin >= 0,
                  begin + block.count <= state.expectedLength else {
                return
            }

            state.buffer.replaceSubrange(begin..<(begin + block.count), with: block)
            state.receivedOffsets.insert(begin)
            state.requestedOffsets.remove(begin)
            state.lastActivityAt = Date()
            inFlight[pieceIndex] = state

            let expectedBlockCount = (state.expectedLength + blockSize - 1) / blockSize
            if state.receivedOffsets.count >= expectedBlockCount {
                // Vérifie le SHA-1 exact de la pièce
                let digest = TorrentBencodeParser.sha1Bytes(of: state.buffer[0..<state.expectedLength])
                let expectedHash = [UInt8](layout.pieceHashes[pieceIndex])
                inFlight.removeValue(forKey: pieceIndex)

                if digest == expectedHash {
                    verifiedPieces.insert(pieceIndex)
                    writeVerifiedPieceOverlap(pieceIndex: pieceIndex, pieceData: state.buffer)
                } else {
                    // Pièce corrompue -> remise en file pour téléchargement depuis un autre pair
                    if !missingPieces.contains(pieceIndex) {
                        missingPieces.append(pieceIndex)
                    }
                }
            }
        }

        private func pieceByteLength(_ pieceIndex: Int) -> Int {
            let offset = Int64(pieceIndex) * layout.pieceLength
            return Int(min(layout.pieceLength, max(0, layout.totalLength - offset)))
        }

        private func writeVerifiedPieceOverlap(pieceIndex: Int, pieceData: [UInt8]) {
            let pieceGlobalStart = Int64(pieceIndex) * layout.pieceLength
            let pieceGlobalEnd = pieceGlobalStart + Int64(pieceData.count)
            let overlapStart = max(targetStart, pieceGlobalStart)
            let overlapEnd = min(targetEnd, pieceGlobalEnd)
            guard overlapEnd > overlapStart else { return }

            let localStart = Int(overlapStart - pieceGlobalStart)
            let localEnd = Int(overlapEnd - pieceGlobalStart)
            let fileOffset = UInt64(overlapStart - targetStart)
            let slice = Data(pieceData[localStart..<localEnd])

            do {
                try outputHandle.seek(toOffset: fileOffset)
                try outputHandle.write(contentsOf: slice)
                try outputHandle.synchronize()
                verifiedTargetBytes += Int64(slice.count)
                wakeRangeWaiters()
            } catch {
                // En cas d'erreur d'écriture disque locale, on relance la pièce
                verifiedPieces.remove(pieceIndex)
                missingPieces.append(pieceIndex)
            }
        }
    }

    private static func runPeerDownloadWorker(
        coordinator: PieceDownloadCoordinator,
        infoHashBytes: [UInt8],
        peerID: [UInt8],
        totalPiecesCount: Int
    ) async {
        while !Task.isCancelled {
            if await coordinator.isCompleted() { return }
            guard let endpoint = await coordinator.takeNextPeer() else {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if await coordinator.isCompleted() { return }
                continue
            }

            await handleSinglePeerDownload(
                endpoint: endpoint,
                coordinator: coordinator,
                infoHashBytes: infoHashBytes,
                peerID: peerID,
                totalPiecesCount: totalPiecesCount
            )
        }
    }

    private static func handleSinglePeerDownload(
        endpoint: PeerEndpoint,
        coordinator: PieceDownloadCoordinator,
        infoHashBytes: [UInt8],
        peerID: [UInt8],
        totalPiecesCount: Int
    ) async {
        let socket = TCPPeerSocket(host: endpoint.host, port: endpoint.port)
        let workerPeerID = UUID()
        var pendingBlocks: [(index: Int, begin: Int)] = []

        defer {
            socket.close()
            let blocksToRelease = pendingBlocks
            Task {
                await coordinator.unregisterActivePeer(workerPeerID)
                for b in blocksToRelease {
                    await coordinator.releaseRequestedBlock(pieceIndex: b.index, begin: b.begin)
                }
            }
        }

        do {
            try await socket.connect(timeoutSeconds: 4.5)
            try await socket.send(buildBitTorrentHandshake(infoHashBytes: infoHashBytes, peerID: peerID))
            let resp = try await socket.readExact(68, timeoutSeconds: 5.0)
            guard resp.count == 68,
                  resp[0] == 19,
                  Array(resp[28..<48]) == infoHashBytes else {
                return
            }

            await coordinator.registerActivePeer(workerPeerID)

            if (resp[25] & 0x10) != 0 {
                try? await socket.send(buildExtendedHandshakeMessage(utMetadataID: 1, utPexID: 2))
            }
            // Annonce immédiatement qu'on est intéressé par les pièces du pair
            try await socket.send(buildSimpleWireMessage(id: 2))

            var isChoked = true
            var peerHasAll = false
            var availablePieces: Set<Int> = []
            let maxPipeline = 14

            while !Task.isCancelled {
                if await coordinator.isCompleted() { return }

                let msg = try await socket.readWireMessage(timeoutSeconds: 32.0)
                guard let msg = msg else { continue }

                switch msg {
                case .keepAlive, .notInterested, .interested, .other:
                    break

                case .choke:
                    isChoked = true
                    for b in pendingBlocks {
                        await coordinator.releaseRequestedBlock(pieceIndex: b.index, begin: b.begin)
                    }
                    pendingBlocks.removeAll()
                    try? await socket.send(buildSimpleWireMessage(id: 2))

                case .unchoke:
                    isChoked = false

                case .have(let index):
                    if index >= 0 && index < totalPiecesCount {
                        availablePieces.insert(index)
                    }

                case .haveAll:
                    peerHasAll = true

                case .haveNone:
                    peerHasAll = false
                    availablePieces.removeAll()

                case .bitfield(let field):
                    for (byteIdx, byteVal) in field.enumerated() where byteVal != 0 {
                        for bit in 0..<8 {
                            if (byteVal & (1 << (7 - bit))) != 0 {
                                let pieceIdx = byteIdx * 8 + bit
                                if pieceIdx < totalPiecesCount {
                                    availablePieces.insert(pieceIdx)
                                }
                            }
                        }
                    }

                case .extended(let extID, let payload):
                    if extID == 2,
                       let (dict, _) = try? TorrentBencodeParser.decodePrefix(payload),
                       let added = dict.dictValue(for: "added")?.rawBytesValue() {
                        let pexPeers = parseCompactIPv4Peers(added)
                        await coordinator.enqueuePeers(pexPeers)
                    }

                case .rejectRequest(let index, let begin, _):
                    pendingBlocks.removeAll { $0.index == index && $0.begin == begin }
                    await coordinator.releaseRequestedBlock(pieceIndex: index, begin: begin)

                case .piece(let index, let begin, let block):
                    pendingBlocks.removeAll { $0.index == index && $0.begin == begin }
                    await coordinator.storeReceivedBlock(pieceIndex: index, begin: begin, block: block)
                }

                if !isChoked && pendingBlocks.count < maxPipeline {
                    let needed = maxPipeline - pendingBlocks.count
                    let reqs = await coordinator.nextBlockRequests(
                        for: availablePieces,
                        peerHasAll: peerHasAll,
                        maxRequests: needed
                    )
                    for req in reqs {
                        pendingBlocks.append((req.index, req.begin))
                        try await socket.send(buildPieceRequestMessage(
                            index: UInt32(req.index),
                            begin: UInt32(req.begin),
                            length: UInt32(req.length)
                        ))
                    }
                }
            }
        } catch {
            // Pair déconnecté ou expiré : le worker prendra automatiquement le pair suivant
        }
    }

    // MARK: - Construction & parsing des messages BitTorrent Wire

    private static func buildBitTorrentHandshake(infoHashBytes: [UInt8], peerID: [UInt8]) -> Data {
        var data = Data(capacity: 68)
        data.append(19)
        data.append(contentsOf: "BitTorrent protocol".utf8)
        // Reserved bits : BEP 10 (byte 5 bit 0x10)
        data.append(contentsOf: [0, 0, 0, 0, 0, 0x10, 0, 0])
        data.append(contentsOf: infoHashBytes)
        data.append(contentsOf: peerID)
        return data
    }

    private static func buildSimpleWireMessage(id: UInt8) -> Data {
        var data = Data(capacity: 5)
        appendBigEndian(UInt32(1), to: &data)
        data.append(id)
        return data
    }

    private static func buildPieceRequestMessage(index: UInt32, begin: UInt32, length: UInt32) -> Data {
        var data = Data(capacity: 17)
        appendBigEndian(UInt32(13), to: &data)
        data.append(6)
        appendBigEndian(index, to: &data)
        appendBigEndian(begin, to: &data)
        appendBigEndian(length, to: &data)
        return data
    }

    private static func buildExtendedHandshakeMessage(utMetadataID: UInt8, utPexID: UInt8) -> Data {
        let mDict: TorrentBencodeParser.BencodeNode = .dictionary([
            (key: Array("ut_metadata".utf8), value: .integer(Int64(utMetadataID))),
            (key: Array("ut_pex".utf8), value: .integer(Int64(utPexID)))
        ], rawStart: 0, rawEnd: 0)
        let root: TorrentBencodeParser.BencodeNode = .dictionary([
            (key: Array("m".utf8), value: mDict),
            (key: Array("reqq".utf8), value: .integer(250))
        ], rawStart: 0, rawEnd: 0)
        let payload = TorrentBencodeParser.encode(root)

        var packet = Data(capacity: 6 + payload.count)
        appendBigEndian(UInt32(2 + payload.count), to: &packet)
        packet.append(20)
        packet.append(0)
        packet.append(payload)
        return packet
    }

    private static func buildUtMetadataRequest(peerUtMetadataID: UInt8, pieceIndex: Int) -> Data {
        let body: TorrentBencodeParser.BencodeNode = .dictionary([
            (key: Array("msg_type".utf8), value: .integer(0)),
            (key: Array("piece".utf8), value: .integer(Int64(pieceIndex)))
        ], rawStart: 0, rawEnd: 0)
        let encoded = TorrentBencodeParser.encode(body)

        var packet = Data(capacity: 6 + encoded.count)
        appendBigEndian(UInt32(2 + encoded.count), to: &packet)
        packet.append(20)
        packet.append(peerUtMetadataID)
        packet.append(encoded)
        return packet
    }

    // MARK: - Transport Sockets NWConnection (TCP & UDP) avec protection continuation unique

    private final class TCPPeerSocket {
        private let connection: NWConnection
        private var readBuffer: [UInt8] = []
        private let lock = NSLock()

        init(host: String, port: UInt16) {
            let nwHost = NWEndpoint.Host(host)
            let nwPort = NWEndpoint.Port(rawValue: port) ?? 6881
            self.connection = NWConnection(host: nwHost, port: nwPort, using: .tcp)
        }

        func connect(timeoutSeconds: Double) async throws {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let gate = OnceGate()
                let timer = DispatchSource.makeTimerSource(queue: .global())
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler { [weak self] in
                    if gate.tryEnter() {
                        self?.connection.cancel()
                        cont.resume(throwing: TorrentToolError.networkFailure("Délai connexion TCP dépassé."))
                    }
                }
                timer.resume()

                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if gate.tryEnter() {
                            timer.cancel()
                            cont.resume()
                        }
                    case .failed(let err):
                        if gate.tryEnter() {
                            timer.cancel()
                            cont.resume(throwing: err)
                        }
                    case .cancelled:
                        if gate.tryEnter() {
                            timer.cancel()
                            cont.resume(throwing: CancellationError())
                        }
                    default:
                        break
                    }
                }
                connection.start(queue: .global())
            }
        }

        func send(_ data: Data) async throws {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let gate = OnceGate()
                connection.send(content: data, completion: .contentProcessed { err in
                    guard gate.tryEnter() else { return }
                    if let err = err {
                        cont.resume(throwing: err)
                    } else {
                        cont.resume()
                    }
                })
            }
        }

        private func takeBufferedBytes(_ count: Int) -> [UInt8]? {
            lock.lock()
            defer { lock.unlock() }
            guard readBuffer.count >= count else { return nil }
            let result = Array(readBuffer[0..<count])
            readBuffer.removeFirst(count)
            return result
        }

        private func appendBufferedBytes(_ bytes: [UInt8]) {
            lock.lock()
            readBuffer.append(contentsOf: bytes)
            lock.unlock()
        }

        func readExact(_ count: Int, timeoutSeconds: Double) async throws -> [UInt8] {
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while true {
                if let ready = takeBufferedBytes(count) {
                    return ready
                }

                let remaining = deadline.timeIntervalSinceNow
                guard remaining > 0 else {
                    throw TorrentToolError.networkFailure("Délai lecture TCP dépassé.")
                }
                let chunk = try await receiveChunk(timeoutSeconds: remaining)
                appendBufferedBytes(chunk)
            }
        }

        func readWireMessage(timeoutSeconds: Double) async throws -> WireMessage? {
            let lenBytes = try await readExact(4, timeoutSeconds: timeoutSeconds)
            let len = Int(readUInt32(lenBytes, at: 0))
            if len == 0 {
                return .keepAlive
            }
            guard len > 0 && len <= 4_194_304 else {
                throw TorrentToolError.networkFailure("Message BitTorrent trop volumineux.")
            }
            let payload = try await readExact(len, timeoutSeconds: timeoutSeconds)
            let id = payload[0]
            switch id {
            case 0: return .choke
            case 1: return .unchoke
            case 2: return .interested
            case 3: return .notInterested
            case 4:
                guard payload.count >= 5 else { return nil }
                return .have(Int(readUInt32(payload, at: 1)))
            case 5:
                return .bitfield(Array(payload[1...]))
            case 7:
                guard payload.count >= 9 else { return nil }
                let idx = Int(readUInt32(payload, at: 1))
                let begin = Int(readUInt32(payload, at: 5))
                return .piece(index: idx, begin: begin, block: Array(payload[9...]))
            case 14: return .haveAll
            case 15: return .haveNone
            case 16:
                guard payload.count >= 13 else { return nil }
                let idx = Int(readUInt32(payload, at: 1))
                let begin = Int(readUInt32(payload, at: 5))
                let length = Int(readUInt32(payload, at: 9))
                return .rejectRequest(index: idx, begin: begin, length: length)
            case 20:
                guard payload.count >= 2 else { return nil }
                return .extended(id: payload[1], payload: Array(payload[2...]))
            default:
                return .other(id)
            }
        }

        func close() {
            connection.cancel()
        }

        private func receiveChunk(timeoutSeconds: Double) async throws -> [UInt8] {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[UInt8], Error>) in
                let gate = OnceGate()
                let timer = DispatchSource.makeTimerSource(queue: .global())
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler { [weak self] in
                    if gate.tryEnter() {
                        self?.connection.cancel()
                        cont.resume(throwing: TorrentToolError.networkFailure("Timeout réception TCP."))
                    }
                }
                timer.resume()

                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, err in
                    guard gate.tryEnter() else { return }
                    timer.cancel()
                    if let err = err {
                        cont.resume(throwing: err)
                    } else if let data = data, !data.isEmpty {
                        cont.resume(returning: [UInt8](data))
                    } else if isComplete {
                        cont.resume(throwing: TorrentToolError.networkFailure("Connexion fermée par le pair."))
                    } else {
                        cont.resume(returning: [])
                    }
                }
            }
        }
    }

    private final class UDPExchangeSocket {
        private let connection: NWConnection

        init(host: String, port: UInt16) {
            let nwHost = NWEndpoint.Host(host)
            let nwPort = NWEndpoint.Port(rawValue: port) ?? 6881
            self.connection = NWConnection(host: nwHost, port: nwPort, using: .udp)
        }

        func connect(timeoutSeconds: Double) async throws {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let gate = OnceGate()
                let timer = DispatchSource.makeTimerSource(queue: .global())
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler { [weak self] in
                    if gate.tryEnter() {
                        self?.connection.cancel()
                        cont.resume(throwing: TorrentToolError.networkFailure("Timeout UDP."))
                    }
                }
                timer.resume()

                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if gate.tryEnter() {
                            timer.cancel()
                            cont.resume()
                        }
                    case .failed(let err):
                        if gate.tryEnter() {
                            timer.cancel()
                            cont.resume(throwing: err)
                        }
                    case .cancelled:
                        if gate.tryEnter() {
                            timer.cancel()
                            cont.resume(throwing: CancellationError())
                        }
                    default:
                        break
                    }
                }
                connection.start(queue: .global())
            }
        }

        func sendAndReceive(_ payload: Data, timeoutSeconds: Double) async throws -> Data {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                let gate = OnceGate()
                let timer = DispatchSource.makeTimerSource(queue: .global())
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler { [weak self] in
                    if gate.tryEnter() {
                        self?.connection.cancel()
                        cont.resume(throwing: TorrentToolError.networkFailure("Timeout réponse UDP."))
                    }
                }
                timer.resume()

                self.connection.receiveMessage { data, _, _, rErr in
                    guard gate.tryEnter() else { return }
                    timer.cancel()
                    if let rErr = rErr {
                        cont.resume(throwing: rErr)
                    } else if let data = data {
                        cont.resume(returning: data)
                    } else {
                        cont.resume(throwing: TorrentToolError.networkFailure("Paquet UDP vide."))
                    }
                }

                connection.send(content: payload, completion: .contentProcessed { err in
                    if let err = err {
                        if gate.tryEnter() {
                            timer.cancel()
                            cont.resume(throwing: err)
                        }
                    }
                })
            }
        }

        func close() {
            connection.cancel()
        }
    }

    private final class OnceGate {
        private let lock = NSLock()
        private var entered = false

        func tryEnter() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if entered { return false }
            entered = true
            return true
        }
    }

    // MARK: - Utilitaires binaires & fichiers

    private static func generatePeerID() -> [UInt8] {
        let prefix = Array("-OT1000-".utf8)
        let suffix = (0..<12).map { _ in UInt8.random(in: 48...57) }
        return prefix + suffix
    }

    private static func percentEncodeRawBytes(_ bytes: [UInt8]) -> String {
        bytes.map { b in
            if (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122)
                || b == 45 || b == 46 || b == 95 || b == 126 {
                return String(UnicodeScalar(b))
            }
            return String(format: "%%%02X", b)
        }.joined()
    }

    private static func parseCompactIPv4Peers(_ bytes: [UInt8]) -> [PeerEndpoint] {
        var result: [PeerEndpoint] = []
        var i = 0
        while i + 6 <= bytes.count {
            let a = bytes[i]
            let b = bytes[i + 1]
            let c = bytes[i + 2]
            let d = bytes[i + 3]
            let port = (UInt16(bytes[i + 4]) << 8) | UInt16(bytes[i + 5])
            if port > 0 && a != 0 && a != 127 {
                result.append(PeerEndpoint(host: "\(a).\(b).\(c).\(d)", port: port))
            }
            i += 6
        }
        return result
    }

    private static func appendBigEndian(_ value: UInt16, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendBigEndian(_ value: UInt32, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendBigEndian(_ value: UInt64, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func readUInt32(_ b: [UInt8], at i: Int) -> UInt32 {
        (UInt32(b[i]) << 24)
            | (UInt32(b[i + 1]) << 16)
            | (UInt32(b[i + 2]) << 8)
            | UInt32(b[i + 3])
    }

    private static func readUInt64(_ b: [UInt8], at i: Int) -> UInt64 {
        let hi = UInt64(readUInt32(b, at: i)) << 32
        let lo = UInt64(readUInt32(b, at: i + 4))
        return hi | lo
    }

    private static func sanitizeFileName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "fichier.bin" : cleaned
    }

    private static func uniqueDestinationURL(in directory: URL, fileName: String) -> URL {
        let fm = FileManager.default
        let candidate = directory.appendingPathComponent(fileName)
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }
        let stem = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        for i in 1...999 {
            let name = ext.isEmpty ? "\(stem) (\(i))" : "\(stem) (\(i)).\(ext)"
            let next = directory.appendingPathComponent(name)
            if !fm.fileExists(atPath: next.path) {
                return next
            }
        }
        return directory.appendingPathComponent("\(UUID().uuidString)_\(fileName)")
    }

    // MARK: - Streaming vidéo P2P en direct via serveur HTTP local (Range bytes)

    final class P2PVideoStreamSession: @unchecked Sendable {
        let streamURL: URL
        let totalBytes: Int64

        private let coordinator: PieceDownloadCoordinator
        private let tempURL: URL
        private let outputHandle: FileHandle
        private let mimeType: String
        private let listener: NWListener
        private let queue = DispatchQueue(label: "com.out.torrent.p2pstream")

        private var backgroundTasks: [Task<Void, Never>] = []
        private var speedLock = NSLock()
        private var lastSampledBytes: Int64 = 0
        private var lastSampledDate = Date()
        private var smoothedSpeedBytesPerSec: Double = 0
        private var stopped = false

        fileprivate init(
            streamURL: URL,
            totalBytes: Int64,
            coordinator: PieceDownloadCoordinator,
            tempURL: URL,
            outputHandle: FileHandle,
            mimeType: String,
            listener: NWListener
        ) {
            self.streamURL = streamURL
            self.totalBytes = totalBytes
            self.coordinator = coordinator
            self.tempURL = tempURL
            self.outputHandle = outputHandle
            self.mimeType = mimeType
            self.listener = listener
        }

        func attachTasks(_ tasks: [Task<Void, Never>]) {
            speedLock.lock()
            backgroundTasks.append(contentsOf: tasks)
            speedLock.unlock()
        }

        func telemetry() async -> (verifiedBytes: Int64, totalBytes: Int64, speedBytesPerSec: Double, activePeers: Int) {
            let snap = await coordinator.snapshot()
            let now = Date()
            let speed = updateSpeedSample(verified: snap.verifiedTargetBytes, at: now)
            return (snap.verifiedTargetBytes, snap.totalTargetBytes, speed, snap.activePeers)
        }

        func stop() {
            speedLock.lock()
            if stopped {
                speedLock.unlock()
                return
            }
            stopped = true
            let tasks = backgroundTasks
            backgroundTasks.removeAll()
            speedLock.unlock()

            for t in tasks { t.cancel() }
            listener.cancel()
            Task {
                await coordinator.cancelAllWaiters()
            }
            try? outputHandle.close()
            try? FileManager.default.removeItem(at: tempURL)
        }

        private func updateSpeedSample(verified: Int64, at now: Date) -> Double {
            speedLock.lock()
            defer { speedLock.unlock() }
            let dt = now.timeIntervalSince(lastSampledDate)
            if dt >= 0.45 {
                let inst = Double(max(0, verified - lastSampledBytes)) / dt
                smoothedSpeedBytesPerSec = smoothedSpeedBytesPerSec <= 0 ? inst : (smoothedSpeedBytesPerSec * 0.65 + inst * 0.35)
                lastSampledBytes = verified
                lastSampledDate = now
            }
            return smoothedSpeedBytesPerSec
        }

        fileprivate func serveConnection(_ connection: NWConnection) {
            connection.start(queue: queue)
            readHTTPHeader(on: connection, buffer: Data()) { [weak self] headerText in
                guard let self else {
                    connection.cancel()
                    return
                }
                guard let headerText = headerText else {
                    connection.cancel()
                    return
                }
                Task {
                    await self.respondToHTTPRequest(headerText, on: connection)
                }
            }
        }

        private func readHTTPHeader(on connection: NWConnection, buffer: Data, completion: @escaping @Sendable (String?) -> Void) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
                guard let self else {
                    completion(nil)
                    return
                }
                if error != nil {
                    completion(nil)
                    return
                }
                var updated = buffer
                if let data = data {
                    updated.append(data)
                }
                if let range = updated.range(of: Data("\r\n\r\n".utf8)),
                   let text = String(data: updated[..<range.lowerBound], encoding: .utf8) {
                    completion(text)
                    return
                }
                if isComplete || updated.count > 65_536 {
                    completion(String(data: updated, encoding: .utf8))
                    return
                }
                self.readHTTPHeader(on: connection, buffer: updated, completion: completion)
            }
        }

        private func respondToHTTPRequest(_ headerText: String, on connection: NWConnection) async {
            let lines = headerText.components(separatedBy: "\r\n")
            guard let requestLine = lines.first else {
                connection.cancel()
                return
            }
            let parts = requestLine.split(separator: " ")
            let method = parts.first.map(String.init)?.uppercased() ?? "GET"

            if totalBytes <= 0 {
                await sendRaw(Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), on: connection)
                connection.cancel()
                return
            }

            var reqStart: Int64 = 0
            var reqEnd: Int64 = totalBytes - 1
            var isRangeRequest = false

            for line in lines.dropFirst() {
                let lower = line.lowercased()
                if lower.hasPrefix("range:") {
                    if let eqRange = lower.range(of: "bytes=") {
                        let spec = String(lower[eqRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                        let bounds = spec.split(separator: "-", omittingEmptySubsequences: false)
                        if bounds.count == 2 {
                            let sStr = bounds[0].trimmingCharacters(in: .whitespaces)
                            let eStr = bounds[1].trimmingCharacters(in: .whitespaces)
                            if let parsedStart = Int64(sStr) {
                                reqStart = max(0, parsedStart)
                                reqEnd = Int64(eStr).map { min(totalBytes - 1, $0) } ?? (totalBytes - 1)
                                isRangeRequest = true
                            } else if let suffix = Int64(eStr), suffix > 0 {
                                reqStart = max(0, totalBytes - suffix)
                                reqEnd = totalBytes - 1
                                isRangeRequest = true
                            }
                        }
                    }
                    break
                }
            }

            if reqStart > reqEnd || reqStart >= totalBytes {
                let header = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(totalBytes)\r\nConnection: close\r\n\r\n"
                await sendRaw(Data(header.utf8), on: connection)
                connection.cancel()
                return
            }

            let contentLength = reqEnd - reqStart + 1
            var responseHeader = isRangeRequest ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
            responseHeader += "Content-Type: \(mimeType)\r\n"
            responseHeader += "Accept-Ranges: bytes\r\n"
            responseHeader += "Content-Length: \(contentLength)\r\n"
            if isRangeRequest {
                responseHeader += "Content-Range: bytes \(reqStart)-\(reqEnd)/\(totalBytes)\r\n"
            }
            responseHeader += "Connection: close\r\n\r\n"

            let sentHeader = await sendRaw(Data(responseHeader.utf8), on: connection)
            guard sentHeader, method != "HEAD" else {
                connection.cancel()
                return
            }

            guard let readHandle = FileHandle(forReadingAtPath: tempURL.path) else {
                connection.cancel()
                return
            }
            defer {
                try? readHandle.close()
                connection.cancel()
            }

            let chunkSize = 262_144
            var cursor = reqStart
            while cursor <= reqEnd && !Task.isCancelled && !isStopped() {
                let remaining = reqEnd - cursor + 1
                let toRead = Int(min(Int64(chunkSize), remaining))
                let ready = await coordinator.waitForByteRange(fileOffset: cursor, length: toRead, timeoutSeconds: 50)
                if !ready || isStopped() || Task.isCancelled {
                    break
                }

                var chunkData: Data?
                do {
                    try readHandle.seek(toOffset: UInt64(cursor))
                    chunkData = try readHandle.read(upToCount: toRead)
                } catch {
                    chunkData = nil
                }

                guard let bytesToSend = chunkData, !bytesToSend.isEmpty else {
                    break
                }

                let ok = await sendRaw(bytesToSend, on: connection)
                if !ok {
                    break
                }
                cursor += Int64(bytesToSend.count)
            }
        }

        private func isStopped() -> Bool {
            speedLock.lock()
            let val = stopped
            speedLock.unlock()
            return val
        }

        private func sendRaw(_ data: Data, on connection: NWConnection) async -> Bool {
            await withCheckedContinuation { cont in
                connection.send(content: data, completion: .contentProcessed { err in
                    cont.resume(returning: err == nil)
                })
            }
        }

        deinit {
            stop()
        }
    }

    static func startP2PVideoStream(
        torrentData: Data,
        extraTrackers: [String],
        targetFileIndex: Int,
        targetPath: String,
        targetSizeBytes: Int64,
        fileName: String,
        maxPeerWorkers: Int = 14
    ) async throws -> P2PVideoStreamSession {
        let layout = try TorrentBencodeParser.parseBitTorrentLayout(from: torrentData)

        let matchedSpan = layout.files.first(where: { $0.fileIndex == targetFileIndex })
            ?? layout.files.first(where: { $0.path.caseInsensitiveCompare(targetPath) == .orderedSame })
            ?? layout.files.first(where: {
                ($0.path as NSString).lastPathComponent.caseInsensitiveCompare(fileName) == .orderedSame
                    && (targetSizeBytes <= 0 || $0.length == targetSizeBytes)
            })
            ?? layout.files.first

        guard let targetSpan = matchedSpan, targetSpan.length > 0 else {
            throw TorrentToolError.noDownloadLinkFound
        }

        let targetStart = targetSpan.byteOffset
        let targetEnd = targetStart + targetSpan.length
        let firstPiece = Int(targetStart / layout.pieceLength)
        let lastPiece = Int((targetEnd - 1) / layout.pieceLength)
        let peerID = generatePeerID()
        let mergedTrackers = Array(Set(layout.trackers + extraTrackers))

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("out_stream_\(UUID().uuidString).part")
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        let handle = try FileHandle(forUpdating: tempURL)

        let coordinator = PieceDownloadCoordinator(
            layout: layout,
            firstPiece: firstPiece,
            lastPiece: lastPiece,
            targetStart: targetStart,
            targetEnd: targetEnd,
            outputHandle: handle,
            initialPeers: []
        )
        await coordinator.prepareVideoStreamingOrder()

        let tcpParams = NWParameters.tcp
        tcpParams.allowLocalEndpointReuse = true
        let listener = try NWListener(using: tcpParams)

        let assignedPort: UInt16 = try await withCheckedThrowingContinuation { cont in
            let oneShot = OneShotPortContinuation(cont)
            let queue = DispatchQueue(label: "com.out.p2p.listener.boot")
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let p = listener.port?.rawValue, p > 0 {
                        oneShot.resume(returning: p)
                    }
                case .failed(let err):
                    listener.cancel()
                    oneShot.resume(throwing: err)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }

        let ext = (fileName as NSString).pathExtension.lowercased()
        let mime: String
        switch ext {
        case "mp4", "m4v": mime = "video/mp4"
        case "mov": mime = "video/quicktime"
        case "mkv": mime = "video/x-matroska"
        case "webm": mime = "video/webm"
        case "avi": mime = "video/x-msvideo"
        case "ts": mime = "video/mp2t"
        default: mime = "application/octet-stream"
        }

        let safeName = sanitizeFileName(fileName)
            .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "video.mp4"
        guard let streamURL = URL(string: "http://127.0.0.1:\(assignedPort)/\(safeName)") else {
            listener.cancel()
            try? handle.close()
            try? FileManager.default.removeItem(at: tempURL)
            throw TorrentToolError.networkFailure("Impossible d'ouvrir l'adresse de streaming locale.")
        }

        let session = P2PVideoStreamSession(
            streamURL: streamURL,
            totalBytes: targetSpan.length,
            coordinator: coordinator,
            tempURL: tempURL,
            outputHandle: handle,
            mimeType: mime,
            listener: listener
        )

        listener.newConnectionHandler = { [weak session] conn in
            session?.serveConnection(conn)
        }

        let workerLimit = max(6, min(20, maxPeerWorkers))
        var spawned: [Task<Void, Never>] = []

        // Découverte des pairs + réannonce continue pour maintenir le débit fluide
        spawned.append(Task {
            let initial = await discoverPeers(
                infoHashBytes: layout.infoHashBytes,
                peerID: peerID,
                trackers: mergedTrackers,
                maxPeers: 90
            )
            await coordinator.enqueuePeers(initial)

            var lastReannounce = Date()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 350_000_000)
                await coordinator.reclaimStalledPieces()
                let snap = await coordinator.snapshot()
                if snap.isFinished { break }
                if snap.pendingPeerCount == 0 && snap.activePeers < 4 && Date().timeIntervalSince(lastReannounce) > 12 {
                    lastReannounce = Date()
                    let fresh = await discoverPeers(
                        infoHashBytes: layout.infoHashBytes,
                        peerID: peerID,
                        trackers: mergedTrackers,
                        maxPeers: 60
                    )
                    await coordinator.enqueuePeers(fresh)
                }
            }
        })

        for _ in 0..<workerLimit {
            spawned.append(Task {
                await runPeerDownloadWorker(
                    coordinator: coordinator,
                    infoHashBytes: layout.infoHashBytes,
                    peerID: peerID,
                    totalPiecesCount: layout.pieceHashes.count
                )
            })
        }

        session.attachTasks(spawned)
        return session
    }

    private final class OneShotPortContinuation: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<UInt16, Error>?

        init(_ continuation: CheckedContinuation<UInt16, Error>) {
            self.continuation = continuation
        }

        func resume(returning port: UInt16) {
            lock.lock()
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume(returning: port)
        }

        func resume(throwing error: Error) {
            lock.lock()
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume(throwing: error)
        }
    }
}
