import Foundation

/// Enrichissement visuel style Apple TV / Arcade avec filtrage strict des logos et jaquettes officielles (sans captures gameplay).
actor MediaMetadataService {
    static let shared = MediaMetadataService()

    private var memoryCache: [String: MediaRichMetadata] = [:]
    private var didLoadDiskCache = false

    private var cacheFileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("OUTTorrentMetadataCacheV2.json")
    }

    // MARK: - Enrichissement d'un média

    func fetchMetadata(
        for group: CatalogMediaGroup,
        config: MediaMetadataAPIConfig
    ) async -> MediaRichMetadata? {
        await loadDiskCacheIfNeeded()

        let cacheKey = "\(group.category.rawValue)|\(group.displayTitle.lowercased())|\(group.year ?? "")|\(config.onlyOfficialGameLogosAndCovers)"
        if let cached = memoryCache[cacheKey] {
            return cached
        }

        let tmdbKey = TorrentKeychainStore.load(slot: .mediaTMDB).trimmingCharacters(in: .whitespacesAndNewlines)
        let rawgKey = TorrentKeychainStore.load(slot: .mediaRAWG).trimmingCharacters(in: .whitespacesAndNewlines)
        let sgdbKey = TorrentKeychainStore.load(slot: .mediaSteamGridDB).trimmingCharacters(in: .whitespacesAndNewlines)
        let omdbKey = TorrentKeychainStore.load(slot: .mediaOMDb).trimmingCharacters(in: .whitespacesAndNewlines)
        let customKey = TorrentKeychainStore.load(slot: .mediaCustom).trimmingCharacters(in: .whitespacesAndNewlines)

        var resolved: MediaRichMetadata?

        // 1. API personnalisée prioritaire si configurée
        let cleanCustomURL = config.customCatalogURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanCustomURL.isEmpty {
            resolved = try? await searchCustomAPI(
                query: group.displayTitle,
                year: group.year,
                category: group.category,
                baseURLTemplate: cleanCustomURL,
                apiKey: customKey
            )
        }

        // 2. Jeux vidéo : uniquement vrais logos et jaquettes officielles (SteamGridDB -> Wikidata P154 -> Steam Logo/Box -> Nintendo -> Wikipedia filtrée)
        if resolved == nil && group.category == .game {
            if !sgdbKey.isEmpty {
                resolved = try? await searchSteamGridDB(query: group.displayTitle, apiKey: sgdbKey)
            }

            if resolved == nil && config.useFreePublicFallback {
                // a) Logo officiel PNG sur Wikidata (P154) si disponible
                resolved = try? await searchWikidataOfficialLogo(query: group.displayTitle)

                // b) Logo PNG officiel Steam ou jaquette 600x900 (jamais de screenshot gameplay)
                if resolved == nil {
                    resolved = try? await searchSteamOfficialArtwork(query: group.displayTitle, preferLogo: true)
                }

                // c) Catalogue officiel Nintendo Europe (packshots / logos sans gameplay)
                if resolved == nil {
                    resolved = try? await searchNintendoEuropeCatalog(query: group.displayTitle)
                }

                // d) Wikipédia FR/EN uniquement si l'image est un logo ou une jaquette (rejette gameplay/cosplay)
                if resolved == nil {
                    resolved = try? await searchWikipediaFiltered(
                        query: "\(group.displayTitle) jeu vidéo",
                        fallbackQuery: group.displayTitle,
                        lang: "fr",
                        sourceLabel: "Wikipédia FR",
                        strictLogoOrCoverOnly: config.onlyOfficialGameLogosAndCovers
                    )
                }
            }

            // RAWG : récupère les infos/notes, mais n'utilise l'image que si l'utilisateur autorise les fonds/gameplay
            if !rawgKey.isEmpty {
                if let rawgMeta = try? await searchRAWG(
                    query: group.displayTitle,
                    apiKey: rawgKey,
                    allowBackgroundScreenshot: !config.onlyOfficialGameLogosAndCovers && resolved?.posterURL == nil
                ) {
                    if let existing = resolved {
                        resolved = MediaRichMetadata(
                            title: existing.title,
                            originalTitle: existing.originalTitle,
                            overview: existing.overview ?? rawgMeta.overview,
                            posterURL: existing.posterURL,
                            backdropURL: existing.backdropURL,
                            releaseYear: existing.releaseYear ?? rawgMeta.releaseYear,
                            rating: existing.rating ?? rawgMeta.rating,
                            genres: existing.genres.isEmpty ? rawgMeta.genres : existing.genres,
                            creatorOrStudio: existing.creatorOrStudio,
                            sourceLabel: existing.sourceLabel,
                            isLogoArtwork: existing.isLogoArtwork,
                            fetchedAt: Date()
                        )
                    } else if rawgMeta.posterURL != nil || !config.onlyOfficialGameLogosAndCovers {
                        resolved = rawgMeta
                    } else {
                        // Garde les infos texte/note RAWG sans aucune image gameplay
                        resolved = rawgMeta
                    }
                }
            }
        }

        // 3. Films / Séries -> TMDB, puis OMDb, puis Apple iTunes / Wikipédia FR
        if resolved == nil && (group.category == .movie || group.category == .series || group.category == .other) {
            if !tmdbKey.isEmpty {
                resolved = try? await searchTMDB(
                    query: group.displayTitle,
                    year: group.year,
                    category: group.category,
                    language: config.tmdbLanguage.isEmpty ? "fr-FR" : config.tmdbLanguage,
                    apiKey: tmdbKey
                )
            }
            if resolved == nil && !omdbKey.isEmpty {
                resolved = try? await searchOMDb(query: group.displayTitle, year: group.year, apiKey: omdbKey)
            }
            if resolved == nil && config.useFreePublicFallback {
                if group.category == .movie || group.category == .series {
                    resolved = try? await searchAppleITunes(query: group.displayTitle, category: group.category)
                }
                if resolved == nil {
                    resolved = try? await searchWikipediaFiltered(
                        query: group.displayTitle,
                        fallbackQuery: group.displayTitle,
                        lang: "fr",
                        sourceLabel: "Wikipédia FR",
                        strictLogoOrCoverOnly: false
                    )
                }
            }
        }

        if let resolved = resolved {
            memoryCache[cacheKey] = resolved
            persistDiskCache()
        }
        return resolved
    }

    func clearCache() {
        memoryCache.removeAll()
        if let url = cacheFileURL {
            try? FileManager.default.removeItem(at: url)
        }
        if let legacy = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("OUTTorrentMetadataCache.json") {
            try? FileManager.default.removeItem(at: legacy)
        }
    }

    // MARK: - Tests de connexion des clés API

    func testTMDB(apiKey: String) async throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw TorrentToolError.networkFailure("Clé TMDB vide.") }
        let res = try await searchTMDB(query: "Inception", year: "2010", category: .movie, language: "fr-FR", apiKey: key)
        if let res = res {
            return "TMDB connecté (\(res.title))"
        }
        throw TorrentToolError.networkFailure("Clé TMDB refusée ou aucun résultat.")
    }

    func testSteamGridDB(apiKey: String) async throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw TorrentToolError.networkFailure("Clé SteamGridDB vide.") }
        if let res = try await searchSteamGridDB(query: "Mario Kart 8", apiKey: key) {
            return "SteamGridDB connecté (\(res.title))"
        }
        throw TorrentToolError.networkFailure("Clé SteamGridDB refusée ou aucun résultat.")
    }

    func testRAWG(apiKey: String) async throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw TorrentToolError.networkFailure("Clé RAWG vide.") }
        if let res = try await searchRAWG(query: "Mario Kart", apiKey: key, allowBackgroundScreenshot: false) {
            return "RAWG connecté (\(res.title))"
        }
        throw TorrentToolError.networkFailure("Clé RAWG refusée ou aucun résultat.")
    }

    // MARK: - SteamGridDB (Logos officiels & Grids verticaux sans gameplay)

    private func searchSteamGridDB(query: String, apiKey: String) async throws -> MediaRichMetadata? {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let searchURL = URL(string: "https://www.steamgriddb.com/api/v2/search/autocomplete/\(encoded)") else {
            return nil
        }

        var req = URLRequest(url: searchURL)
        req.timeoutInterval = 10
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let matches = json["data"] as? [[String: Any]],
              let best = matches.first(where: {
                  titlesMatchStrongly(query: query, candidate: ($0["name"] as? String) ?? "")
              }) ?? matches.first,
              let gameID = (best["id"] as? NSNumber)?.intValue else {
            return nil
        }

        let title = (best["name"] as? String) ?? query

        // Cherche d'abord un vrai Logo officiel (PNG)
        if let logoURL = await fetchSteamGridDBAssetURL(
            endpoint: "https://www.steamgriddb.com/api/v2/logos/game/\(gameID)?types=static",
            apiKey: apiKey
        ) {
            return MediaRichMetadata(
                title: title,
                originalTitle: nil,
                overview: nil,
                posterURL: logoURL,
                backdropURL: logoURL,
                releaseYear: nil,
                rating: nil,
                genres: [],
                creatorOrStudio: nil,
                sourceLabel: "SteamGridDB Logo",
                isLogoArtwork: true,
                fetchedAt: Date()
            )
        }

        // Sinon jaquette verticale officielle 600x900
        if let gridURL = await fetchSteamGridDBAssetURL(
            endpoint: "https://www.steamgriddb.com/api/v2/grids/game/\(gameID)?dimensions=600x900,660x930&types=static",
            apiKey: apiKey
        ) {
            return MediaRichMetadata(
                title: title,
                originalTitle: nil,
                overview: nil,
                posterURL: gridURL,
                backdropURL: gridURL,
                releaseYear: nil,
                rating: nil,
                genres: [],
                creatorOrStudio: nil,
                sourceLabel: "SteamGridDB Jaquette",
                isLogoArtwork: false,
                fetchedAt: Date()
            )
        }

        return nil
    }

    private func fetchSteamGridDBAssetURL(endpoint: String, apiKey: String) async -> String? {
        guard let url = URL(string: endpoint) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let assets = json["data"] as? [[String: Any]] else {
            return nil
        }

        for item in assets {
            if let mime = (item["mime"] as? String)?.lowercased(),
               mime.contains("png") || mime.contains("jpeg") || mime.contains("webp"),
               let assetURL = item["url"] as? String {
                return assetURL
            }
            if let assetURL = item["url"] as? String, !assetURL.lowercased().hasSuffix(".webp.animated") {
                return assetURL
            }
        }
        return nil
    }

    // MARK: - Wikidata P154 (Logo officiel PNG/JPG uniquement)

    private func searchWikidataOfficialLogo(query: String) async throws -> MediaRichMetadata? {
        guard var comp = URLComponents(string: "https://www.wikidata.org/w/api.php") else { return nil }
        comp.queryItems = [
            URLQueryItem(name: "action", value: "wbsearchentities"),
            URLQueryItem(name: "search", value: query),
            URLQueryItem(name: "language", value: "fr"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "limit", value: "4")
        ]
        guard let url = comp.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("OUT-iOS/1.0 (https://github.com/vms9zfj4c7-alt/OUT)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["search"] as? [[String: Any]] else {
            return nil
        }

        // Privilégie les entités de jeux vidéo correspondant au titre exact
        let best = results.first { item in
            let label = (item["label"] as? String) ?? ""
            let desc = ((item["description"] as? String) ?? "").lowercased()
            let isGameDesc = desc.contains("jeu") || desc.contains("game") || desc.contains("nintendo") || desc.contains("série") || desc.contains("series")
            return isGameDesc && titlesMatchStrongly(query: query, candidate: label)
        } ?? results.first { item in
            titlesMatchStrongly(query: query, candidate: (item["label"] as? String) ?? "")
        }

        guard let chosen = best, let qid = chosen["id"] as? String else { return nil }

        guard var claimsComp = URLComponents(string: "https://www.wikidata.org/w/api.php") else { return nil }
        claimsComp.queryItems = [
            URLQueryItem(name: "action", value: "wbgetclaims"),
            URLQueryItem(name: "entity", value: qid),
            URLQueryItem(name: "property", value: "P154"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let claimsURL = claimsComp.url else { return nil }
        var cReq = URLRequest(url: claimsURL)
        cReq.timeoutInterval = 8
        cReq.setValue("OUT-iOS/1.0 (https://github.com/vms9zfj4c7-alt/OUT)", forHTTPHeaderField: "User-Agent")

        let (cData, cResp) = try await URLSession.shared.data(for: cReq)
        guard let cHttp = cResp as? HTTPURLResponse, (200...299).contains(cHttp.statusCode),
              let cJSON = try JSONSerialization.jsonObject(with: cData) as? [String: Any],
              let claims = cJSON["claims"] as? [String: Any],
              let p154 = claims["P154"] as? [[String: Any]] else {
            return nil
        }

        for entry in p154 {
            if let fileName = (((entry["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"] as? String) {
                let lower = fileName.lowercased()
                // AsyncImage ne rend pas directement les .svg : on accepte uniquement PNG/JPG/WebP
                guard lower.hasSuffix(".png") || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") || lower.hasSuffix(".webp") else {
                    continue
                }
                let encodedFile = fileName
                    .replacingOccurrences(of: " ", with: "_")
                    .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileName
                let imageURL = "https://commons.wikimedia.org/wiki/Special:FilePath/\(encodedFile)?width=500"
                return MediaRichMetadata(
                    title: (chosen["label"] as? String) ?? query,
                    originalTitle: nil,
                    overview: chosen["description"] as? String,
                    posterURL: imageURL,
                    backdropURL: imageURL,
                    releaseYear: nil,
                    rating: nil,
                    genres: [],
                    creatorOrStudio: nil,
                    sourceLabel: "Logo Officiel",
                    isLogoArtwork: true,
                    fetchedAt: Date()
                )
            }
        }
        return nil
    }

    // MARK: - Steam Store Officiel (Logo PNG ou Jaquette 600x900, sans gameplay)

    private func searchSteamOfficialArtwork(query: String, preferLogo: Bool) async throws -> MediaRichMetadata? {
        guard var comp = URLComponents(string: "https://store.steampowered.com/api/storesearch/") else { return nil }
        comp.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "l", value: "french"),
            URLQueryItem(name: "cc", value: "FR")
        ]
        guard let url = comp.url else { return nil }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]],
              let match = items.first(where: { titlesMatchStrongly(query: query, candidate: ($0["name"] as? String) ?? "") }),
              let appID = (match["id"] as? NSNumber)?.intValue else {
            return nil
        }

        let name = (match["name"] as? String) ?? query
        let logoURL = "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(appID)/logo.png"
        let boxURL = "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(appID)/library_600x900_2x.jpg"

        if preferLogo, await remoteImageExists(urlString: logoURL) {
            return MediaRichMetadata(
                title: name,
                originalTitle: nil,
                overview: nil,
                posterURL: logoURL,
                backdropURL: boxURL,
                releaseYear: nil,
                rating: nil,
                genres: [],
                creatorOrStudio: nil,
                sourceLabel: "Steam Logo",
                isLogoArtwork: true,
                fetchedAt: Date()
            )
        }

        if await remoteImageExists(urlString: boxURL) {
            return MediaRichMetadata(
                title: name,
                originalTitle: nil,
                overview: nil,
                posterURL: boxURL,
                backdropURL: boxURL,
                releaseYear: nil,
                rating: nil,
                genres: [],
                creatorOrStudio: nil,
                sourceLabel: "Steam Jaquette",
                isLogoArtwork: false,
                fetchedAt: Date()
            )
        }

        return nil
    }

    // MARK: - Nintendo Europe Officiel (Jaquettes / Logos 3DS, Switch, DS, Wii, GBA sans gameplay)

    private func searchNintendoEuropeCatalog(query: String) async throws -> MediaRichMetadata? {
        guard var comp = URLComponents(string: "https://searching.nintendo-europe.com/fr/select") else { return nil }
        comp.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "fq", value: "type:GAME"),
            URLQueryItem(name: "rows", value: "4"),
            URLQueryItem(name: "wt", value: "json")
        ]
        guard let url = comp.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("OUT-iOS/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let respObj = json["response"] as? [String: Any],
              let docs = respObj["docs"] as? [[String: Any]],
              let best = docs.first(where: { titlesMatchStrongly(query: query, candidate: ($0["title"] as? String) ?? "") }) else {
            return nil
        }

        let title = (best["title"] as? String) ?? query
        func normalizeNintendoURL(_ raw: String?) -> String? {
            guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            if s.hasPrefix("//") {
                s = "https:" + s
            } else if s.hasPrefix("http://") {
                s = "https://" + s.dropFirst("http://".count)
            }
            return s
        }
        let squareCover = normalizeNintendoURL(best["image_url_sq_s"] as? String)
        let packshot = normalizeNintendoURL(best["image_url"] as? String)
        let artwork = squareCover ?? packshot
        guard let validArtwork = artwork, !validArtwork.isEmpty else { return nil }

        let excerpt = best["excerpt"] as? String
        let dateStr = best["pretty_date_s"] as? String
        let year = dateStr.flatMap { str in
            str.split(separator: "/").last.map { String($0.prefix(4)) }
        }
        let genres = (best["game_categories_txt"] as? [String]) ?? []

        return MediaRichMetadata(
            title: title,
            originalTitle: nil,
            overview: excerpt,
            posterURL: validArtwork,
            backdropURL: packshot ?? validArtwork,
            releaseYear: year,
            rating: nil,
            genres: Array(genres.prefix(3)),
            creatorOrStudio: nil,
            sourceLabel: "Nintendo Officiel",
            isLogoArtwork: false,
            fetchedAt: Date()
        )
    }

    // MARK: - TMDB (Films & Séries)

    private func searchTMDB(
        query: String,
        year: String?,
        category: MediaCategory,
        language: String,
        apiKey: String
    ) async throws -> MediaRichMetadata? {
        let endpointPath: String
        switch category {
        case .movie: endpointPath = "https://api.themoviedb.org/3/search/movie"
        case .series: endpointPath = "https://api.themoviedb.org/3/search/tv"
        default: endpointPath = "https://api.themoviedb.org/3/search/multi"
        }

        let isBearerJWT = apiKey.hasPrefix("eyJ")
        var items = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "language", value: language),
            URLQueryItem(name: "include_adult", value: "false")
        ]
        if let year = year, !year.isEmpty {
            items.append(URLQueryItem(name: category == .series ? "first_air_date_year" : "year", value: year))
        }
        if !isBearerJWT {
            items.append(URLQueryItem(name: "api_key", value: apiKey))
        }

        guard var comp = URLComponents(string: endpointPath) else { return nil }
        comp.queryItems = items
        guard let url = comp.url else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        if isBearerJWT {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]],
              let first = results.first(where: { ($0["poster_path"] as? String) != nil }) ?? results.first else {
            return nil
        }

        let title = (first["title"] as? String) ?? (first["name"] as? String) ?? query
        let original = (first["original_title"] as? String) ?? (first["original_name"] as? String)
        let overview = first["overview"] as? String
        let posterPath = first["poster_path"] as? String
        let backdropPath = first["backdrop_path"] as? String
        let dateStr = (first["release_date"] as? String) ?? (first["first_air_date"] as? String)
        let releaseYear = dateStr.map { String($0.prefix(4)) }
        let vote = (first["vote_average"] as? NSNumber)?.doubleValue

        return MediaRichMetadata(
            title: title,
            originalTitle: original,
            overview: overview?.isEmpty == true ? nil : overview,
            posterURL: posterPath.map { "https://image.tmdb.org/t/p/w500\($0)" },
            backdropURL: backdropPath.map { "https://image.tmdb.org/t/p/w1280\($0)" },
            releaseYear: releaseYear,
            rating: vote.flatMap { $0 > 0 ? $0 : nil },
            genres: [],
            creatorOrStudio: nil,
            sourceLabel: "TMDB",
            isLogoArtwork: false,
            fetchedAt: Date()
        )
    }

    // MARK: - RAWG (Métadonnées jeux vidéo — image gameplay désactivée par défaut)

    private func searchRAWG(
        query: String,
        apiKey: String,
        allowBackgroundScreenshot: Bool
    ) async throws -> MediaRichMetadata? {
        guard var comp = URLComponents(string: "https://api.rawg.io/api/games") else { return nil }
        comp.queryItems = [
            URLQueryItem(name: "key", value: apiKey),
            URLQueryItem(name: "search", value: query),
            URLQueryItem(name: "page_size", value: "3")
        ]
        guard let url = comp.url else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("OUT-iOS/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]],
              let first = results.first else {
            return nil
        }

        let name = (first["name"] as? String) ?? query
        let bg = allowBackgroundScreenshot ? (first["background_image"] as? String) : nil
        let released = first["released"] as? String
        let year = released.map { String($0.prefix(4)) }
        let rawRating5 = (first["rating"] as? NSNumber)?.doubleValue
        let metacritic = (first["metacritic"] as? NSNumber)?.doubleValue
        let unifiedRating10: Double?
        if let mc = metacritic, mc > 0 {
            unifiedRating10 = mc / 10.0
        } else if let r5 = rawRating5, r5 > 0 {
            unifiedRating10 = r5 * 2.0
        } else {
            unifiedRating10 = nil
        }

        let genreObjs = (first["genres"] as? [[String: Any]]) ?? []
        let genres = genreObjs.compactMap { $0["name"] as? String }.prefix(3).map { $0 }

        let platObjs = (first["platforms"] as? [[String: Any]]) ?? []
        let platNames = platObjs.compactMap { ($0["platform"] as? [String: Any])?["name"] as? String }.prefix(3)
        let platSummary = platNames.isEmpty ? nil : platNames.joined(separator: " · ")

        return MediaRichMetadata(
            title: name,
            originalTitle: nil,
            overview: platSummary.map { "Plateformes : \($0)" },
            posterURL: bg,
            backdropURL: bg,
            releaseYear: year,
            rating: unifiedRating10,
            genres: Array(genres),
            creatorOrStudio: nil,
            sourceLabel: "RAWG",
            isLogoArtwork: false,
            fetchedAt: Date()
        )
    }

    // MARK: - OMDb & API Perso

    private func searchOMDb(query: String, year: String?, apiKey: String) async throws -> MediaRichMetadata? {
        guard var comp = URLComponents(string: "https://www.omdbapi.com/") else { return nil }
        var items = [
            URLQueryItem(name: "apikey", value: apiKey),
            URLQueryItem(name: "t", value: query),
            URLQueryItem(name: "plot", value: "short")
        ]
        if let year = year, !year.isEmpty {
            items.append(URLQueryItem(name: "y", value: year))
        }
        comp.queryItems = items
        guard let url = comp.url else { return nil }

        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["Response"] as? String)?.lowercased() == "true" else {
            return nil
        }

        let poster = (obj["Poster"] as? String).flatMap { $0 == "N/A" ? nil : $0 }
        let rating = (obj["imdbRating"] as? String).flatMap { Double($0) }
        let genreStr = (obj["Genre"] as? String) ?? ""
        let genres = genreStr.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        return MediaRichMetadata(
            title: (obj["Title"] as? String) ?? query,
            originalTitle: nil,
            overview: (obj["Plot"] as? String) == "N/A" ? nil : obj["Plot"] as? String,
            posterURL: poster,
            backdropURL: poster,
            releaseYear: obj["Year"] as? String,
            rating: rating,
            genres: Array(genres.prefix(3)),
            creatorOrStudio: (obj["Director"] as? String) == "N/A" ? nil : obj["Director"] as? String,
            sourceLabel: "OMDb",
            isLogoArtwork: false,
            fetchedAt: Date()
        )
    }

    private func searchCustomAPI(
        query: String,
        year: String?,
        category: MediaCategory,
        baseURLTemplate: String,
        apiKey: String
    ) async throws -> MediaRichMetadata? {
        let encodedQuery = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        var finalURLString = baseURLTemplate
            .replacingOccurrences(of: "{query}", with: encodedQuery)
            .replacingOccurrences(of: "{category}", with: category.rawValue)
            .replacingOccurrences(of: "{year}", with: year ?? "")
            .replacingOccurrences(of: "{key}", with: apiKey)

        if !baseURLTemplate.contains("{query}") {
            let sep = finalURLString.contains("?") ? "&" : "?"
            finalURLString += "\(sep)q=\(encodedQuery)"
        }

        guard let url = URL(string: finalURLString) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        if !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return nil
        }
        let json = try JSONSerialization.jsonObject(with: data)

        let item: [String: Any]?
        if let dict = json as? [String: Any] {
            if let results = (dict["results"] as? [[String: Any]]) ?? (dict["items"] as? [[String: Any]]) ?? (dict["data"] as? [[String: Any]]) {
                item = results.first
            } else {
                item = dict
            }
        } else if let arr = json as? [[String: Any]] {
            item = arr.first
        } else {
            item = nil
        }

        guard let obj = item else { return nil }
        let title = (obj["title"] as? String) ?? (obj["name"] as? String) ?? query
        let logo = (obj["logo"] as? String) ?? (obj["logo_url"] as? String)
        let poster = logo
            ?? (obj["poster"] as? String)
            ?? (obj["poster_url"] as? String)
            ?? (obj["cover"] as? String)
            ?? (obj["image"] as? String)
        let backdrop = (obj["backdrop"] as? String) ?? (obj["backdrop_url"] as? String) ?? poster
        let overview = (obj["overview"] as? String) ?? (obj["description"] as? String) ?? (obj["summary"] as? String)
        let yearOut = (obj["year"] as? String) ?? (obj["release_year"] as? String)
        let rating = (obj["rating"] as? NSNumber)?.doubleValue ?? (obj["score"] as? NSNumber)?.doubleValue

        return MediaRichMetadata(
            title: title,
            originalTitle: nil,
            overview: overview,
            posterURL: poster,
            backdropURL: backdrop,
            releaseYear: yearOut,
            rating: rating,
            genres: [],
            creatorOrStudio: nil,
            sourceLabel: "API perso",
            isLogoArtwork: logo != nil,
            fetchedAt: Date()
        )
    }

    // MARK: - Apple iTunes & Wikipédia filtrée (rejet automatique du gameplay/cosplay)

    private func searchAppleITunes(query: String, category: MediaCategory) async throws -> MediaRichMetadata? {
        guard var comp = URLComponents(string: "https://itunes.apple.com/search") else { return nil }
        comp.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "country", value: "fr"),
            URLQueryItem(name: "entity", value: category == .series ? "tvSeason" : "movie"),
            URLQueryItem(name: "limit", value: "2")
        ]
        guard let url = comp.url else { return nil }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]],
              let first = results.first else {
            return nil
        }

        let title = (first["trackName"] as? String) ?? (first["collectionName"] as? String) ?? query
        let art100 = (first["artworkUrl100"] as? String)
        let highResArt = art100?.replacingOccurrences(of: "100x100bb", with: "600x600bb")
        let overview = (first["longDescription"] as? String) ?? (first["shortDescription"] as? String)
        let releaseDate = first["releaseDate"] as? String
        let year = releaseDate.map { String($0.prefix(4)) }
        let genre = first["primaryGenreName"] as? String
        let artist = first["artistName"] as? String

        return MediaRichMetadata(
            title: title,
            originalTitle: nil,
            overview: overview,
            posterURL: highResArt,
            backdropURL: highResArt,
            releaseYear: year,
            rating: nil,
            genres: genre.map { [$0] } ?? [],
            creatorOrStudio: artist,
            sourceLabel: "Apple TV / iTunes",
            isLogoArtwork: false,
            fetchedAt: Date()
        )
    }

    private func searchWikipediaFiltered(
        query: String,
        fallbackQuery: String,
        lang: String,
        sourceLabel: String,
        strictLogoOrCoverOnly: Bool
    ) async throws -> MediaRichMetadata? {
        guard var searchComp = URLComponents(string: "https://\(lang).wikipedia.org/w/api.php") else { return nil }
        searchComp.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "list", value: "search"),
            URLQueryItem(name: "srsearch", value: query),
            URLQueryItem(name: "srlimit", value: "2"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let searchURL = searchComp.url else { return nil }

        var req = URLRequest(url: searchURL)
        req.timeoutInterval = 10
        req.setValue("OUT-iOS/1.0 (https://github.com/vms9zfj4c7-alt/OUT)", forHTTPHeaderField: "User-Agent")

        let (searchData, searchResp) = try await URLSession.shared.data(for: req)
        guard let http = searchResp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let searchJSON = try JSONSerialization.jsonObject(with: searchData) as? [String: Any],
              let queryObj = searchJSON["query"] as? [String: Any],
              let results = queryObj["search"] as? [[String: Any]],
              let pageTitle = results.first?["title"] as? String else {
            return nil
        }

        guard titlesMatchStrongly(query: fallbackQuery, candidate: pageTitle) else {
            return nil
        }

        let escapedTitle = pageTitle
            .replacingOccurrences(of: " ", with: "_")
            .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? pageTitle
        guard let summaryURL = URL(string: "https://\(lang).wikipedia.org/api/rest_v1/page/summary/\(escapedTitle)") else {
            return nil
        }

        var sumReq = URLRequest(url: summaryURL)
        sumReq.timeoutInterval = 10
        sumReq.setValue("OUT-iOS/1.0 (https://github.com/vms9zfj4c7-alt/OUT)", forHTTPHeaderField: "User-Agent")
        let (sumData, sumResp) = try await URLSession.shared.data(for: sumReq)
        guard let sumHttp = sumResp as? HTTPURLResponse, (200...299).contains(sumHttp.statusCode),
              let sumObj = try JSONSerialization.jsonObject(with: sumData) as? [String: Any] else {
            return nil
        }

        let thumb = (sumObj["thumbnail"] as? [String: Any])?["source"] as? String
        let orig = (sumObj["originalimage"] as? [String: Any])?["source"] as? String
        let extract = sumObj["extract"] as? String
        let candidateURL = thumb ?? orig

        let acceptedURL: String?
        let isLogo: Bool
        if let img = candidateURL {
            if isAcceptableOfficialArtworkURL(img, strictLogoOrCover: strictLogoOrCoverOnly) {
                acceptedURL = img
                isLogo = img.lowercased().contains("logo")
            } else {
                acceptedURL = nil
                isLogo = false
            }
        } else {
            acceptedURL = nil
            isLogo = false
        }

        // Ne garde pas un résultat sans image ni résumé utile
        guard acceptedURL != nil || (extract != nil && !(extract?.isEmpty ?? true)) else {
            return nil
        }

        return MediaRichMetadata(
            title: (sumObj["title"] as? String) ?? fallbackQuery,
            originalTitle: nil,
            overview: extract,
            posterURL: acceptedURL,
            backdropURL: acceptedURL,
            releaseYear: nil,
            rating: nil,
            genres: [],
            creatorOrStudio: nil,
            sourceLabel: sourceLabel,
            isLogoArtwork: isLogo,
            fetchedAt: Date()
        )
    }

    // MARK: - Helpers filtrage strict Logos / Correspondance de titres

    private func isAcceptableOfficialArtworkURL(_ urlString: String, strictLogoOrCover: Bool) -> Bool {
        let lower = urlString.lowercased()
        if lower.hasSuffix(".svg") { return false }

        let bannedTokens = [
            "screenshot", "gameplay", "screen_", "_screen", "ingame", "in-game",
            "cosplay", "dragon_con", "comic_con", "salon", "booth", "expo",
            "conference", "e3_", "gamescom", "nintendo_direct", "photo", "portrait"
        ]
        if bannedTokens.contains(where: { lower.contains($0) }) {
            return false
        }

        if strictLogoOrCover {
            let positiveTokens = ["logo", "box", "cover", "packshot", "jaquette", "title", "art"]
            return positiveTokens.contains(where: { lower.contains($0) })
        }
        return true
    }

    private func titlesMatchStrongly(query: String, candidate: String) -> Bool {
        let stopWords: Set<String> = ["the", "a", "an", "of", "and", "le", "la", "les", "de", "du", "des", "et", "edition", "game"]
        func tokens(_ s: String) -> [String] {
            s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                .lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 2 && !stopWords.contains($0) }
        }
        let qTokens = tokens(query)
        let cTokens = Set(tokens(candidate))
        guard !qTokens.isEmpty, !cTokens.isEmpty else { return false }
        let hits = qTokens.filter { cTokens.contains($0) }.count
        return hits == qTokens.count || (Double(hits) / Double(qTokens.count)) >= 0.7
    }

    private func remoteImageExists(urlString: String) async -> Bool {
        guard let url = URL(string: urlString) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 5
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else {
            return false
        }
        return (200...299).contains(http.statusCode)
    }

    // MARK: - Cache disque léger

    private func loadDiskCacheIfNeeded() async {
        guard !didLoadDiskCache else { return }
        didLoadDiskCache = true
        guard let url = cacheFileURL,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: MediaRichMetadata].self, from: data) else {
            return
        }
        memoryCache = decoded
    }

    private func persistDiskCache() {
        guard let url = cacheFileURL else { return }
        if memoryCache.count > 400 {
            let trimmed = memoryCache
                .sorted { $0.value.fetchedAt > $1.value.fetchedAt }
                .prefix(300)
            memoryCache = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }
        if let data = try? JSONEncoder().encode(memoryCache) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
