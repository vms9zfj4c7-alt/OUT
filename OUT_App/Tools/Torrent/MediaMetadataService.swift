import Foundation

/// Enrichissement visuel style Apple TV / Apple Arcade via TMDB, RAWG, OMDb, API personnalisée et fallback public gratuit.
actor MediaMetadataService {
    static let shared = MediaMetadataService()

    private var memoryCache: [String: MediaRichMetadata] = [:]
    private var didLoadDiskCache = false

    private var cacheFileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("OUTTorrentMetadataCache.json")
    }

    // MARK: - Enrichissement d'un média

    func fetchMetadata(
        for group: CatalogMediaGroup,
        config: MediaMetadataAPIConfig
    ) async -> MediaRichMetadata? {
        await loadDiskCacheIfNeeded()

        let cacheKey = "\(group.category.rawValue)|\(group.displayTitle.lowercased())|\(group.year ?? "")"
        if let cached = memoryCache[cacheKey] {
            return cached
        }

        let tmdbKey = TorrentKeychainStore.load(slot: .mediaTMDB).trimmingCharacters(in: .whitespacesAndNewlines)
        let rawgKey = TorrentKeychainStore.load(slot: .mediaRAWG).trimmingCharacters(in: .whitespacesAndNewlines)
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

        // 2. Jeux vidéo -> RAWG puis Wikipédia FR/EN
        if resolved == nil && group.category == .game {
            if !rawgKey.isEmpty {
                resolved = try? await searchRAWG(query: group.displayTitle, apiKey: rawgKey)
            }
            if resolved == nil && config.useFreePublicFallback {
                resolved = try? await searchWikipedia(
                    query: "\(group.displayTitle) jeu vidéo",
                    fallbackQuery: group.displayTitle,
                    lang: "fr",
                    sourceLabel: "Wikipédia FR"
                )
                if resolved == nil {
                    resolved = try? await searchWikipedia(
                        query: "\(group.displayTitle) video game",
                        fallbackQuery: group.displayTitle,
                        lang: "en",
                        sourceLabel: "Wikipédia EN"
                    )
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
                    resolved = try? await searchWikipedia(
                        query: group.displayTitle,
                        fallbackQuery: group.displayTitle,
                        lang: "fr",
                        sourceLabel: "Wikipédia FR"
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

    func testRAWG(apiKey: String) async throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw TorrentToolError.networkFailure("Clé RAWG vide.") }
        if let res = try await searchRAWG(query: "Mario Kart", apiKey: key) {
            return "RAWG connecté (\(res.title))"
        }
        throw TorrentToolError.networkFailure("Clé RAWG refusée ou aucun résultat.")
    }

    func testOMDb(apiKey: String) async throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw TorrentToolError.networkFailure("Clé OMDb vide.") }
        if let res = try await searchOMDb(query: "Inception", year: "2010", apiKey: key) {
            return "OMDb connecté (\(res.title))"
        }
        throw TorrentToolError.networkFailure("Clé OMDb refusée.")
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
            fetchedAt: Date()
        )
    }

    // MARK: - RAWG (Jeux vidéo)

    private func searchRAWG(query: String, apiKey: String) async throws -> MediaRichMetadata? {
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
        let bg = first["background_image"] as? String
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
            fetchedAt: Date()
        )
    }

    // MARK: - OMDb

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
            fetchedAt: Date()
        )
    }

    // MARK: - API Personnalisée utilisateur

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
        let poster = (obj["poster"] as? String)
            ?? (obj["poster_url"] as? String)
            ?? (obj["cover"] as? String)
            ?? (obj["image"] as? String)
            ?? (obj["background_image"] as? String)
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
            fetchedAt: Date()
        )
    }

    // MARK: - Fallbacks publics gratuits sans clé (Apple iTunes & Wikipédia)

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
            fetchedAt: Date()
        )
    }

    private func searchWikipedia(
        query: String,
        fallbackQuery: String,
        lang: String,
        sourceLabel: String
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
        req.setValue("OUT-iOS/1.0", forHTTPHeaderField: "User-Agent")

        let (searchData, searchResp) = try await URLSession.shared.data(for: req)
        guard let http = searchResp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let searchJSON = try JSONSerialization.jsonObject(with: searchData) as? [String: Any],
              let queryObj = searchJSON["query"] as? [String: Any],
              let results = queryObj["search"] as? [[String: Any]],
              let pageTitle = results.first?["title"] as? String else {
            return nil
        }

        // Vérifie un minimum de pertinence entre le titre recherché et l'article
        let normTarget = fallbackQuery.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let normFound = pageTitle.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let mainWord = normTarget.split(separator: " ").first.map(String.init) ?? ""
        if !mainWord.isEmpty && mainWord.count >= 4 && !normFound.contains(mainWord) {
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
        sumReq.setValue("OUT-iOS/1.0", forHTTPHeaderField: "User-Agent")
        let (sumData, sumResp) = try await URLSession.shared.data(for: sumReq)
        guard let sumHttp = sumResp as? HTTPURLResponse, (200...299).contains(sumHttp.statusCode),
              let sumObj = try JSONSerialization.jsonObject(with: sumData) as? [String: Any] else {
            return nil
        }

        let thumb = (sumObj["thumbnail"] as? [String: Any])?["source"] as? String
        let orig = (sumObj["originalimage"] as? [String: Any])?["source"] as? String
        let extract = sumObj["extract"] as? String

        return MediaRichMetadata(
            title: (sumObj["title"] as? String) ?? fallbackQuery,
            originalTitle: nil,
            overview: extract,
            posterURL: thumb ?? orig,
            backdropURL: orig ?? thumb,
            releaseYear: nil,
            rating: nil,
            genres: [],
            creatorOrStudio: nil,
            sourceLabel: sourceLabel,
            fetchedAt: Date()
        )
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
