import Foundation

/// Client REST léger pour Firebase Anonymous Auth + Cloud Firestore (compatible 100% avec les règles Salon).
final class SalonFirebaseClient {
    private let session: URLSession
    private var authSession: SalonAuthSession?

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.waitsForConnectivity = true
        self.session = URLSession(configuration: cfg)
    }

    func restoreAuthSession(_ saved: SalonAuthSession?) {
        self.authSession = saved
    }

    func currentAuthSession() -> SalonAuthSession? {
        authSession
    }

    func currentUID() -> String? {
        authSession?.uid
    }

    // MARK: - Firebase Auth (Anonyme + Refresh Token)

    func ensureAuthenticated(config: SalonFirebaseConfig) async throws -> SalonAuthSession {
        if let existing = authSession, existing.projectId == config.projectId {
            if !existing.isExpiringSoon {
                return existing
            }
            if let refreshed = try? await refreshSession(existing, config: config) {
                self.authSession = refreshed
                return refreshed
            }
        }
        let fresh = try await signInAnonymously(config: config)
        self.authSession = fresh
        return fresh
    }

    private func authSignUpURL(config: SalonFirebaseConfig) -> URL? {
        if config.useEmulator {
            return URL(string: "http://\(config.emulatorHost):9099/identitytoolkit.googleapis.com/v1/accounts:signUp?key=\(config.apiKey)")
        }
        return URL(string: "https://identitytoolkit.googleapis.com/v1/accounts:signUp?key=\(config.apiKey)")
    }

    private func authRefreshURL(config: SalonFirebaseConfig) -> URL? {
        if config.useEmulator {
            return URL(string: "http://\(config.emulatorHost):9099/securetoken.googleapis.com/v1/token?key=\(config.apiKey)")
        }
        return URL(string: "https://securetoken.googleapis.com/v1/token?key=\(config.apiKey)")
    }

    private func signInAnonymously(config: SalonFirebaseConfig) async throws -> SalonAuthSession {
        guard let url = authSignUpURL(config: config) else {
            throw SalonError.invalidConfig("URL Auth Firebase invalide.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["returnSecureToken": true])

        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let idToken = json["idToken"] as? String,
              let refreshToken = json["refreshToken"] as? String,
              let localId = json["localId"] as? String else {
            let errDetail = extractGoogleAPIError(from: data)
            if errDetail.contains("ADMIN_ONLY_OPERATION") || errDetail.contains("OPERATION_NOT_ALLOWED") {
                throw SalonError.authFailed("Activez la connexion Anonyme dans Authentication sur votre console Firebase.")
            }
            throw SalonError.authFailed("Échec d'authentification anonyme Firebase : \(errDetail)")
        }

        let expiresSec = Double((json["expiresIn"] as? String) ?? "3600") ?? 3600
        return SalonAuthSession(
            uid: localId,
            idToken: idToken,
            refreshToken: refreshToken,
            expiresAtEpoch: Date().timeIntervalSince1970 + expiresSec,
            projectId: config.projectId
        )
    }

    private func refreshSession(_ old: SalonAuthSession, config: SalonFirebaseConfig) async throws -> SalonAuthSession {
        guard let url = authRefreshURL(config: config) else {
            throw SalonError.invalidConfig("URL Refresh Firebase invalide.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let bodyString = "grant_type=refresh_token&refresh_token=\(old.refreshToken.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? old.refreshToken)"
        req.httpBody = bodyString.data(using: .utf8)

        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let idToken = json["id_token"] as? String,
              let refreshToken = json["refresh_token"] as? String else {
            throw SalonError.authFailed(extractGoogleAPIError(from: data))
        }
        let expiresSec = Double((json["expires_in"] as? String) ?? "3600") ?? 3600
        return SalonAuthSession(
            uid: (json["user_id"] as? String) ?? old.uid,
            idToken: idToken,
            refreshToken: refreshToken,
            expiresAtEpoch: Date().timeIntervalSince1970 + expiresSec,
            projectId: config.projectId
        )
    }

    // MARK: - Firestore Endpoints

    private func firestoreBaseURL(config: SalonFirebaseConfig) -> String {
        if config.useEmulator {
            return "http://\(config.emulatorHost):8080/v1/projects/\(config.projectId)/databases/(default)/documents"
        }
        return "https://firestore.googleapis.com/v1/projects/\(config.projectId)/databases/(default)/documents"
    }

    private func documentResourceName(config: SalonFirebaseConfig, relativePath: String) -> String {
        "projects/\(config.projectId)/databases/(default)/documents/\(relativePath)"
    }

    // MARK: - Opérations Salons / Membres / Transferts

    func getRoom(config: SalonFirebaseConfig, code: String) async throws -> SalonRoom? {
        guard let doc = try await getDocument(config: config, path: "rooms/\(code)") else {
            return nil
        }
        return parseRoom(doc, fallbackCode: code)
    }

    func createRoom(
        config: SalonFirebaseConfig,
        code: String,
        roomName: String,
        hostUid: String,
        expiresAt: Date
    ) async throws {
        let fields: [String: Any] = [
            "code": ["stringValue": code],
            "name": ["stringValue": roomName],
            "hostUid": ["stringValue": hostUid],
            "status": ["stringValue": "open"],
            "approvedUids": ["arrayValue": ["values": [["stringValue": hostUid]]]],
            "expiresAt": ["timestampValue": formatRFC3339(expiresAt)]
        ]
        try await commitWrite(
            config: config,
            relativePath: "rooms/\(code)",
            fields: fields,
            updateMask: nil,
            currentDocument: ["exists": false],
            serverTimestampFields: ["createdAt"]
        )
    }

    func createOrUpdateSelfMemberOnJoin(
        config: SalonFirebaseConfig,
        roomCode: String,
        uid: String,
        displayName: String,
        role: SalonRole,
        status: SalonMemberStatus,
        alreadyExists: Bool
    ) async throws {
        if alreadyExists {
            try await commitWrite(
                config: config,
                relativePath: "rooms/\(roomCode)/members/\(uid)",
                fields: [
                    "displayName": ["stringValue": displayName]
                ],
                updateMask: ["displayName"],
                currentDocument: ["exists": true],
                serverTimestampFields: ["lastSeen"]
            )
        } else {
            let fields: [String: Any] = [
                "uid": ["stringValue": uid],
                "displayName": ["stringValue": displayName],
                "role": ["stringValue": role.rawValue],
                "status": ["stringValue": status.rawValue],
                "reviewedAt": ["nullValue": NSNull()]
            ]
            try await commitWrite(
                config: config,
                relativePath: "rooms/\(roomCode)/members/\(uid)",
                fields: fields,
                updateMask: nil,
                currentDocument: ["exists": false],
                serverTimestampFields: ["joinedAt", "lastSeen"]
            )
        }
    }

    func getMember(config: SalonFirebaseConfig, roomCode: String, uid: String) async throws -> SalonMember? {
        guard let doc = try await getDocument(config: config, path: "rooms/\(roomCode)/members/\(uid)") else {
            return nil
        }
        return parseMember(doc)
    }

    func listMembers(config: SalonFirebaseConfig, roomCode: String) async throws -> [SalonMember] {
        let docs = try await listCollection(
            config: config,
            path: "rooms/\(roomCode)/members",
            orderBy: "joinedAt",
            pageSize: 100
        )
        return docs.compactMap(parseMember)
            .sorted { ($0.joinedAt ?? .distantPast) < ($1.joinedAt ?? .distantPast) }
    }

    func sendHeartbeat(config: SalonFirebaseConfig, roomCode: String, uid: String, displayName: String) async throws {
        try await commitWrite(
            config: config,
            relativePath: "rooms/\(roomCode)/members/\(uid)",
            fields: ["displayName": ["stringValue": displayName]],
            updateMask: ["displayName"],
            currentDocument: ["exists": true],
            serverTimestampFields: ["lastSeen"]
        )
    }

    func approveMember(config: SalonFirebaseConfig, roomCode: String, candidateUid: String) async throws {
        // 1. Ajouter candidateUid dans rooms/{code}.approvedUids avant le passage à approved
        try await updateRoomApprovedUids(config: config, roomCode: roomCode, addUid: candidateUid, removeUid: nil)

        // 2. Mettre à jour members/{candidateUid}.status = approved + reviewedAt
        try await commitWrite(
            config: config,
            relativePath: "rooms/\(roomCode)/members/\(candidateUid)",
            fields: ["status": ["stringValue": "approved"]],
            updateMask: ["status"],
            currentDocument: ["exists": true],
            serverTimestampFields: ["reviewedAt"]
        )
    }

    func rejectMember(config: SalonFirebaseConfig, roomCode: String, candidateUid: String) async throws {
        try await commitWrite(
            config: config,
            relativePath: "rooms/\(roomCode)/members/\(candidateUid)",
            fields: ["status": ["stringValue": "rejected"]],
            updateMask: ["status"],
            currentDocument: ["exists": true],
            serverTimestampFields: ["reviewedAt"]
        )
        try? await updateRoomApprovedUids(config: config, roomCode: roomCode, addUid: nil, removeUid: candidateUid)
    }

    func updateRoomApprovedUids(
        config: SalonFirebaseConfig,
        roomCode: String,
        addUid: String?,
        removeUid: String?
    ) async throws {
        for attempt in 0..<4 {
            guard let roomDoc = try await getDocument(config: config, path: "rooms/\(roomCode)"),
                  let room = parseRoom(roomDoc, fallbackCode: roomCode) else {
                throw SalonError.roomNotFound
            }
            var list = room.approvedUids
            if let add = addUid, !list.contains(add) {
                list.append(add)
            }
            if let rem = removeUid {
                list.removeAll { $0 == rem }
            }
            let values = list.map { ["stringValue": $0] }
            do {
                try await commitWrite(
                    config: config,
                    relativePath: "rooms/\(roomCode)",
                    fields: ["approvedUids": ["arrayValue": ["values": values]]],
                    updateMask: ["approvedUids"],
                    currentDocument: room.updateTime.map { ["updateTime": $0] } ?? ["exists": true],
                    serverTimestampFields: []
                )
                return
            } catch {
                if attempt == 3 { throw error }
            }
        }
    }

    func leaveRoom(config: SalonFirebaseConfig, roomCode: String, uid: String) async throws {
        try? await deleteDocument(config: config, path: "rooms/\(roomCode)/members/\(uid)")
        try? await updateRoomApprovedUids(config: config, roomCode: roomCode, addUid: nil, removeUid: uid)
    }

    func closeAndPurgeRoom(config: SalonFirebaseConfig, roomCode: String) async throws {
        try? await commitWrite(
            config: config,
            relativePath: "rooms/\(roomCode)",
            fields: ["status": ["stringValue": "closed"]],
            updateMask: ["status"],
            currentDocument: ["exists": true],
            serverTimestampFields: []
        )
        try? await Task.sleep(nanoseconds: 180_000_000)

        if let transfers = try? await listTransfers(config: config, roomCode: roomCode) {
            for tr in transfers {
                await purgeTransferDocs(config: config, roomCode: roomCode, transferId: tr.id, chunkCount: tr.chunkCount)
            }
        }

        if let members = try? await listMembers(config: config, roomCode: roomCode) {
            for m in members {
                try? await deleteDocument(config: config, path: "rooms/\(roomCode)/members/\(m.uid)")
            }
        }

        try? await deleteDocument(config: config, path: "rooms/\(roomCode)")
    }

    // MARK: - Transferts & Segments

    func listTransfers(config: SalonFirebaseConfig, roomCode: String) async throws -> [SalonTransfer] {
        let docs = try await listCollection(
            config: config,
            path: "rooms/\(roomCode)/transfers",
            orderBy: "createdAt",
            pageSize: 100
        )
        return docs.compactMap(parseTransfer)
            .sorted { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
    }

    func createTransfer(
        config: SalonFirebaseConfig,
        roomCode: String,
        transferId: String,
        senderUid: String,
        senderName: String,
        kind: SalonTransferKind,
        title: String,
        fileName: String,
        mimeType: String,
        language: String,
        textBody: String,
        byteSize: Int64,
        chunkCount: Int,
        ready: Bool,
        recipientUids: [String],
        expiresAt: Date
    ) async throws {
        let fields: [String: Any] = [
            "senderUid": ["stringValue": senderUid],
            "senderName": ["stringValue": senderName],
            "kind": ["stringValue": kind.rawValue],
            "title": ["stringValue": title],
            "fileName": ["stringValue": fileName],
            "mimeType": ["stringValue": mimeType],
            "language": ["stringValue": language],
            "textBody": ["stringValue": textBody],
            "byteSize": ["integerValue": String(byteSize)],
            "chunkCount": ["integerValue": String(chunkCount)],
            "ready": ["booleanValue": ready],
            "recipientUids": ["arrayValue": ["values": recipientUids.map { ["stringValue": $0] }]],
            "ackedBy": ["arrayValue": ["values": [["stringValue": senderUid]]]],
            "expiresAt": ["timestampValue": formatRFC3339(expiresAt)]
        ]
        try await commitWrite(
            config: config,
            relativePath: "rooms/\(roomCode)/transfers/\(transferId)",
            fields: fields,
            updateMask: nil,
            currentDocument: ["exists": false],
            serverTimestampFields: ["createdAt"]
        )
    }

    func uploadChunk(
        config: SalonFirebaseConfig,
        roomCode: String,
        transferId: String,
        index: Int,
        base64Data: String
    ) async throws {
        let fields: [String: Any] = [
            "index": ["integerValue": String(index)],
            "data": ["stringValue": base64Data]
        ]
        try await commitWrite(
            config: config,
            relativePath: "rooms/\(roomCode)/transfers/\(transferId)/chunks/\(index)",
            fields: fields,
            updateMask: nil,
            currentDocument: ["exists": false],
            serverTimestampFields: []
        )
    }

    func markTransferReady(config: SalonFirebaseConfig, roomCode: String, transferId: String) async throws {
        try await commitWrite(
            config: config,
            relativePath: "rooms/\(roomCode)/transfers/\(transferId)",
            fields: ["ready": ["booleanValue": true]],
            updateMask: ["ready"],
            currentDocument: ["exists": true],
            serverTimestampFields: []
        )
    }

    func listChunks(config: SalonFirebaseConfig, roomCode: String, transferId: String) async throws -> [SalonChunk] {
        let docs = try await listCollection(
            config: config,
            path: "rooms/\(roomCode)/transfers/\(transferId)/chunks",
            orderBy: "index",
            pageSize: 100
        )
        return docs.compactMap(parseChunk).sorted { $0.index < $1.index }
    }

    func ackTransfer(
        config: SalonFirebaseConfig,
        roomCode: String,
        transferId: String,
        uid: String
    ) async throws -> SalonTransfer? {
        for attempt in 0..<4 {
            guard let doc = try await getDocument(config: config, path: "rooms/\(roomCode)/transfers/\(transferId)"),
                  let transfer = parseTransfer(doc) else {
                return nil
            }
            if transfer.ackedBy.contains(uid) {
                return transfer
            }
            var nextAcked = transfer.ackedBy
            nextAcked.append(uid)
            let values = nextAcked.map { ["stringValue": $0] }
            do {
                try await commitWrite(
                    config: config,
                    relativePath: "rooms/\(roomCode)/transfers/\(transferId)",
                    fields: ["ackedBy": ["arrayValue": ["values": values]]],
                    updateMask: ["ackedBy"],
                    currentDocument: transfer.updateTime.map { ["updateTime": $0] } ?? ["exists": true],
                    serverTimestampFields: []
                )
                return SalonTransfer(
                    id: transfer.id,
                    senderUid: transfer.senderUid,
                    senderName: transfer.senderName,
                    kind: transfer.kind,
                    title: transfer.title,
                    fileName: transfer.fileName,
                    mimeType: transfer.mimeType,
                    language: transfer.language,
                    textBody: transfer.textBody,
                    byteSize: transfer.byteSize,
                    chunkCount: transfer.chunkCount,
                    ready: transfer.ready,
                    recipientUids: transfer.recipientUids,
                    ackedBy: nextAcked,
                    createdAt: transfer.createdAt,
                    expiresAt: transfer.expiresAt,
                    updateTime: transfer.updateTime
                )
            } catch {
                if attempt == 3 { throw error }
            }
        }
        return nil
    }

    func purgeTransferDocs(
        config: SalonFirebaseConfig,
        roomCode: String,
        transferId: String,
        chunkCount: Int
    ) async {
        if let chunks = try? await listChunks(config: config, roomCode: roomCode, transferId: transferId) {
            for ch in chunks {
                try? await deleteDocument(
                    config: config,
                    path: "rooms/\(roomCode)/transfers/\(transferId)/chunks/\(ch.index)"
                )
            }
        } else if chunkCount > 0 {
            for idx in 0..<chunkCount {
                try? await deleteDocument(
                    config: config,
                    path: "rooms/\(roomCode)/transfers/\(transferId)/chunks/\(idx)"
                )
            }
        }

        try? await deleteDocument(config: config, path: "rooms/\(roomCode)/transfers/\(transferId)")
    }

    // MARK: - Couche HTTP REST générique

    private func authorizedRequest(config: SalonFirebaseConfig, url: URL, method: String) async throws -> URLRequest {
        let auth = try await ensureAuthenticated(config: config)
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(auth.idToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        return req
    }

    private func getDocument(config: SalonFirebaseConfig, path: String) async throws -> [String: Any]? {
        guard let url = URL(string: "\(firestoreBaseURL(config: config))/\(path)") else {
            throw SalonError.invalidConfig("Chemin Firestore invalide.")
        }
        let req = try await authorizedRequest(config: config, url: url, method: "GET")
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        guard (200..<300).contains(code) else {
            throw mapFirestoreError(statusCode: code, data: data)
        }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func listCollection(
        config: SalonFirebaseConfig,
        path: String,
        orderBy: String,
        pageSize: Int
    ) async throws -> [[String: Any]] {
        var allDocs: [[String: Any]] = []
        var nextPageToken: String? = nil

        repeat {
            var comps = URLComponents(string: "\(firestoreBaseURL(config: config))/\(path)")
            var queryItems = [
                URLQueryItem(name: "orderBy", value: orderBy),
                URLQueryItem(name: "pageSize", value: String(pageSize))
            ]
            if let token = nextPageToken, !token.isEmpty {
                queryItems.append(URLQueryItem(name: "pageToken", value: token))
            }
            comps?.queryItems = queryItems

            guard let url = comps?.url else {
                throw SalonError.invalidConfig("URL collection Firestore invalide.")
            }
            let req = try await authorizedRequest(config: config, url: url, method: "GET")
            let (data, response) = try await session.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 { return [] }
            guard (200..<300).contains(code) else {
                throw mapFirestoreError(statusCode: code, data: data)
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                break
            }
            if let docs = json["documents"] as? [[String: Any]] {
                allDocs.append(contentsOf: docs)
            }
            nextPageToken = json["nextPageToken"] as? String
        } while nextPageToken != nil && !(nextPageToken?.isEmpty ?? true)

        return allDocs
    }

    private func commitWrite(
        config: SalonFirebaseConfig,
        relativePath: String,
        fields: [String: Any],
        updateMask: [String]?,
        currentDocument: [String: Any]?,
        serverTimestampFields: [String]
    ) async throws {
        guard let url = URL(string: "\(firestoreBaseURL(config: config)):commit") else {
            throw SalonError.invalidConfig("URL commit Firestore invalide.")
        }
        var writeObj: [String: Any] = [
            "update": [
                "name": documentResourceName(config: config, relativePath: relativePath),
                "fields": fields
            ]
        ]
        if let mask = updateMask {
            writeObj["updateMask"] = ["fieldPaths": mask]
        }
        if let cond = currentDocument {
            writeObj["currentDocument"] = cond
        }
        if !serverTimestampFields.isEmpty {
            writeObj["updateTransforms"] = serverTimestampFields.map { field in
                ["fieldPath": field, "setToServerValue": "REQUEST_TIME"]
            }
        }

        var req = try await authorizedRequest(config: config, url: url, method: "POST")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["writes": [writeObj]])

        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw mapFirestoreError(statusCode: code, data: data)
        }
    }

    private func deleteDocument(config: SalonFirebaseConfig, path: String) async throws {
        guard let url = URL(string: "\(firestoreBaseURL(config: config))/\(path)") else {
            throw SalonError.invalidConfig("Chemin suppression Firestore invalide.")
        }
        let req = try await authorizedRequest(config: config, url: url, method: "DELETE")
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return }
        guard (200..<300).contains(code) else {
            throw mapFirestoreError(statusCode: code, data: data)
        }
    }

    // MARK: - Parsers Firestore REST JSON

    private func docId(from name: String?) -> String {
        guard let name else { return "" }
        return String(name.split(separator: "/").last ?? "")
    }

    private func parseRoom(_ doc: [String: Any], fallbackCode: String) -> SalonRoom? {
        guard let fields = doc["fields"] as? [String: Any] else { return nil }
        let code = readString(fields["code"]) ?? (docId(from: doc["name"] as? String).isEmpty ? fallbackCode : docId(from: doc["name"] as? String))
        guard let hostUid = readString(fields["hostUid"]) else { return nil }
        return SalonRoom(
            code: code,
            name: readString(fields["name"]) ?? "Salon",
            hostUid: hostUid,
            status: readString(fields["status"]) ?? "open",
            approvedUids: readStringArray(fields["approvedUids"]),
            createdAt: readTimestamp(fields["createdAt"]),
            expiresAt: readTimestamp(fields["expiresAt"]),
            updateTime: doc["updateTime"] as? String
        )
    }

    private func parseMember(_ doc: [String: Any]) -> SalonMember? {
        guard let fields = doc["fields"] as? [String: Any] else { return nil }
        let uid = readString(fields["uid"]) ?? docId(from: doc["name"] as? String)
        guard !uid.isEmpty else { return nil }
        return SalonMember(
            uid: uid,
            displayName: readString(fields["displayName"]) ?? "Appareil",
            role: SalonRole(rawValue: readString(fields["role"]) ?? "guest") ?? .guest,
            status: SalonMemberStatus(rawValue: readString(fields["status"]) ?? "pending") ?? .pending,
            joinedAt: readTimestamp(fields["joinedAt"]),
            lastSeen: readTimestamp(fields["lastSeen"]),
            reviewedAt: readTimestamp(fields["reviewedAt"])
        )
    }

    private func parseTransfer(_ doc: [String: Any]) -> SalonTransfer? {
        guard let fields = doc["fields"] as? [String: Any] else { return nil }
        let id = docId(from: doc["name"] as? String)
        guard !id.isEmpty, let senderUid = readString(fields["senderUid"]) else { return nil }
        return SalonTransfer(
            id: id,
            senderUid: senderUid,
            senderName: readString(fields["senderName"]) ?? "Appareil",
            kind: SalonTransferKind(rawValue: readString(fields["kind"]) ?? "text") ?? .text,
            title: readString(fields["title"]) ?? "",
            fileName: readString(fields["fileName"]) ?? "",
            mimeType: readString(fields["mimeType"]) ?? "application/octet-stream",
            language: readString(fields["language"]) ?? "texte",
            textBody: readString(fields["textBody"]) ?? "",
            byteSize: readInt64(fields["byteSize"]) ?? 0,
            chunkCount: Int(readInt64(fields["chunkCount"]) ?? 0),
            ready: readBool(fields["ready"]) ?? false,
            recipientUids: readStringArray(fields["recipientUids"]),
            ackedBy: readStringArray(fields["ackedBy"]),
            createdAt: readTimestamp(fields["createdAt"]),
            expiresAt: readTimestamp(fields["expiresAt"]),
            updateTime: doc["updateTime"] as? String
        )
    }

    private func parseChunk(_ doc: [String: Any]) -> SalonChunk? {
        guard let fields = doc["fields"] as? [String: Any],
              let idx = readInt64(fields["index"]),
              let data = readString(fields["data"]) else {
            return nil
        }
        return SalonChunk(index: Int(idx), data: data)
    }

    private func readString(_ raw: Any?) -> String? {
        (raw as? [String: Any])?["stringValue"] as? String
    }

    private func readBool(_ raw: Any?) -> Bool? {
        (raw as? [String: Any])?["booleanValue"] as? Bool
    }

    private func readInt64(_ raw: Any?) -> Int64? {
        guard let dict = raw as? [String: Any] else { return nil }
        if let str = dict["integerValue"] as? String { return Int64(str) }
        if let num = dict["integerValue"] as? NSNumber { return num.int64Value }
        return nil
    }

    private func readStringArray(_ raw: Any?) -> [String] {
        guard let dict = raw as? [String: Any],
              let arr = dict["arrayValue"] as? [String: Any],
              let values = arr["values"] as? [[String: Any]] else {
            return []
        }
        return values.compactMap { $0["stringValue"] as? String }
    }

    private func readTimestamp(_ raw: Any?) -> Date? {
        guard let str = (raw as? [String: Any])?["timestampValue"] as? String else { return nil }
        return Self.parseRFC3339(str)
    }

    private func formatRFC3339(_ date: Date) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt.string(from: date)
    }

    private static func parseRFC3339(_ str: String) -> Date? {
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = frac.date(from: str) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: str)
    }

    private func mapFirestoreError(statusCode: Int, data: Data) -> SalonError {
        let msg = extractGoogleAPIError(from: data)
        if statusCode == 403 {
            return .permissionDenied("Accès refusé par les règles Firestore : \(msg)")
        }
        return .networkFailure("Erreur Firestore (\(statusCode)) : \(msg)")
    }

    private func extractGoogleAPIError(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = json["error"] as? [String: Any],
           let msg = err["message"] as? String {
            return msg
        }
        return String(decoding: data, as: UTF8.self)
    }
}
