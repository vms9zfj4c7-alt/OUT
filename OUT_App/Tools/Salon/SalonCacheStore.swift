import Foundation

/// Cache local persistant des partages reçus ou envoyés (aucun stockage serveur permanent requis).
@MainActor
final class SalonCacheStore {
    private let rootDir: URL
    private let blobsDir: URL
    private let indexURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let base = appSupport.appendingPathComponent("OUTSalonCache", isDirectory: true)
        let blobs = base.appendingPathComponent("blobs", isDirectory: true)
        try? FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        self.rootDir = base
        self.blobsDir = blobs
        self.indexURL = base.appendingPathComponent("index.json")
    }

    func loadAll() -> [SalonCachedItem] {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? decoder.decode([SalonCachedItem].self, from: data) else {
            return []
        }
        return decoded.sorted { $0.createdAtMs > $1.createdAtMs }
    }

    func items(forRoom roomCode: String) -> [SalonCachedItem] {
        loadAll().filter { $0.roomCode == roomCode }
    }

    func allCachedRoomCodes() -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for item in loadAll() where !item.roomCode.isEmpty {
            if seen.insert(item.roomCode).inserted {
                ordered.append(item.roomCode)
            }
        }
        return ordered
    }

    func item(roomCode: String, transferId: String) -> SalonCachedItem? {
        let key = SalonCachedItem.makeKey(roomCode: roomCode, transferId: transferId)
        return loadAll().first { $0.cacheKey == key }
    }

    func fileURL(for item: SalonCachedItem) -> URL? {
        guard let localFileName = item.localFileName, !localFileName.isEmpty else { return nil }
        let url = blobsDir.appendingPathComponent(localFileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    @discardableResult
    func save(
        roomCode: String,
        transferId: String,
        kind: SalonTransferKind,
        title: String,
        fileName: String,
        mimeType: String,
        language: String,
        byteSize: Int64,
        senderUid: String,
        senderName: String,
        textBody: String,
        fileData: Data?,
        createdAtMs: TimeInterval,
        purgedFromServer: Bool = false
    ) throws -> SalonCachedItem {
        let key = SalonCachedItem.makeKey(roomCode: roomCode, transferId: transferId)
        var savedBlobName: String?

        if let data = fileData, kind == .file {
            let cleanName = sanitizeFileName(fileName.isEmpty ? title : fileName)
            let blobName = "\(roomCode)_\(transferId)_\(cleanName)"
            let dest = blobsDir.appendingPathComponent(blobName)
            try data.write(to: dest, options: .atomic)
            savedBlobName = blobName
        }

        var list = loadAll()
        let existingIdx = list.firstIndex { $0.cacheKey == key }
        let record = SalonCachedItem(
            cacheKey: key,
            roomCode: roomCode,
            transferId: transferId,
            kind: kind,
            title: title,
            fileName: fileName,
            mimeType: mimeType,
            language: language,
            byteSize: byteSize,
            senderUid: senderUid,
            senderName: senderName,
            textBody: textBody,
            localFileName: savedBlobName ?? existingIdx.flatMap { list[$0].localFileName },
            createdAtMs: createdAtMs,
            cachedAtMs: Date().timeIntervalSince1970 * 1000.0,
            purgedFromServer: purgedFromServer || (existingIdx.map { list[$0].purgedFromServer } ?? false)
        )

        if let idx = existingIdx {
            list[idx] = record
        } else {
            list.insert(record, at: 0)
        }
        persist(list)
        return record
    }

    func markPurged(roomCode: String, transferId: String) {
        let key = SalonCachedItem.makeKey(roomCode: roomCode, transferId: transferId)
        var list = loadAll()
        guard let idx = list.firstIndex(where: { $0.cacheKey == key }) else { return }
        if !list[idx].purgedFromServer {
            list[idx].purgedFromServer = true
            persist(list)
        }
    }

    func delete(roomCode: String, transferId: String) {
        let key = SalonCachedItem.makeKey(roomCode: roomCode, transferId: transferId)
        var list = loadAll()
        if let idx = list.firstIndex(where: { $0.cacheKey == key }) {
            if let blobName = list[idx].localFileName {
                try? FileManager.default.removeItem(at: blobsDir.appendingPathComponent(blobName))
            }
            list.remove(at: idx)
            persist(list)
        }
    }

    func clearRoom(_ roomCode: String) {
        var list = loadAll()
        for item in list where item.roomCode == roomCode {
            if let blobName = item.localFileName {
                try? FileManager.default.removeItem(at: blobsDir.appendingPathComponent(blobName))
            }
        }
        if let blobFiles = try? FileManager.default.contentsOfDirectory(at: blobsDir, includingPropertiesForKeys: nil) {
            let prefix = "\(roomCode)_"
            for fileURL in blobFiles where fileURL.lastPathComponent.hasPrefix(prefix) {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
        list.removeAll { $0.roomCode == roomCode }
        if list.isEmpty {
            clearAll()
        } else {
            persist(list)
        }
    }

    func clearAll() {
        let list = loadAll()
        for item in list {
            if let blobName = item.localFileName {
                try? FileManager.default.removeItem(at: blobsDir.appendingPathComponent(blobName))
            }
        }
        if let remainingFiles = try? FileManager.default.contentsOfDirectory(at: blobsDir, includingPropertiesForKeys: nil) {
            for fileURL in remainingFiles {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
        persist([])
    }

    private func persist(_ items: [SalonCachedItem]) {
        if let data = try? encoder.encode(items) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    private func sanitizeFileName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let cleaned = trimmed.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let res = String(cleaned)
        return res.isEmpty ? "fichier.bin" : String(res.prefix(80))
    }
}
