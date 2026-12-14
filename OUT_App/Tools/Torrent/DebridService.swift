import Foundation
import Security
import UIKit

// MARK: - Trousseau iOS sécurisé (Clés Débrideurs & API Catalogue)

enum TorrentKeychainStore {
    private static let service = "com.out.app.torrent"

    enum Slot: String {
        case debridRealDebrid = "debrid_real_debrid"
        case debridAllDebrid = "debrid_all_debrid"
        case debridTorBox = "debrid_torbox"
        case debridPremiumize = "debrid_premiumize"
        case debridCustom = "debrid_custom"
        case mediaTMDB = "media_tmdb"
        case mediaRAWG = "media_rawg"
        case mediaSteamGridDB = "media_steamgriddb"
        case mediaOMDb = "media_omdb"
        case mediaCustom = "media_custom"

        static func forDebrid(_ provider: DebridProvider) -> Slot {
            switch provider {
            case .realDebrid: return .debridRealDebrid
            case .allDebrid: return .debridAllDebrid
            case .torbox: return .debridTorBox
            case .premiumize: return .debridPremiumize
            case .custom: return .debridCustom
            }
        }
    }

    static func load(slot: Slot) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: slot.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else {
            return ""
        }
        return key
    }

    static func save(_ value: String, slot: Slot) {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        delete(slot: slot)
        guard !clean.isEmpty, let data = clean.data(using: .utf8) else { return }

        let attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: slot.rawValue,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: data
        ]
        _ = SecItemAdd(attrs as CFDictionary, nil)
    }

    static func delete(slot: Slot) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: slot.rawValue
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Client Multi-Débrideurs (Real-Debrid, AllDebrid, TorBox, Premiumize, Perso)

enum DebridService {

    private static let rdBase = "https://api.real-debrid.com/rest/1.0"
    private static let adBase = "https://api.alldebrid.com"
    private static let tbBase = "https://api.torbox.app/v1/api"
    private static let pmBase = "https://www.premiumize.me/api"

    // MARK: - Test de compte

    static func testAccount(
        provider: DebridProvider,
        customBaseURL: String,
        apiKey: String
    ) async throws -> DebridAccountStatus {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            throw TorrentToolError.missingDebridAPIKey(provider)
        }

        switch provider {
        case .realDebrid:
            let data = try await request(
                url: "\(rdBase)/user",
                headers: ["Authorization": "Bearer \(cleanKey)"]
            )
            let obj = try parseJSONDictionary(data)
            let username = (obj["username"] as? String) ?? "Utilisateur RD"
            let typeStr = (obj["type"] as? String) ?? "free"
            let expiration = obj["expiration"] as? String
            let points = (obj["points"] as? Int) ?? 0
            return DebridAccountStatus(
                provider: .realDebrid,
                username: username,
                isPremium: typeStr.lowercased() == "premium",
                expirationText: expiration,
                detail: "\(typeStr.capitalized) · \(points) pts fidélité"
            )

        case .allDebrid:
            let data = try await request(
                url: "\(adBase)/v4.1/user",
                headers: ["Authorization": "Bearer \(cleanKey)"]
            )
            let envelope = try parseJSONDictionary(data)
            try validateAllDebridEnvelope(envelope)
            let user = ((envelope["data"] as? [String: Any])?["user"] as? [String: Any]) ?? [:]
            let username = (user["username"] as? String) ?? "Utilisateur AD"
            let isPrem = (user["isPremium"] as? Bool) ?? false
            let expEpoch = user["premiumUntil"] as? Double
            let expText = expEpoch.map {
                Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .omitted)
            }
            return DebridAccountStatus(
                provider: .allDebrid,
                username: username,
                isPremium: isPrem,
                expirationText: expText,
                detail: isPrem ? "Compte Premium actif" : "Compte gratuit / essai"
            )

        case .torbox:
            let data = try await request(
                url: "\(tbBase)/user/me?settings=false",
                headers: ["Authorization": "Bearer \(cleanKey)"]
            )
            let envelope = try parseJSONDictionary(data)
            try validateTorBoxEnvelope(envelope)
            let user = (envelope["data"] as? [String: Any]) ?? [:]
            let email = (user["email"] as? String) ?? "Utilisateur TorBox"
            let isSub = (user["is_subscribed"] as? Bool) ?? false
            let exp = user["premium_expires_at"] as? String
            return DebridAccountStatus(
                provider: .torbox,
                username: email,
                isPremium: isSub,
                expirationText: exp,
                detail: isSub ? "Abonnement TorBox actif" : "Plan gratuit"
            )

        case .premiumize:
            guard let url = appendingQueryItems(
                to: "\(pmBase)/account/info",
                items: [URLQueryItem(name: "apikey", value: cleanKey)]
            ) else {
                throw TorrentToolError.debridAPIError("URL Premiumize invalide.")
            }
            let data = try await request(url: url.absoluteString)
            let obj = try parseJSONDictionary(data)
            try validatePremiumizeEnvelope(obj)
            let custID = (obj["customer_id"] as? String)
                ?? (obj["customer_id"] as? NSNumber)?.stringValue
                ?? "Premiumize"
            let premUntil = obj["premium_until"] as? Double
            let isPrem = (premUntil ?? 0) > Date().timeIntervalSince1970
            let expText = premUntil.map {
                Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .omitted)
            }
            let fairUse = (obj["limit_used"] as? Double).map { String(format: "%.0f%% quota utilisé", $0 * 100) } ?? ""
            return DebridAccountStatus(
                provider: .premiumize,
                username: "ID \(custID)",
                isPremium: isPrem,
                expirationText: expText,
                detail: fairUse.isEmpty ? (isPrem ? "Premium actif" : "Compte standard") : fairUse
            )

        case .custom:
            let base = cleanCustomBase(customBaseURL)
            guard !base.isEmpty else {
                throw TorrentToolError.debridAPIError("Renseignez l'URL de base de votre débrideur personnalisé.")
            }
            let data = try await request(
                url: "\(base)/user",
                headers: ["Authorization": "Bearer \(cleanKey)"]
            )
            let obj = (try? parseJSONDictionary(data)) ?? [:]
            let user = (obj["username"] as? String) ?? (obj["email"] as? String) ?? "Endpoint joignable"
            return DebridAccountStatus(
                provider: .custom,
                username: user,
                isPremium: true,
                expirationText: nil,
                detail: base
            )
        }
    }

    // MARK: - Liste des torrents cloud existants sur le débrideur

    static func listUserTorrents(
        provider: DebridProvider,
        customBaseURL: String,
        apiKey: String
    ) async throws -> [DebridCloudTorrentSummary] {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw TorrentToolError.missingDebridAPIKey(provider) }

        switch provider {
        case .realDebrid:
            let data = try await request(
                url: "\(rdBase)/torrents?limit=50",
                headers: ["Authorization": "Bearer \(cleanKey)"]
            )
            let arr = (try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
            return arr.compactMap { item in
                guard let id = item["id"] as? String else { return nil }
                let status = (item["status"] as? String) ?? ""
                let progress = (item["progress"] as? Double) ?? Double(item["progress"] as? Int ?? 0)
                return DebridCloudTorrentSummary(
                    id: id,
                    provider: .realDebrid,
                    name: (item["filename"] as? String) ?? "Torrent \(id)",
                    hash: item["hash"] as? String,
                    totalBytes: (item["bytes"] as? NSNumber)?.int64Value ?? 0,
                    statusText: rdStatusLabel(status),
                    progressPercent: progress,
                    isReady: status == "downloaded"
                )
            }

        case .allDebrid:
            let data = try await request(
                url: "\(adBase)/v4.1/magnet/status",
                headers: ["Authorization": "Bearer \(cleanKey)"]
            )
            let env = try parseJSONDictionary(data)
            try validateAllDebridEnvelope(env)
            let magnets = ((env["data"] as? [String: Any])?["magnets"] as? [[String: Any]]) ?? []
            return magnets.compactMap { m in
                guard let idNum = (m["id"] as? NSNumber)?.intValue else { return nil }
                let statusCode = (m["statusCode"] as? Int) ?? 0
                let status = (m["status"] as? String) ?? ""
                let size = (m["size"] as? NSNumber)?.int64Value ?? 0
                let perc = (m["processingPerc"] as? Double) ?? (statusCode == 4 ? 100 : 0)
                return DebridCloudTorrentSummary(
                    id: "\(idNum)",
                    provider: .allDebrid,
                    name: (m["filename"] as? String) ?? "Magnet \(idNum)",
                    hash: m["hash"] as? String,
                    totalBytes: size,
                    statusText: status,
                    progressPercent: perc,
                    isReady: statusCode == 4
                )
            }

        case .torbox:
            let data = try await request(
                url: "\(tbBase)/torrents/mylist?bypass_cache=true",
                headers: ["Authorization": "Bearer \(cleanKey)"]
            )
            let env = try parseJSONDictionary(data)
            try validateTorBoxEnvelope(env)
            let items = (env["data"] as? [[String: Any]]) ?? []
            return items.compactMap { t in
                guard let idNum = (t["id"] as? NSNumber)?.intValue else { return nil }
                let progress = ((t["progress"] as? Double) ?? 0) * 100
                let state = (t["download_state"] as? String) ?? ""
                let finished = ((t["download_finished"] as? Bool) ?? false) || ((t["download_present"] as? Bool) ?? false)
                return DebridCloudTorrentSummary(
                    id: "\(idNum)",
                    provider: .torbox,
                    name: (t["name"] as? String) ?? "Torrent \(idNum)",
                    hash: t["hash"] as? String,
                    totalBytes: (t["size"] as? NSNumber)?.int64Value ?? 0,
                    statusText: state.isEmpty ? (finished ? "Prêt" : "En cours") : state,
                    progressPercent: min(100, progress),
                    isReady: finished
                )
            }

        case .premiumize:
            guard let url = appendingQueryItems(
                to: "\(pmBase)/transfer/list",
                items: [URLQueryItem(name: "apikey", value: cleanKey)]
            ) else { return [] }
            let data = try await request(url: url.absoluteString)
            let env = try parseJSONDictionary(data)
            try validatePremiumizeEnvelope(env)
            let transfers = (env["transfers"] as? [[String: Any]]) ?? []
            return transfers.compactMap { tr in
                guard let id = tr["id"] as? String else { return nil }
                let status = (tr["status"] as? String) ?? ""
                let prog = ((tr["progress"] as? Double) ?? 0) * 100
                return DebridCloudTorrentSummary(
                    id: id,
                    provider: .premiumize,
                    name: (tr["name"] as? String) ?? "Transfert \(id)",
                    hash: tr["src"] as? String,
                    totalBytes: 0,
                    statusText: status,
                    progressPercent: prog,
                    isReady: status == "finished" || status == "seeding"
                )
            }

        case .custom:
            return []
        }
    }

    // MARK: - Ouverture et détection des dossiers/fichiers via Débrideur

    static func openCloudTorrent(
        id torrentID: String,
        fallbackName: String,
        provider: DebridProvider,
        customBaseURL: String,
        apiKey: String
    ) async throws -> TorrentSourceManifest {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw TorrentToolError.missingDebridAPIKey(provider) }

        switch provider {
        case .realDebrid:
            let info = try await fetchRDTorrentInfo(id: torrentID, apiKey: cleanKey)
            return buildRDManifest(from: info, rawTorrentData: nil)

        case .allDebrid:
            guard let numID = Int(torrentID) else {
                throw TorrentToolError.debridAPIError("Identifiant AllDebrid invalide.")
            }
            async let statusHashTask = fetchAllDebridMagnetHash(id: numID, apiKey: cleanKey)
            let files = try await fetchAllDebridMagnetFiles(id: numID, apiKey: cleanKey)
            let resolvedHash = await statusHashTask
            let resolvedMagnet = resolvedHash.map {
                TorrentBencodeParser.buildMagnetURI(hash: $0, displayName: fallbackName)
            }
            return buildManifestFromEntries(
                title: fallbackName,
                kind: .debridTransfer,
                hash: resolvedHash,
                magnetURI: resolvedMagnet,
                rawData: nil,
                entries: files,
                provider: .allDebrid,
                debridTorrentID: torrentID,
                statusText: files.isEmpty ? "En attente de fichiers" : "Prêt"
            )

        case .torbox:
            let item = try await fetchTorBoxTorrentByID(id: torrentID, apiKey: cleanKey)
            return buildTorBoxManifest(from: item, fallbackTitle: fallbackName)

        case .premiumize:
            // Pour Premiumize, on récupère l'arborescence si un folder_id existe
            guard let listURL = appendingQueryItems(
                to: "\(pmBase)/transfer/list",
                items: [URLQueryItem(name: "apikey", value: cleanKey)]
            ) else {
                throw TorrentToolError.debridAPIError("URL Premiumize invalide.")
            }
            let data = try await request(url: listURL.absoluteString)
            let env = try parseJSONDictionary(data)
            try validatePremiumizeEnvelope(env)
            let transfers = (env["transfers"] as? [[String: Any]]) ?? []
            guard let transfer = transfers.first(where: { ($0["id"] as? String) == torrentID }) else {
                throw TorrentToolError.debridAPIError("Transfert Premiumize introuvable.")
            }
            if let src = transfer["src"] as? String, !src.isEmpty {
                return try await inspectPremiumizeDirectDL(
                    source: src,
                    titleHint: (transfer["name"] as? String) ?? fallbackName,
                    apiKey: cleanKey
                )
            }
            if let folderID = transfer["folder_id"] as? String, !folderID.isEmpty {
                let entries = try await listPremiumizeFolderRecursive(folderID: folderID, prefix: "", apiKey: cleanKey)
                return buildManifestFromEntries(
                    title: (transfer["name"] as? String) ?? fallbackName,
                    kind: .debridTransfer,
                    hash: nil,
                    magnetURI: nil,
                    rawData: nil,
                    entries: entries,
                    provider: .premiumize,
                    debridTorrentID: torrentID,
                    statusText: transfer["status"] as? String
                )
            }
            throw TorrentToolError.debridAPIError("Aucun dossier de fichiers disponible pour ce transfert Premiumize.")

        case .custom:
            throw TorrentToolError.debridAPIError("Liste non supportée pour ce débrideur personnalisé.")
        }
    }

    /// Envoie un magnet ou un .torrent au débrideur uniquement pour lire l'arborescence complète des fichiers/dossiers.
    static func inspectMagnetOrTorrentViaDebrid(
        magnetURI: String?,
        rawTorrentData: Data?,
        titleHint: String?,
        provider: DebridProvider,
        customBaseURL: String,
        apiKey: String
    ) async throws -> TorrentSourceManifest {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw TorrentToolError.missingDebridAPIKey(provider) }

        switch provider {
        case .realDebrid:
            let torrentID: String
            if let rawData = rawTorrentData {
                torrentID = try await addRDTorrentFile(rawData: rawData, apiKey: cleanKey)
            } else if let magnet = magnetURI {
                torrentID = try await addRDMagnet(magnet: magnet, apiKey: cleanKey)
            } else {
                throw TorrentToolError.emptyInput
            }

            // Attend brièvement la conversion des métadonnées BitTorrent (magnet -> liste des fichiers)
            var latestInfo = try await fetchRDTorrentInfo(id: torrentID, apiKey: cleanKey)
            for _ in 0..<12 {
                let status = (latestInfo["status"] as? String) ?? ""
                let files = (latestInfo["files"] as? [[String: Any]]) ?? []
                if !files.isEmpty && status != "magnet_conversion" {
                    break
                }
                if ["magnet_error", "error", "virus", "dead"].contains(status) {
                    throw TorrentToolError.debridAPIError("Real-Debrid a renvoyé l'état : \(status)")
                }
                try await Task.sleep(nanoseconds: 1_000_000_000)
                latestInfo = try await fetchRDTorrentInfo(id: torrentID, apiKey: cleanKey)
            }
            return buildRDManifest(from: latestInfo, rawTorrentData: rawTorrentData)

        case .allDebrid:
            let magnetID: Int
            let resolvedTitle: String
            var resolvedHash: String? = magnetURI.flatMap { try? TorrentBencodeParser.parseMagnetURI($0).infoHash }
            if let rawData = rawTorrentData {
                if resolvedHash == nil, let parsedRaw = try? TorrentBencodeParser.parseTorrentFile(data: rawData) {
                    resolvedHash = parsedRaw.infoHash
                }
                let uploaded = try await uploadAllDebridTorrentFile(rawData: rawData, apiKey: cleanKey)
                magnetID = uploaded.id
                resolvedTitle = uploaded.name ?? titleHint ?? "Torrent AllDebrid"
            } else if let magnet = magnetURI {
                let uploaded = try await uploadAllDebridMagnet(magnet: magnet, apiKey: cleanKey)
                magnetID = uploaded.id
                resolvedTitle = uploaded.name ?? titleHint ?? "Magnet AllDebrid"
            } else {
                throw TorrentToolError.emptyInput
            }

            // Attend que AllDebrid termine la conversion / cache (statusCode == 4) avant de lire les fichiers
            do {
                try await waitForAllDebridReady(id: magnetID, apiKey: cleanKey, maxWaitSeconds: 18)
            } catch TorrentToolError.fileNotCachedOrTimedOut {
                // La conversion peut continuer pendant qu'on tente la lecture des fichiers
            }
            if resolvedHash == nil {
                resolvedHash = await fetchAllDebridMagnetHash(id: magnetID, apiKey: cleanKey)
            }
            var files: [TorrentFileEntry] = []
            for _ in 0..<6 {
                files = (try? await fetchAllDebridMagnetFiles(id: magnetID, apiKey: cleanKey)) ?? []
                if !files.isEmpty { break }
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
            let finalMagnet = magnetURI ?? resolvedHash.map {
                TorrentBencodeParser.buildMagnetURI(hash: $0, displayName: resolvedTitle)
            }
            return buildManifestFromEntries(
                title: resolvedTitle,
                kind: .magnet,
                hash: resolvedHash,
                magnetURI: finalMagnet,
                rawData: rawTorrentData,
                entries: files,
                provider: .allDebrid,
                debridTorrentID: "\(magnetID)",
                statusText: files.isEmpty ? "Conversion en cours sur AllDebrid" : "Fichiers prêts"
            )

        case .torbox:
            let createdID = try await createTorBoxTorrent(magnet: magnetURI, rawData: rawTorrentData, apiKey: cleanKey)
            var item = try await fetchTorBoxTorrentByID(id: "\(createdID)", apiKey: cleanKey)
            for _ in 0..<12 {
                let files = (item["files"] as? [[String: Any]]) ?? []
                if !files.isEmpty { break }
                try await Task.sleep(nanoseconds: 1_200_000_000)
                item = try await fetchTorBoxTorrentByID(id: "\(createdID)", apiKey: cleanKey)
            }
            return buildTorBoxManifest(from: item, fallbackTitle: titleHint ?? "Torrent TorBox")

        case .premiumize:
            var source = magnetURI
            if source == nil,
               let rawData = rawTorrentData,
               let layout = try? TorrentBencodeParser.parseBitTorrentLayout(from: rawData) {
                source = TorrentBencodeParser.buildMagnetURI(
                    hash: layout.infoHashHex,
                    displayName: titleHint ?? layout.name,
                    trackers: layout.trackers
                )
            }
            guard let src = source else {
                throw TorrentToolError.debridAPIError("Utilisez un lien Magnet ou un .torrent avec info_hash pour Premiumize.")
            }
            return try await inspectPremiumizeDirectDL(
                source: src,
                titleHint: titleHint ?? "Torrent Premiumize",
                apiKey: cleanKey
            )

        case .custom:
            throw TorrentToolError.debridAPIError("L'inspection de torrent complet nécessite Real-Debrid, AllDebrid, TorBox ou Premiumize.")
        }
    }

    /// Fallback optionnel si aucun débrideur n'est encore configuré : tente d'obtenir le .torrent en cache public HTTPS par hash.
    static func fetchPublicCachedTorrentFallback(hash: String) async throws -> Data {
        let cleanHash = hash.uppercased()
        let lowerHash = hash.lowercased()
        let candidateURLs = [
            "https://itorrents.org/torrent/\(cleanHash).torrent",
            "https://torrage.info/torrent.php?h=\(cleanHash)",
            "https://btcache.me/torrent/\(cleanHash)",
            "https://itorrents.org/torrent/\(lowerHash).torrent"
        ]
        for urlStr in candidateURLs {
            guard let url = URL(string: urlStr) else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
            if let (data, response) = try? await URLSession.shared.data(for: req),
               let http = response as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               data.first == UInt8(ascii: "d"),
               let layout = try? TorrentBencodeParser.parseBitTorrentLayout(from: data),
               layout.infoHashHex.caseInsensitiveCompare(hash) == .orderedSame {
                return data
            }
        }
        throw TorrentToolError.debridAPIError("Métadonnées magnet absentes des caches publics.")
    }

    // MARK: - Résolution et téléchargement d'UN SEUL fichier exact

    static func resolveSingleFileDirectURL(
        entry: TorrentFileEntry,
        manifest: TorrentSourceManifest?,
        provider: DebridProvider,
        customBaseURL: String,
        apiKey: String,
        forceDebridURLUnlock: Bool = false,
        onPhase: @escaping (TorrentDownloadPhase) -> Void
    ) async throws -> URL {
        // 1. Lien direct (HTTP/HTTPS issu d'une liste ou déjà débridé)
        if let direct = entry.directURL, !direct.isEmpty {
            let lower = direct.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                if cleanKey.isEmpty {
                    guard let url = URL(string: direct) else { throw TorrentToolError.noDownloadLinkFound }
                    return url
                }
                if !forceDebridURLUnlock && isLikelyDirectDownloadURL(direct, provider: provider) {
                    guard let url = URL(string: direct) else { throw TorrentToolError.noDownloadLinkFound }
                    return url
                }
                do {
                    return try await unrestrictSingleURL(
                        direct,
                        provider: provider,
                        customBaseURL: customBaseURL,
                        apiKey: cleanKey
                    )
                } catch {
                    if !forceDebridURLUnlock, !isKnownHosterDomain(direct), let fallbackURL = URL(string: direct) {
                        return fallbackURL
                    }
                    throw error
                }
            } else if lower.hasPrefix("magnet:?") {
                // Un lien magnet individuel dans une liste
                let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanKey.isEmpty else { throw TorrentToolError.missingDebridAPIKey(provider) }
                onPhase(.preparingDebrid)
                let inspected = try await inspectMagnetOrTorrentViaDebrid(
                    magnetURI: direct,
                    rawTorrentData: nil,
                    titleHint: entry.name,
                    provider: provider,
                    customBaseURL: customBaseURL,
                    apiKey: cleanKey
                )
                guard let bestEntry = inspected.files.max(by: { $0.sizeBytes < $1.sizeBytes }),
                      !(bestEntry.directURL?.lowercased().hasPrefix("magnet:?") ?? false) else {
                    throw TorrentToolError.fileNotCachedOrTimedOut("Magnet encore en conversion ou vide sur \(provider.displayName).")
                }
                return try await resolveSingleFileDirectURL(
                    entry: bestEntry,
                    manifest: inspected,
                    provider: provider,
                    customBaseURL: customBaseURL,
                    apiKey: cleanKey,
                    onPhase: onPhase
                )
            }
        }

        // 2. Fichier issu d'un torrent (.torrent ou magnet) -> sélection stricte DU SEUL fichier demandé sur le débrideur
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            throw TorrentToolError.missingDebridAPIKey(provider)
        }

        let resolvedMagnetURI: String? = {
            if let m = manifest?.magnetURI, !m.isEmpty { return m }
            if let h = manifest?.infoHash, !h.isEmpty {
                return TorrentBencodeParser.buildMagnetURI(hash: h, displayName: manifest?.title ?? entry.name, trackers: manifest?.trackers ?? [])
            }
            return nil
        }()

        switch provider {
        case .realDebrid:
            onPhase(.preparingDebrid)
            var torrentID = scopedTorrentID(entry: entry, manifest: manifest, provider: .realDebrid)
            if torrentID == nil {
                if let rawData = manifest?.rawTorrentData {
                    torrentID = try await addRDTorrentFile(rawData: rawData, apiKey: cleanKey)
                } else if let magnet = resolvedMagnetURI {
                    torrentID = try await addRDMagnet(magnet: magnet, apiKey: cleanKey)
                }
            }
            guard let rdID = torrentID else {
                throw TorrentToolError.debridAPIError("Source sans lien magnet ni .torrent exploitable par Real-Debrid.")
            }

            var info = try await fetchRDTorrentInfo(id: rdID, apiKey: cleanKey)
            for _ in 0..<25 where ((info["status"] as? String) == "magnet_conversion") {
                try await Task.sleep(nanoseconds: 1_000_000_000)
                info = try await fetchRDTorrentInfo(id: rdID, apiKey: cleanKey)
                let st = (info["status"] as? String) ?? ""
                if ["magnet_error", "error", "virus", "dead"].contains(st) {
                    throw TorrentToolError.debridAPIError("Real-Debrid a renvoyé l'état : \(st).")
                }
            }
            if (info["status"] as? String) == "magnet_conversion" {
                throw TorrentToolError.fileNotCachedOrTimedOut("Real-Debrid convertit encore ce magnet. Réessayez dans un instant.")
            }

            let rdFiles = (info["files"] as? [[String: Any]]) ?? []
            let matchedRDFileID = matchRealDebridFileID(entry: entry, in: rdFiles)
                ?? (scopedTorrentID(entry: entry, manifest: manifest, provider: .realDebrid) != nil ? entry.debridFileID : nil)
                ?? "\(entry.fileIndex)"
            let currentSelected = rdFiles.filter { ($0["selected"] as? NSNumber)?.intValue == 1 }
            let existingLinks = (info["links"] as? [String]) ?? []
            let currentStatus = (info["status"] as? String) ?? ""
            let selectedMatchingAlone = currentSelected.count == 1
                && "\((currentSelected[0]["id"] as? NSNumber)?.intValue ?? -1)" == matchedRDFileID

            let chosenHosterLink: String
            if currentStatus == "downloaded",
               currentSelected.count == existingLinks.count,
               let selIndex = currentSelected.firstIndex(where: { "\(($0["id"] as? NSNumber)?.intValue ?? -1)" == matchedRDFileID }),
               selIndex < existingLinks.count {
                chosenHosterLink = existingLinks[selIndex]
            } else {
                // Sélection stricte d'UN SEUL fileID sur Real-Debrid
                onPhase(.selectingSingleFile)
                var selectTargetID = rdID
                var targetFileID = matchedRDFileID
                let isAlreadyActiveTarget = selectedMatchingAlone && ["downloading", "queued", "compressing", "uploading"].contains(currentStatus)
                if currentStatus != "waiting_files_selection" && !isAlreadyActiveTarget {
                    if let rawData = manifest?.rawTorrentData {
                        selectTargetID = try await addRDTorrentFile(rawData: rawData, apiKey: cleanKey)
                    } else if let magnet = resolvedMagnetURI {
                        selectTargetID = try await addRDMagnet(magnet: magnet, apiKey: cleanKey)
                    }
                    var waitInfo = try await fetchRDTorrentInfo(id: selectTargetID, apiKey: cleanKey)
                    for _ in 0..<25 where ((waitInfo["status"] as? String) == "magnet_conversion") {
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                        waitInfo = try await fetchRDTorrentInfo(id: selectTargetID, apiKey: cleanKey)
                        let st = (waitInfo["status"] as? String) ?? ""
                        if ["magnet_error", "error", "virus", "dead"].contains(st) {
                            throw TorrentToolError.debridAPIError("Real-Debrid a renvoyé l'état : \(st).")
                        }
                    }
                    if (waitInfo["status"] as? String) == "magnet_conversion" {
                        throw TorrentToolError.fileNotCachedOrTimedOut("Real-Debrid convertit encore ce magnet. Réessayez dans un instant.")
                    }
                    let refreshedFiles = (waitInfo["files"] as? [[String: Any]]) ?? []
                    if let rematched = matchRealDebridFileID(entry: entry, in: refreshedFiles) {
                        targetFileID = rematched
                    }
                    try await selectRDFileIDs(id: selectTargetID, fileIDs: [targetFileID], apiKey: cleanKey)
                } else if currentStatus == "waiting_files_selection" {
                    try await selectRDFileIDs(id: selectTargetID, fileIDs: [targetFileID], apiKey: cleanKey)
                }

                onPhase(.waitingDebridReady)

                var readyInfo = try await fetchRDTorrentInfo(id: selectTargetID, apiKey: cleanKey)
                var attempts = 0
                while ((readyInfo["status"] as? String) != "downloaded") && attempts < 60 {
                    let st = (readyInfo["status"] as? String) ?? ""
                    if ["magnet_error", "error", "virus", "dead"].contains(st) {
                        throw TorrentToolError.debridAPIError("Real-Debrid a renvoyé l'état : \(st).")
                    }
                    attempts += 1
                    try await Task.sleep(nanoseconds: 1_500_000_000)
                    readyInfo = try await fetchRDTorrentInfo(id: selectTargetID, apiKey: cleanKey)
                }

                guard (readyInfo["status"] as? String) == "downloaded",
                      let finalLink = (readyInfo["links"] as? [String])?.first else {
                    throw TorrentToolError.fileNotCachedOrTimedOut("Real-Debrid télécharge encore ce fichier côté serveur. Réessayez dans l'onglet Débrideur.")
                }
                chosenHosterLink = finalLink
            }

            return try await unrestrictSingleURL(
                chosenHosterLink,
                provider: .realDebrid,
                customBaseURL: customBaseURL,
                apiKey: cleanKey
            )

        case .allDebrid:
            onPhase(.preparingDebrid)
            if let encryptedLink = entry.debridFileID, encryptedLink.lowercased().hasPrefix("http") {
                onPhase(.selectingSingleFile)
                return try await unrestrictSingleURL(
                    encryptedLink,
                    provider: .allDebrid,
                    customBaseURL: customBaseURL,
                    apiKey: cleanKey
                )
            }

            let magnetID: Int
            if let existingStr = scopedTorrentID(entry: entry, manifest: manifest, provider: .allDebrid),
               let parsedID = Int(existingStr) {
                magnetID = parsedID
            } else if let rawData = manifest?.rawTorrentData {
                magnetID = try await uploadAllDebridTorrentFile(rawData: rawData, apiKey: cleanKey).id
            } else if let magnet = resolvedMagnetURI {
                magnetID = try await uploadAllDebridMagnet(magnet: magnet, apiKey: cleanKey).id
            } else {
                throw TorrentToolError.debridAPIError("Source sans lien magnet ni .torrent exploitable par AllDebrid.")
            }

            onPhase(.waitingDebridReady)
            try await waitForAllDebridReady(id: magnetID, apiKey: cleanKey, maxWaitSeconds: 60)

            onPhase(.selectingSingleFile)
            let files = try await fetchAllDebridMagnetFiles(id: magnetID, apiKey: cleanKey)
            let matched = matchEntryByPathOrName(target: entry, candidates: files)
            guard let link = matched?.debridFileID ?? matched?.directURL else {
                throw TorrentToolError.fileNotCachedOrTimedOut("Lien du fichier introuvable sur AllDebrid.")
            }
            return try await unrestrictSingleURL(
                link,
                provider: .allDebrid,
                customBaseURL: customBaseURL,
                apiKey: cleanKey
            )

        case .torbox:
            onPhase(.preparingDebrid)
            let existingTBID = scopedTorrentID(entry: entry, manifest: manifest, provider: .torbox)
            let torrentID: String
            if let existing = existingTBID {
                torrentID = existing
            } else if manifest?.rawTorrentData != nil || resolvedMagnetURI != nil {
                let created = try await createTorBoxTorrent(
                    magnet: resolvedMagnetURI,
                    rawData: manifest?.rawTorrentData,
                    apiKey: cleanKey
                )
                torrentID = "\(created)"
            } else {
                throw TorrentToolError.debridAPIError("Source sans lien magnet ni .torrent exploitable par TorBox.")
            }

            onPhase(.waitingDebridReady)
            var item = try await fetchTorBoxTorrentByID(id: torrentID, apiKey: cleanKey)
            var isTorBoxReady = false
            for _ in 0..<40 {
                let stateLower = ((item["download_state"] as? String) ?? "").lowercased()
                if stateLower.contains("error") || stateLower.contains("failed") {
                    throw TorrentToolError.debridAPIError("TorBox a signalé un échec (\(stateLower)).")
                }
                let present = ((item["download_present"] as? Bool) ?? false) || ((item["download_finished"] as? Bool) ?? false)
                if present {
                    isTorBoxReady = true
                    break
                }
                try await Task.sleep(nanoseconds: 1_500_000_000)
                item = try await fetchTorBoxTorrentByID(id: torrentID, apiKey: cleanKey)
            }
            guard isTorBoxReady else {
                throw TorrentToolError.fileNotCachedOrTimedOut("TorBox télécharge encore ce fichier côté serveur. Réessayez dans un instant.")
            }

            let tbFiles = (item["files"] as? [[String: Any]]) ?? []
            let fid = matchTorBoxFileID(entry: entry, in: tbFiles)
                ?? (existingTBID != nil ? entry.debridFileID : nil)
                ?? "\(max(0, entry.fileIndex - 1))"

            onPhase(.selectingSingleFile)
            guard let dlURL = appendingQueryItems(
                to: "\(tbBase)/torrents/requestdl",
                items: [
                    URLQueryItem(name: "token", value: cleanKey),
                    URLQueryItem(name: "torrent_id", value: torrentID),
                    URLQueryItem(name: "file_id", value: fid),
                    URLQueryItem(name: "zip_link", value: "false")
                ]
            ) else {
                throw TorrentToolError.debridAPIError("Requête TorBox invalide.")
            }

            let data = try await request(url: dlURL.absoluteString, headers: ["Authorization": "Bearer \(cleanKey)"])
            let env = try parseJSONDictionary(data)
            try validateTorBoxEnvelope(env)
            guard let urlStr = env["data"] as? String, let resolved = URL(string: urlStr) else {
                throw TorrentToolError.noDownloadLinkFound
            }
            return resolved

        case .premiumize:
            onPhase(.preparingDebrid)
            guard let magnet = resolvedMagnetURI else {
                throw TorrentToolError.debridAPIError("Lien magnet ou info_hash requis pour Premiumize.")
            }
            let inspected = try await inspectPremiumizeDirectDL(
                source: magnet,
                titleHint: manifest?.title ?? entry.name,
                apiKey: cleanKey
            )
            onPhase(.selectingSingleFile)
            let matched = matchEntryByPathOrName(target: entry, candidates: inspected.files)
            guard let direct = matched?.directURL, let url = URL(string: direct) else {
                throw TorrentToolError.noDownloadLinkFound
            }
            return url

        case .custom:
            throw TorrentToolError.debridAPIError("Le téléchargement sélectif de torrent n'est pas pris en charge en mode personnalisé.")
        }
    }

    static func unrestrictSingleURL(
        _ rawLink: String,
        provider: DebridProvider,
        customBaseURL: String,
        apiKey: String
    ) async throws -> URL {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw TorrentToolError.missingDebridAPIKey(provider) }

        switch provider {
        case .realDebrid:
            let body = formEncoded([("link", rawLink)])
            let data = try await request(
                url: "\(rdBase)/unrestrict/link",
                method: "POST",
                body: body,
                headers: [
                    "Authorization": "Bearer \(cleanKey)",
                    "Content-Type": "application/x-www-form-urlencoded"
                ]
            )
            let obj = try parseJSONDictionary(data)
            if let errorMsg = obj["error"] as? String {
                throw TorrentToolError.debridAPIError(errorMsg)
            }
            guard let dlStr = obj["download"] as? String, let url = URL(string: dlStr) else {
                throw TorrentToolError.noDownloadLinkFound
            }
            return url

        case .allDebrid:
            let body = formEncoded([("link", rawLink)])
            let data = try await request(
                url: "\(adBase)/v4.1/link/unlock",
                method: "POST",
                body: body,
                headers: [
                    "Authorization": "Bearer \(cleanKey)",
                    "Content-Type": "application/x-www-form-urlencoded"
                ]
            )
            let env = try parseJSONDictionary(data)
            try validateAllDebridEnvelope(env)
            guard let dlStr = (env["data"] as? [String: Any])?["link"] as? String,
                  let url = URL(string: dlStr) else {
                throw TorrentToolError.noDownloadLinkFound
            }
            return url

        case .torbox:
            let boundary = "Boundary-\(UUID().uuidString)"
            let body = multipartFormData(
                boundary: boundary,
                fields: [("link", rawLink)],
                fileField: nil
            )
            let createData = try await request(
                url: "\(tbBase)/webdl/createwebdownload",
                method: "POST",
                body: body,
                headers: [
                    "Authorization": "Bearer \(cleanKey)",
                    "Content-Type": "multipart/form-data; boundary=\(boundary)"
                ]
            )
            let env = try parseJSONDictionary(createData)
            try validateTorBoxEnvelope(env)
            let payload = env["data"] as? [String: Any]
            guard let webID = (payload?["webdownload_id"] as? NSNumber)?.intValue
                ?? (payload?["torrent_id"] as? NSNumber)?.intValue else {
                throw TorrentToolError.noDownloadLinkFound
            }
            if let listURL = appendingQueryItems(
                to: "\(tbBase)/webdl/mylist",
                items: [
                    URLQueryItem(name: "id", value: "\(webID)"),
                    URLQueryItem(name: "bypass_cache", value: "true")
                ]
            ) {
                for _ in 0..<18 {
                    if let listData = try? await request(url: listURL.absoluteString, headers: ["Authorization": "Bearer \(cleanKey)"]),
                       let listEnv = try? parseJSONDictionary(listData) {
                        let itemDict = (listEnv["data"] as? [String: Any])
                            ?? (listEnv["data"] as? [[String: Any]])?.first
                        let present = ((itemDict?["download_present"] as? Bool) ?? false)
                            || ((itemDict?["download_finished"] as? Bool) ?? false)
                        if present { break }
                    }
                    try await Task.sleep(nanoseconds: 1_200_000_000)
                }
            }
            guard let reqURL = appendingQueryItems(
                to: "\(tbBase)/webdl/requestdl",
                items: [
                    URLQueryItem(name: "token", value: cleanKey),
                    URLQueryItem(name: "web_id", value: "\(webID)")
                ]
            ) else { throw TorrentToolError.noDownloadLinkFound }
            let dlData = try await request(url: reqURL.absoluteString, headers: ["Authorization": "Bearer \(cleanKey)"])
            let dlEnv = try parseJSONDictionary(dlData)
            try validateTorBoxEnvelope(dlEnv)
            guard let finalStr = dlEnv["data"] as? String, let finalURL = URL(string: finalStr) else {
                throw TorrentToolError.noDownloadLinkFound
            }
            return finalURL

        case .premiumize:
            let body = formEncoded([("src", rawLink), ("apikey", cleanKey)])
            let data = try await request(
                url: "\(pmBase)/transfer/directdl",
                method: "POST",
                body: body,
                headers: ["Content-Type": "application/x-www-form-urlencoded"]
            )
            let obj = try parseJSONDictionary(data)
            try validatePremiumizeEnvelope(obj)
            if let location = obj["location"] as? String, let url = URL(string: location) {
                return url
            }
            if let content = (obj["content"] as? [[String: Any]])?.first,
               let link = content["link"] as? String,
               let url = URL(string: link) {
                return url
            }
            throw TorrentToolError.noDownloadLinkFound

        case .custom:
            let base = cleanCustomBase(customBaseURL)
            guard !base.isEmpty else {
                throw TorrentToolError.debridAPIError("URL du débrideur personnalisé vide.")
            }
            let payload = try JSONSerialization.data(withJSONObject: ["link": rawLink])
            let data = try await request(
                url: "\(base)/unrestrict",
                method: "POST",
                body: payload,
                headers: [
                    "Authorization": "Bearer \(cleanKey)",
                    "Content-Type": "application/json"
                ]
            )
            let obj = try parseJSONDictionary(data)
            let resolved = (obj["download"] as? String)
                ?? (obj["url"] as? String)
                ?? (obj["link"] as? String)
                ?? ((obj["data"] as? [String: Any])?["link"] as? String)
            guard let dl = resolved, let url = URL(string: dl) else {
                throw TorrentToolError.noDownloadLinkFound
            }
            return url
        }
    }

    // MARK: - Appels privés Real-Debrid

    private static func addRDMagnet(magnet: String, apiKey: String) async throws -> String {
        let body = formEncoded([("magnet", magnet)])
        let data = try await request(
            url: "\(rdBase)/torrents/addMagnet",
            method: "POST",
            body: body,
            headers: [
                "Authorization": "Bearer \(apiKey)",
                "Content-Type": "application/x-www-form-urlencoded"
            ]
        )
        let obj = try parseJSONDictionary(data)
        if let err = obj["error"] as? String { throw TorrentToolError.debridAPIError(err) }
        guard let id = obj["id"] as? String else {
            throw TorrentToolError.debridAPIError("Réponse addMagnet inattendue.")
        }
        return id
    }

    private static func addRDTorrentFile(rawData: Data, apiKey: String) async throws -> String {
        let data = try await request(
            url: "\(rdBase)/torrents/addTorrent",
            method: "PUT",
            body: rawData,
            headers: [
                "Authorization": "Bearer \(apiKey)",
                "Content-Type": "application/octet-stream"
            ]
        )
        let obj = try parseJSONDictionary(data)
        if let err = obj["error"] as? String { throw TorrentToolError.debridAPIError(err) }
        guard let id = obj["id"] as? String else {
            throw TorrentToolError.debridAPIError("Réponse addTorrent inattendue.")
        }
        return id
    }

    private static func fetchRDTorrentInfo(id: String, apiKey: String) async throws -> [String: Any] {
        let data = try await request(
            url: "\(rdBase)/torrents/info/\(id)",
            headers: ["Authorization": "Bearer \(apiKey)"]
        )
        let obj = try parseJSONDictionary(data)
        if let err = obj["error"] as? String { throw TorrentToolError.debridAPIError(err) }
        return obj
    }

    private static func selectRDFileIDs(id: String, fileIDs: [String], apiKey: String) async throws {
        let body = formEncoded([("files", fileIDs.joined(separator: ","))])
        _ = try await request(
            url: "\(rdBase)/torrents/selectFiles/\(id)",
            method: "POST",
            body: body,
            headers: [
                "Authorization": "Bearer \(apiKey)",
                "Content-Type": "application/x-www-form-urlencoded"
            ]
        )
    }

    private static func buildRDManifest(from info: [String: Any], rawTorrentData: Data?) -> TorrentSourceManifest {
        let id = (info["id"] as? String) ?? ""
        let title = (info["filename"] as? String) ?? (info["original_filename"] as? String) ?? "Torrent \(id)"
        let hash = info["hash"] as? String
        let status = (info["status"] as? String) ?? ""
        let rdFiles = (info["files"] as? [[String: Any]]) ?? []
        let links = (info["links"] as? [String]) ?? []

        var entries: [TorrentFileEntry] = []
        var selectedPosition = 0

        for (offset, f) in rdFiles.enumerated() {
            let fileIDNum = (f["id"] as? Int) ?? (offset + 1)
            let rawPath = ((f["path"] as? String) ?? "/fichier_\(fileIDNum)")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let size = (f["bytes"] as? NSNumber)?.int64Value ?? 0
            let isSelected = (f["selected"] as? Int ?? 0) == 1
            var directHosterLink: String?
            if isSelected {
                if status == "downloaded" && selectedPosition < links.count {
                    directHosterLink = links[selectedPosition]
                }
                selectedPosition += 1
            }

            let comps = rawPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            let fileName = comps.last ?? rawPath
            let folderPath = comps.count > 1 ? comps.dropLast().joined(separator: "/") : ""
            let ext = (fileName as NSString).pathExtension.lowercased()
            let parsed = MediaCatalogGrouper.parseReleaseMetadata(path: rawPath, fileExtension: ext)

            entries.append(
                TorrentFileEntry(
                    id: "rd-\(id)-\(fileIDNum)",
                    fileIndex: fileIDNum,
                    path: rawPath,
                    name: fileName,
                    folderPath: folderPath,
                    pathComponents: comps.isEmpty ? [fileName] : comps,
                    sizeBytes: max(0, size),
                    fileExtension: ext,
                    debridTorrentID: id,
                    debridFileID: "\(fileIDNum)",
                    directURL: directHosterLink,
                    parsed: parsed
                )
            )
        }

        let magnet = hash.map { TorrentBencodeParser.buildMagnetURI(hash: $0, displayName: title) }
        return buildManifestFromEntries(
            title: title,
            kind: .debridTransfer,
            hash: hash,
            magnetURI: magnet,
            rawData: rawTorrentData,
            entries: entries,
            provider: .realDebrid,
            debridTorrentID: id,
            statusText: rdStatusLabel(status)
        )
    }

    // MARK: - Appels privés AllDebrid

    private static func uploadAllDebridMagnet(magnet: String, apiKey: String) async throws -> (id: Int, name: String?) {
        let body = formEncoded([("magnets[]", magnet)])
        let data = try await request(
            url: "\(adBase)/v4.1/magnet/upload",
            method: "POST",
            body: body,
            headers: [
                "Authorization": "Bearer \(apiKey)",
                "Content-Type": "application/x-www-form-urlencoded"
            ]
        )
        let env = try parseJSONDictionary(data)
        try validateAllDebridEnvelope(env)
        let magnets = ((env["data"] as? [String: Any])?["magnets"] as? [[String: Any]]) ?? []
        guard let first = magnets.first else {
            throw TorrentToolError.debridAPIError("AllDebrid n'a renvoyé aucun identifiant magnet.")
        }
        if let errObj = first["error"] as? [String: Any],
           let errMsg = errObj["message"] as? String {
            throw TorrentToolError.debridAPIError(errMsg)
        }
        guard let id = (first["id"] as? NSNumber)?.intValue else {
            throw TorrentToolError.debridAPIError("AllDebrid n'a renvoyé aucun identifiant magnet.")
        }
        return (id, first["name"] as? String)
    }

    private static func uploadAllDebridTorrentFile(rawData: Data, apiKey: String) async throws -> (id: Int, name: String?) {
        let boundary = "Boundary-\(UUID().uuidString)"
        let body = multipartFormData(
            boundary: boundary,
            fields: [],
            fileField: (name: "files[]", fileName: "upload.torrent", mimeType: "application/x-bittorrent", data: rawData)
        )
        let data = try await request(
            url: "\(adBase)/v4/magnet/upload/file",
            method: "POST",
            body: body,
            headers: [
                "Authorization": "Bearer \(apiKey)",
                "Content-Type": "multipart/form-data; boundary=\(boundary)"
            ]
        )
        let env = try parseJSONDictionary(data)
        try validateAllDebridEnvelope(env)
        let files = ((env["data"] as? [String: Any])?["files"] as? [[String: Any]]) ?? []
        guard let first = files.first else {
            throw TorrentToolError.debridAPIError("AllDebrid n'a renvoyé aucun torrent téléversé.")
        }
        if let errObj = first["error"] as? [String: Any],
           let errMsg = errObj["message"] as? String {
            throw TorrentToolError.debridAPIError(errMsg)
        }
        guard let id = (first["id"] as? NSNumber)?.intValue else {
            throw TorrentToolError.debridAPIError("AllDebrid n'a renvoyé aucun torrent téléversé.")
        }
        return (id, first["name"] as? String)
    }

    private static func fetchAllDebridMagnetHash(id: Int, apiKey: String) async -> String? {
        guard let data = try? await request(
            url: "\(adBase)/v4.1/magnet/status?id=\(id)",
            headers: ["Authorization": "Bearer \(apiKey)"]
        ),
        let env = try? parseJSONDictionary(data) else {
            return nil
        }
        let magnetsRaw = (env["data"] as? [String: Any])?["magnets"]
        let item: [String: Any]?
        if let dict = magnetsRaw as? [String: Any] {
            item = dict
        } else if let arr = magnetsRaw as? [[String: Any]] {
            item = arr.first
        } else {
            item = nil
        }
        if let hash = (item?["hash"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !hash.isEmpty {
            return hash.lowercased()
        }
        return nil
    }

    private static func waitForAllDebridReady(id: Int, apiKey: String, maxWaitSeconds: Int) async throws {
        let attempts = max(1, maxWaitSeconds / 2)
        for _ in 0..<attempts {
            let data = try await request(
                url: "\(adBase)/v4.1/magnet/status?id=\(id)",
                headers: ["Authorization": "Bearer \(apiKey)"]
            )
            let env = try parseJSONDictionary(data)
            try validateAllDebridEnvelope(env)
            let magnetsRaw = (env["data"] as? [String: Any])?["magnets"]
            let item: [String: Any]?
            if let dict = magnetsRaw as? [String: Any] {
                item = dict
            } else if let arr = magnetsRaw as? [[String: Any]] {
                item = arr.first
            } else {
                item = nil
            }
            if let item {
                let code = (item["statusCode"] as? NSNumber)?.intValue ?? 0
                if code == 4 { return }
                if code >= 5 {
                    let msg = (item["status"] as? String) ?? "Erreur AllDebrid (\(code))"
                    throw TorrentToolError.debridAPIError(msg)
                }
            }
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
        throw TorrentToolError.fileNotCachedOrTimedOut("AllDebrid met encore ce torrent en cache. Patientez quelques instants.")
    }

    private static func fetchAllDebridMagnetFiles(id: Int, apiKey: String) async throws -> [TorrentFileEntry] {
        let body = formEncoded([("id[]", "\(id)")])
        let data = try await request(
            url: "\(adBase)/v4.1/magnet/files",
            method: "POST",
            body: body,
            headers: [
                "Authorization": "Bearer \(apiKey)",
                "Content-Type": "application/x-www-form-urlencoded"
            ]
        )
        let env = try parseJSONDictionary(data)
        try validateAllDebridEnvelope(env)
        let magnets = ((env["data"] as? [String: Any])?["magnets"] as? [[String: Any]]) ?? []
        if let errObj = magnets.first?["error"] as? [String: Any],
           let errMsg = errObj["message"] as? String {
            throw TorrentToolError.debridAPIError(errMsg)
        }
        let tree = (magnets.first?["files"] as? [[String: Any]]) ?? []

        var flat: [TorrentFileEntry] = []
        func walk(_ nodes: [[String: Any]], parent: String) {
            for node in nodes {
                let n = (node["n"] as? String) ?? ""
                let fullPath = parent.isEmpty ? n : "\(parent)/\(n)"
                if let subEntries = node["e"] as? [[String: Any]] {
                    walk(subEntries, parent: fullPath)
                } else {
                    let size = (node["s"] as? NSNumber)?.int64Value ?? 0
                    let link = node["l"] as? String
                    let idx = flat.count + 1
                    let comps = fullPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                    let fileName = comps.last ?? fullPath
                    let folderPath = comps.count > 1 ? comps.dropLast().joined(separator: "/") : ""
                    let ext = (fileName as NSString).pathExtension.lowercased()
                    let parsed = MediaCatalogGrouper.parseReleaseMetadata(path: fullPath, fileExtension: ext)
                    flat.append(
                        TorrentFileEntry(
                            id: "ad-\(id)-\(idx)",
                            fileIndex: idx,
                            path: fullPath,
                            name: fileName,
                            folderPath: folderPath,
                            pathComponents: comps.isEmpty ? [fileName] : comps,
                            sizeBytes: max(0, size),
                            fileExtension: ext,
                            debridTorrentID: "\(id)",
                            debridFileID: link,
                            directURL: nil,
                            parsed: parsed
                        )
                    )
                }
            }
        }
        walk(tree, parent: "")
        return flat
    }

    // MARK: - Appels privés TorBox

    private static func createTorBoxTorrent(magnet: String?, rawData: Data?, apiKey: String) async throws -> Int {
        let boundary = "Boundary-\(UUID().uuidString)"
        var fields: [(String, String)] = [("allow_zip", "false")]
        let filePart: (name: String, fileName: String, mimeType: String, data: Data)?
        if let rawData = rawData, !rawData.isEmpty {
            filePart = (name: "file", fileName: "upload.torrent", mimeType: "application/x-bittorrent", data: rawData)
        } else {
            filePart = nil
            if let magnet = magnet, !magnet.isEmpty {
                fields.append(("magnet", magnet))
            }
        }
        let body = multipartFormData(boundary: boundary, fields: fields, fileField: filePart)
        let data = try await request(
            url: "\(tbBase)/torrents/createtorrent",
            method: "POST",
            body: body,
            headers: [
                "Authorization": "Bearer \(apiKey)",
                "Content-Type": "multipart/form-data; boundary=\(boundary)"
            ]
        )
        let env = try parseJSONDictionary(data)
        try validateTorBoxEnvelope(env)
        let payload = env["data"] as? [String: Any]
        if let tid = (payload?["torrent_id"] as? NSNumber)?.intValue {
            return tid
        }
        if let hash = payload?["hash"] as? String, !hash.isEmpty {
            let listData = try await request(
                url: "\(tbBase)/torrents/mylist?bypass_cache=true",
                headers: ["Authorization": "Bearer \(apiKey)"]
            )
            let listEnv = try parseJSONDictionary(listData)
            if let rows = listEnv["data"] as? [[String: Any]],
               let found = rows.first(where: { (($0["hash"] as? String) ?? "").caseInsensitiveCompare(hash) == .orderedSame }),
               let existingID = (found["id"] as? NSNumber)?.intValue {
                return existingID
            }
        }
        if let _ = (payload?["queued_id"] as? NSNumber)?.intValue {
            throw TorrentToolError.fileNotCachedOrTimedOut("TorBox a placé ce torrent en file d'attente serveur. Réessayez dans quelques instants.")
        }
        throw TorrentToolError.debridAPIError("TorBox a mis ce torrent en file d'attente sans identifiant immédiat.")
    }

    private static func fetchTorBoxTorrentByID(id: String, apiKey: String) async throws -> [String: Any] {
        guard let url = appendingQueryItems(
            to: "\(tbBase)/torrents/mylist",
            items: [
                URLQueryItem(name: "id", value: id),
                URLQueryItem(name: "bypass_cache", value: "true")
            ]
        ) else {
            throw TorrentToolError.debridAPIError("URL TorBox invalide.")
        }
        let data = try await request(url: url.absoluteString, headers: ["Authorization": "Bearer \(apiKey)"])
        let env = try parseJSONDictionary(data)
        try validateTorBoxEnvelope(env)
        if let dict = env["data"] as? [String: Any] {
            return dict
        }
        if let arr = env["data"] as? [[String: Any]], let first = arr.first {
            return first
        }
        throw TorrentToolError.debridAPIError("Torrent TorBox introuvable.")
    }

    private static func buildTorBoxManifest(from item: [String: Any], fallbackTitle: String) -> TorrentSourceManifest {
        let tid = (item["id"] as? NSNumber)?.intValue ?? 0
        let title = (item["name"] as? String) ?? fallbackTitle
        let hash = item["hash"] as? String
        let status = (item["download_state"] as? String) ?? "Prêt"
        let tbFiles = (item["files"] as? [[String: Any]]) ?? []

        var entries: [TorrentFileEntry] = []
        for (offset, f) in tbFiles.enumerated() {
            let fid = (f["id"] as? NSNumber)?.intValue ?? offset
            let rawPath = ((f["name"] as? String) ?? (f["short_name"] as? String) ?? "fichier_\(fid)")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let size = (f["size"] as? NSNumber)?.int64Value ?? 0
            let comps = rawPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            let fileName = comps.last ?? rawPath
            let folderPath = comps.count > 1 ? comps.dropLast().joined(separator: "/") : ""
            let ext = (fileName as NSString).pathExtension.lowercased()
            let parsed = MediaCatalogGrouper.parseReleaseMetadata(path: rawPath, fileExtension: ext)

            entries.append(
                TorrentFileEntry(
                    id: "tb-\(tid)-\(fid)",
                    fileIndex: offset + 1,
                    path: rawPath,
                    name: fileName,
                    folderPath: folderPath,
                    pathComponents: comps.isEmpty ? [fileName] : comps,
                    sizeBytes: max(0, size),
                    fileExtension: ext,
                    debridTorrentID: "\(tid)",
                    debridFileID: "\(fid)",
                    directURL: nil,
                    parsed: parsed
                )
            )
        }

        let magnet = hash.map { TorrentBencodeParser.buildMagnetURI(hash: $0, displayName: title) }
        return buildManifestFromEntries(
            title: title,
            kind: .debridTransfer,
            hash: hash,
            magnetURI: magnet,
            rawData: nil,
            entries: entries,
            provider: .torbox,
            debridTorrentID: "\(tid)",
            statusText: status
        )
    }

    // MARK: - Appels privés Premiumize

    private static func inspectPremiumizeDirectDL(source: String, titleHint: String, apiKey: String) async throws -> TorrentSourceManifest {
        let body = formEncoded([("src", source), ("apikey", apiKey)])
        let data = try await request(
            url: "\(pmBase)/transfer/directdl",
            method: "POST",
            body: body,
            headers: ["Content-Type": "application/x-www-form-urlencoded"]
        )
        let obj = try parseJSONDictionary(data)
        try validatePremiumizeEnvelope(obj)
        let contents = (obj["content"] as? [[String: Any]]) ?? []
        var entries: [TorrentFileEntry] = []

        if contents.isEmpty,
           let directLocation = obj["location"] as? String,
           !directLocation.isEmpty {
            let fileName = (obj["filename"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = (fileName?.isEmpty == false ? fileName! : nil)
                ?? (URL(string: directLocation)?.lastPathComponent.removingPercentEncoding)
                ?? titleHint
            let ext = (resolvedName as NSString).pathExtension.lowercased()
            let size = (obj["filesize"] as? NSNumber)?.int64Value ?? 0
            let parsed = MediaCatalogGrouper.parseReleaseMetadata(path: resolvedName, fileExtension: ext)
            entries.append(
                TorrentFileEntry(
                    id: "pm-single-\(abs(directLocation.hashValue))",
                    fileIndex: 1,
                    path: resolvedName,
                    name: resolvedName,
                    folderPath: "",
                    pathComponents: [resolvedName],
                    sizeBytes: max(0, size),
                    fileExtension: ext,
                    debridTorrentID: nil,
                    debridFileID: nil,
                    directURL: directLocation,
                    parsed: parsed
                )
            )
        }

        for (offset, item) in contents.enumerated() {
            let rawPath = ((item["path"] as? String) ?? "fichier_\(offset + 1)")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let size = (item["size"] as? NSNumber)?.int64Value ?? 0
            let link = item["link"] as? String
            let comps = rawPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            let fileName = comps.last ?? rawPath
            let folderPath = comps.count > 1 ? comps.dropLast().joined(separator: "/") : ""
            let ext = (fileName as NSString).pathExtension.lowercased()
            let parsed = MediaCatalogGrouper.parseReleaseMetadata(path: rawPath, fileExtension: ext)

            entries.append(
                TorrentFileEntry(
                    id: "pm-\(offset + 1)-\(abs(rawPath.hashValue))",
                    fileIndex: offset + 1,
                    path: rawPath,
                    name: fileName,
                    folderPath: folderPath,
                    pathComponents: comps.isEmpty ? [fileName] : comps,
                    sizeBytes: max(0, size),
                    fileExtension: ext,
                    debridTorrentID: nil,
                    debridFileID: nil,
                    directURL: link,
                    parsed: parsed
                )
            )
        }

        return buildManifestFromEntries(
            title: titleHint,
            kind: .debridTransfer,
            hash: nil,
            magnetURI: source.lowercased().hasPrefix("magnet:") ? source : nil,
            rawData: nil,
            entries: entries,
            provider: .premiumize,
            debridTorrentID: nil,
            statusText: "Liens CDN directs prêts"
        )
    }

    private static func listPremiumizeFolderRecursive(
        folderID: String,
        prefix: String,
        apiKey: String
    ) async throws -> [TorrentFileEntry] {
        guard let url = appendingQueryItems(
            to: "\(pmBase)/folder/list",
            items: [
                URLQueryItem(name: "id", value: folderID),
                URLQueryItem(name: "apikey", value: apiKey)
            ]
        ) else { return [] }
        let data = try await request(url: url.absoluteString)
        let env = try parseJSONDictionary(data)
        try validatePremiumizeEnvelope(env)
        let content = (env["content"] as? [[String: Any]]) ?? []
        var result: [TorrentFileEntry] = []

        for item in content {
            let name = (item["name"] as? String) ?? ""
            let fullPath = prefix.isEmpty ? name : "\(prefix)/\(name)"
            let type = (item["type"] as? String) ?? ""
            if type == "folder", let subID = item["id"] as? String {
                let nested = try await listPremiumizeFolderRecursive(folderID: subID, prefix: fullPath, apiKey: apiKey)
                result.append(contentsOf: nested)
            } else if type == "file" {
                let size = (item["size"] as? NSNumber)?.int64Value ?? 0
                let link = item["link"] as? String
                let idx = result.count + 1
                let comps = fullPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                let folderPath = comps.count > 1 ? comps.dropLast().joined(separator: "/") : ""
                let ext = (name as NSString).pathExtension.lowercased()
                let parsed = MediaCatalogGrouper.parseReleaseMetadata(path: fullPath, fileExtension: ext)
                result.append(
                    TorrentFileEntry(
                        id: "pmf-\(item["id"] as? String ?? "\(idx)")",
                        fileIndex: idx,
                        path: fullPath,
                        name: name,
                        folderPath: folderPath,
                        pathComponents: comps,
                        sizeBytes: max(0, size),
                        fileExtension: ext,
                        debridTorrentID: folderID,
                        debridFileID: item["id"] as? String,
                        directURL: link,
                        parsed: parsed
                    )
                )
            }
        }
        return result
    }

    // MARK: - Helpers correspondance & construction manifeste

    private static func buildManifestFromEntries(
        title: String,
        kind: TorrentSourceKind,
        hash: String?,
        magnetURI: String?,
        rawData: Data?,
        entries: [TorrentFileEntry],
        provider: DebridProvider,
        debridTorrentID: String?,
        statusText: String?
    ) -> TorrentSourceManifest {
        let tree = TorrentBencodeParser.buildFolderTree(from: entries)
        let total = entries.reduce(0) { $0 + max(0, $1.sizeBytes) }
        return TorrentSourceManifest(
            id: UUID(),
            title: title,
            kind: kind,
            infoHash: hash,
            magnetURI: magnetURI,
            rawTorrentData: rawData,
            trackers: [],
            files: entries,
            rootFolders: tree.folders,
            rootFiles: tree.rootFiles,
            totalBytes: total,
            debridProvider: provider,
            debridTorrentID: debridTorrentID,
            debridStatus: statusText,
            createdAt: Date(),
            notes: "\(provider.displayName) · \(entries.count) fichier(s)"
        )
    }

    private static func scopedTorrentID(entry: TorrentFileEntry, manifest: TorrentSourceManifest?, provider: DebridProvider) -> String? {
        if let eid = entry.debridTorrentID, !eid.isEmpty,
           manifest?.debridProvider == nil || manifest?.debridProvider == provider {
            return eid
        }
        if manifest?.debridProvider == provider, let mid = manifest?.debridTorrentID, !mid.isEmpty {
            return mid
        }
        return nil
    }

    private static func matchRealDebridFileID(entry: TorrentFileEntry, in rdFiles: [[String: Any]]) -> String? {
        let targetName = entry.name.lowercased()
        let targetPath = entry.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        if !targetPath.isEmpty, let byExactPath = rdFiles.first(where: {
            let p = (($0["path"] as? String) ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            return p == targetPath
        }), let id = (byExactPath["id"] as? NSNumber)?.intValue {
            return "\(id)"
        }
        if let bySizeAndName = rdFiles.first(where: {
            let p = (($0["path"] as? String) ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            let leaf = (p as NSString).lastPathComponent
            let bytes = ($0["bytes"] as? NSNumber)?.int64Value ?? -1
            return leaf == targetName && entry.sizeBytes > 0 && bytes == entry.sizeBytes
        }), let id = (bySizeAndName["id"] as? NSNumber)?.intValue {
            return "\(id)"
        }
        if let byLeafName = rdFiles.first(where: {
            let p = (($0["path"] as? String) ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            return (p as NSString).lastPathComponent == targetName
        }), let id = (byLeafName["id"] as? NSNumber)?.intValue {
            return "\(id)"
        }
        return nil
    }

    private static func matchTorBoxFileID(entry: TorrentFileEntry, in tbFiles: [[String: Any]]) -> String? {
        let targetName = entry.name.lowercased()
        let targetPath = entry.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        if !targetPath.isEmpty, let byExactPath = tbFiles.first(where: {
            let name = (($0["name"] as? String) ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            return name == targetPath
        }), let id = (byExactPath["id"] as? NSNumber)?.intValue {
            return "\(id)"
        }
        if let bySizeAndName = tbFiles.first(where: {
            let name = (($0["name"] as? String) ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            let short = (($0["short_name"] as? String) ?? "").lowercased()
            let size = ($0["size"] as? NSNumber)?.int64Value ?? -1
            let nameMatches = short == targetName || (name as NSString).lastPathComponent == targetName
            return nameMatches && entry.sizeBytes > 0 && size == entry.sizeBytes
        }), let id = (bySizeAndName["id"] as? NSNumber)?.intValue {
            return "\(id)"
        }
        if let byLeaf = tbFiles.first(where: {
            let name = (($0["name"] as? String) ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            let short = (($0["short_name"] as? String) ?? "").lowercased()
            return short == targetName || (name as NSString).lastPathComponent == targetName
        }), let id = (byLeaf["id"] as? NSNumber)?.intValue {
            return "\(id)"
        }
        return nil
    }

    private static func matchEntryByPathOrName(target: TorrentFileEntry, candidates: [TorrentFileEntry]) -> TorrentFileEntry? {
        if let exactPath = candidates.first(where: { $0.path.caseInsensitiveCompare(target.path) == .orderedSame }) {
            return exactPath
        }
        if let nameAndSize = candidates.first(where: {
            $0.name.caseInsensitiveCompare(target.name) == .orderedSame
                && target.sizeBytes > 0
                && $0.sizeBytes == target.sizeBytes
        }) {
            return nameAndSize
        }
        if let exactName = candidates.first(where: { $0.name.caseInsensitiveCompare(target.name) == .orderedSame }) {
            return exactName
        }
        if candidates.count == 1 {
            return candidates.first
        }
        return nil
    }

    private static func isKnownHosterDomain(_ urlString: String) -> Bool {
        let lower = urlString.lowercased()
        let hosterPatterns = [
            "1fichier.com", "rapidgator.net", "rg.to", "nitroflare", "uploaded.",
            "mega.nz", "mediafire.com", "turbobit", "ddownload", "katfile",
            "send.cm", "pixeldrain.com/u/", "real-debrid.com/d/", "alldebrid.com/f/",
            "gofile.io", "buzzheavier.com", "vikingfile.com", "krakenfiles.com",
            "modsfire.com", "workupload.com", "uploadhaven.com", "usersdrive.com",
            "terabox", "hxfile.co", "uploady.io", "filerice.com", "smash.com",
            "bunkr", "qiwi.gg", "uptobox", "dailyuploads"
        ]
        return hosterPatterns.contains(where: { lower.contains($0) })
    }

    private static func isLikelyDirectDownloadURL(_ urlString: String, provider: DebridProvider) -> Bool {
        let lower = urlString.lowercased()
        if isKnownHosterDomain(urlString) {
            return false
        }
        if provider == .allDebrid && lower.contains("alldebrid.com") {
            return false
        }
        if !looksLikeDirectBinaryFileURL(urlString) {
            return false
        }
        return true
    }

    private static func looksLikeDirectBinaryFileURL(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString) else { return false }
        let ext = url.pathExtension.lowercased()
        let directExts: Set<String> = [
            "mkv", "mp4", "m4v", "mov", "avi", "webm", "ts", "iso",
            "nsp", "xci", "cia", "3ds", "zip", "rar", "7z", "tar", "gz", "bin", "dmg", "pkg"
        ]
        return directExts.contains(ext)
    }

    private static func rdStatusLabel(_ status: String) -> String {
        switch status {
        case "downloaded": return "Prêt"
        case "waiting_files_selection": return "En attente de sélection"
        case "magnet_conversion": return "Conversion magnet"
        case "downloading": return "Téléchargement serveur"
        case "queued": return "En file d'attente"
        case "compressing": return "Compression"
        case "uploading": return "Envoi CDN"
        case "dead": return "Sans source"
        default: return status.capitalized
        }
    }

    // MARK: - Réseau & Validation HTTP

    private static func request(
        url: String,
        method: String = "GET",
        body: Data? = nil,
        headers: [String: String] = [:]
    ) async throws -> Data {
        guard let targetURL = URL(string: url) else {
            throw TorrentToolError.networkFailure("URL invalide : \(url)")
        }
        var req = URLRequest(url: targetURL)
        req.httpMethod = method
        req.timeoutInterval = 25
        req.httpBody = body
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw TorrentToolError.networkFailure("Réponse serveur invalide.")
        }
        if http.statusCode >= 400 {
            let apiMsg: String
            if let dict = try? parseJSONDictionary(data) {
                apiMsg = (dict["error"] as? String)
                    ?? (dict["detail"] as? String)
                    ?? (dict["message"] as? String)
                    ?? ((dict["error"] as? [String: Any])?["message"] as? String)
                    ?? "HTTP \(http.statusCode)"
            } else {
                apiMsg = "HTTP \(http.statusCode)"
            }
            throw TorrentToolError.debridAPIError(apiMsg)
        }
        return data
    }

    private static func parseJSONDictionary(_ data: Data) throws -> [String: Any] {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TorrentToolError.debridAPIError("Réponse JSON inattendue du débrideur.")
        }
        return obj
    }

    private static func validateAllDebridEnvelope(_ obj: [String: Any]) throws {
        if let status = obj["status"] as? String, status != "success" {
            let err = (obj["error"] as? [String: Any])?["message"] as? String ?? "Erreur AllDebrid"
            throw TorrentToolError.debridAPIError(err)
        }
    }

    private static func validateTorBoxEnvelope(_ obj: [String: Any]) throws {
        if let success = obj["success"] as? Bool, !success {
            let detail = (obj["detail"] as? String) ?? (obj["error"] as? String) ?? "Erreur TorBox"
            throw TorrentToolError.debridAPIError(detail)
        }
    }

    private static func validatePremiumizeEnvelope(_ obj: [String: Any]) throws {
        if let status = obj["status"] as? String, status == "error" {
            let msg = (obj["message"] as? String) ?? "Erreur Premiumize"
            throw TorrentToolError.debridAPIError(msg)
        }
    }

    private static func cleanCustomBase(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private static func appendingQueryItems(to base: String, items: [URLQueryItem]) -> URL? {
        guard var comp = URLComponents(string: base) else { return nil }
        var existing = comp.queryItems ?? []
        existing.append(contentsOf: items)
        comp.queryItems = existing
        return comp.url
    }

    private static func formEncoded(_ pairs: [(String, String)]) -> Data {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=/?:;#@!$'()*[],")
        let encoded = pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    private static func multipartFormData(
        boundary: String,
        fields: [(String, String)],
        fileField: (name: String, fileName: String, mimeType: String, data: Data)?
    ) -> Data {
        var data = Data()
        for (k, v) in fields {
            data.append(Data("--\(boundary)\r\n".utf8))
            data.append(Data("Content-Disposition: form-data; name=\"\(k)\"\r\n\r\n".utf8))
            data.append(Data("\(v)\r\n".utf8))
        }
        if let f = fileField {
            data.append(Data("--\(boundary)\r\n".utf8))
            data.append(Data("Content-Disposition: form-data; name=\"\(f.name)\"; filename=\"\(f.fileName)\"\r\n".utf8))
            data.append(Data("Content-Type: \(f.mimeType)\r\n\r\n".utf8))
            data.append(f.data)
            data.append(Data("\r\n".utf8))
        }
        data.append(Data("--\(boundary)--\r\n".utf8))
        return data
    }
}

// MARK: - Téléchargeur HTTP/HTTPS vers Documents/OUT avec progression et vitesse en direct

final class SingleFileDownloadRunner: NSObject, URLSessionDownloadDelegate {
    private struct ActiveJob {
        let taskID: UUID
        let downloadTask: URLSessionDownloadTask
        let destinationDirectory: URL
        let suggestedFileName: String
        var startTime: Date
        var lastSampleTime: Date
        var lastSampleBytes: Int64
        var lastEmitTime: Date
        var smoothedSpeed: Double
        var bgTaskID: UIBackgroundTaskIdentifier
        var continuation: CheckedContinuation<URL, Error>
    }

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 3_600
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private let lock = NSLock()
    private var jobsBySessionTaskID: [Int: ActiveJob] = [:]
    private var sessionTaskIDByJobID: [UUID: Int] = [:]
    private var progressHandler: ((UUID, Int64, Int64, Double) -> Void)?

    func configureProgressHandler(_ handler: @escaping (UUID, Int64, Int64, Double) -> Void) {
        lock.lock()
        progressHandler = handler
        lock.unlock()
    }

    func download(
        jobID: UUID,
        from url: URL,
        destinationDirectory: URL,
        fileName: String
    ) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                var req = URLRequest(url: url)
                req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
                let task = session.downloadTask(with: req)
                let now = Date()
                let bgID = UIApplication.shared.beginBackgroundTask(withName: "OUTDownload-\(jobID.uuidString)") { [weak self] in
                    self?.cancel(jobID: jobID)
                }
                let job = ActiveJob(
                    taskID: jobID,
                    downloadTask: task,
                    destinationDirectory: destinationDirectory,
                    suggestedFileName: fileName,
                    startTime: now,
                    lastSampleTime: now,
                    lastSampleBytes: 0,
                    lastEmitTime: .distantPast,
                    smoothedSpeed: 0,
                    bgTaskID: bgID,
                    continuation: continuation
                )
                lock.lock()
                jobsBySessionTaskID[task.taskIdentifier] = job
                sessionTaskIDByJobID[jobID] = task.taskIdentifier
                lock.unlock()
                if Task.isCancelled {
                    cancel(jobID: jobID)
                } else {
                    task.resume()
                }
            }
        } onCancel: {
            cancel(jobID: jobID)
        }
    }

    func cancel(jobID: UUID) {
        lock.lock()
        let sID = sessionTaskIDByJobID[jobID]
        let task = sID.flatMap { jobsBySessionTaskID[$0]?.downloadTask }
        lock.unlock()
        task?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date()
        var shouldEmit = false
        var emitSpeed: Double = 0
        var handler: ((UUID, Int64, Int64, Double) -> Void)?
        var jobID: UUID?

        lock.lock()
        if var job = jobsBySessionTaskID[downloadTask.taskIdentifier] {
            let sampleDt = now.timeIntervalSince(job.lastSampleTime)
            if sampleDt >= 0.30 {
                let delta = max(0, totalBytesWritten - job.lastSampleBytes)
                let inst = Double(delta) / sampleDt
                job.smoothedSpeed = job.smoothedSpeed <= 0 ? inst : (job.smoothedSpeed * 0.65 + inst * 0.35)
                job.lastSampleTime = now
                job.lastSampleBytes = totalBytesWritten
            }
            if now.timeIntervalSince(job.lastEmitTime) >= 0.30 || totalBytesWritten == totalBytesExpectedToWrite {
                job.lastEmitTime = now
                shouldEmit = true
                emitSpeed = job.smoothedSpeed > 0
                    ? job.smoothedSpeed
                    : Double(totalBytesWritten) / max(0.25, now.timeIntervalSince(job.startTime))
                handler = progressHandler
                jobID = job.taskID
            }
            jobsBySessionTaskID[downloadTask.taskIdentifier] = job
        }
        lock.unlock()

        if shouldEmit, let handler, let jobID {
            handler(jobID, totalBytesWritten, max(0, totalBytesExpectedToWrite), max(0, emitSpeed))
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        lock.lock()
        guard let job = jobsBySessionTaskID.removeValue(forKey: downloadTask.taskIdentifier) else {
            lock.unlock()
            return
        }
        sessionTaskIDByJobID.removeValue(forKey: job.taskID)
        lock.unlock()
        defer { endBackgroundTaskIfNeeded(job.bgTaskID) }

        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode >= 400 {
            let preview = (try? Data(contentsOf: location)).flatMap {
                String(data: $0.prefix(180), encoding: .utf8)
            } ?? ""
            job.continuation.resume(
                throwing: TorrentToolError.networkFailure("Le serveur a renvoyé HTTP \(http.statusCode)\(preview.isEmpty ? "" : " : \(preview)")")
            )
            return
        }

        do {
            let chosenRawName: String
            let suggestedHasExt = !(job.suggestedFileName as NSString).pathExtension.isEmpty
            if !job.suggestedFileName.isEmpty && suggestedHasExt {
                chosenRawName = job.suggestedFileName
            } else if let respName = downloadTask.response?.suggestedFilename, !respName.isEmpty {
                chosenRawName = respName
            } else if !job.suggestedFileName.isEmpty {
                chosenRawName = job.suggestedFileName
            } else {
                chosenRawName = "telechargement.bin"
            }

            let safeName = sanitizeFileName(chosenRawName)
            let destURL = uniqueDestinationURL(in: job.destinationDirectory, fileName: safeName)
            try FileManager.default.createDirectory(at: job.destinationDirectory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.moveItem(at: location, to: destURL)
            job.continuation.resume(returning: destURL)
        } catch {
            job.continuation.resume(throwing: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        lock.lock()
        guard let job = jobsBySessionTaskID.removeValue(forKey: task.taskIdentifier) else {
            lock.unlock()
            return
        }
        sessionTaskIDByJobID.removeValue(forKey: job.taskID)
        lock.unlock()
        defer { endBackgroundTaskIfNeeded(job.bgTaskID) }

        if let error = error {
            job.continuation.resume(throwing: error)
        } else {
            job.continuation.resume(throwing: TorrentToolError.networkFailure("Téléchargement interrompu sans données."))
        }
    }

    private func endBackgroundTaskIfNeeded(_ id: UIBackgroundTaskIdentifier) {
        guard id != .invalid else { return }
        DispatchQueue.main.async {
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    private func sanitizeFileName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "fichier.bin" : cleaned
    }

    private func uniqueDestinationURL(in directory: URL, fileName: String) -> URL {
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
}
