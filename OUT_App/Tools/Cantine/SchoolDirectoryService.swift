import Foundation

/// Filtre de recherche d'établissement scolaire dans l'annuaire officiel.
enum SchoolSearchFilter: String, CaseIterable, Identifiable {
    case highAndMiddleSchool
    case allTypes

    var id: String { rawValue }

    var label: String {
        switch self {
        case .highAndMiddleSchool: return "Lycées et Collèges"
        case .allTypes: return "Tous les établissements"
        }
    }
}

/// Résultat géographique d'un secteur scolaire et des lycées/collèges proches.
struct NearbySchoolsResolution {
    let zoneLabel: String?
    let postalCode: String?
    let schools: [SchoolSuggestion]
}

/// Service d'autocomplétion des lycées/collèges et de recherche de proximité via data.education.gouv.fr et geo.api.gouv.fr.
enum SchoolDirectoryService {
    private static let fastSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        return URLSession(configuration: cfg)
    }()

    private static let selectFields = "identifiant_de_l_etablissement,nom_etablissement,type_etablissement,code_postal,nom_commune,code_departement,web,restauration,latitude,longitude"

    private struct APIResponse: Decodable {
        let results: [Record]?
    }

    private struct Record: Decodable {
        let identifiant_de_l_etablissement: String?
        let nom_etablissement: String?
        let type_etablissement: String?
        let code_postal: String?
        let nom_commune: String?
        let code_departement: String?
        let web: String?
        let restauration: Int?
        let latitude: Double?
        let longitude: Double?
    }

    private struct GeoCommune: Decodable {
        struct Centre: Decodable {
            let coordinates: [Double]?
        }
        let nom: String?
        let codesPostaux: [String]?
        let codeDepartement: String?
        let centre: Centre?
    }

    private static let stopWords: Set<String> = [
        "d", "l", "de", "du", "la", "le", "les", "au", "aux", "des", "et", "en", "a"
    ]

    static func searchSchools(query: String, filter: SchoolSearchFilter = .highAndMiddleSchool) async throws -> [SchoolSuggestion] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }

        let tokens = normalizedSearchTokens(from: trimmed)
        guard !tokens.isEmpty else { return [] }

        let tokenClauses = tokens.map { token in
            "(search(nom_etablissement,\"\(token)\") OR search(nom_commune,\"\(token)\") OR search(code_postal,\"\(token)\"))"
        }.joined(separator: " AND ")

        let openClause = "etat=\"OUVERT\""
        let whereClause: String
        switch filter {
        case .highAndMiddleSchool:
            whereClause = "\(openClause) AND (type_etablissement=\"Lycée\" OR type_etablissement=\"Collège\") AND (\(tokenClauses))"
        case .allTypes:
            whereClause = "\(openClause) AND (\(tokenClauses))"
        }

        let postalHint = extractPostalCode(from: trimmed)
        var directSchools = try await fetchEducationRecords(whereClause: whereClause, orderBy: nil, limit: 40)
            .sorted { lhs, rhs in
                let ls = relevanceScore(for: lhs, query: trimmed, tokens: tokens, postalHint: postalHint)
                let rs = relevanceScore(for: rhs, query: trimmed, tokens: tokens, postalHint: postalHint)
                if ls != rs { return ls > rs }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

        let shouldExpandToArea = (filter == .highAndMiddleSchool && directSchools.count < 4 && (postalHint != nil || directSchools.isEmpty))
            || (postalHint != nil && directSchools.isEmpty)

        if shouldExpandToArea, let area = await lookupAreaCenter(query: trimmed, postalCode: postalHint) {
            let nearby = (try? await fetchSchoolsNear(
                latitude: area.lat,
                longitude: area.lon,
                radiusKm: 30,
                limit: 20,
                highAndMiddleOnly: filter == .highAndMiddleSchool
            )) ?? []

            var merged: [SchoolSuggestion] = []
            var seenIDs: Set<String> = []

            if let postal = postalHint ?? area.postalCode {
                let sectorTitle = area.label.isEmpty
                    ? "Secteur \(postal) (établissements proches)"
                    : "Secteur \(postal) • \(area.label)"
                let anchor = SchoolSuggestion(
                    id: "sector_\(postal)",
                    name: sectorTitle,
                    schoolType: "Zone géographique",
                    postalCode: postal,
                    city: area.label,
                    websiteURLString: nil,
                    hasCanteen: true,
                    departmentCode: area.departmentCode ?? inferredDepartmentCode(fromPostal: postal),
                    latitude: area.lat,
                    longitude: area.lon,
                    distanceKm: 0
                )
                merged.append(anchor)
                seenIDs.insert(anchor.id)
            }

            for item in directSchools where seenIDs.insert(item.id).inserted {
                merged.append(item)
            }
            for item in nearby where seenIDs.insert(item.id).inserted {
                merged.append(item)
            }
            directSchools = merged
        }

        return directSchools
    }

    private static func normalizedSearchTokens(from raw: String) -> [String] {
        let cleaned = raw
            .replacingOccurrences(of: "\"", with: " ")
            .replacingOccurrences(of: "\\", with: " ")
            .replacingOccurrences(of: "'", with: " ")
            .replacingOccurrences(of: "\u{2019}", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "/", with: " ")

        let rawTokens = cleaned
            .split(separator: " ", omittingEmptySubsequences: true)
            .map { tok -> String in
                let s = String(tok)
                let lower = s.lowercased()
                if lower == "st" { return "saint" }
                if lower == "ste" { return "sainte" }
                return s
            }

        let meaningful = rawTokens.filter { tok in
            let lower = tok.lowercased()
            if tok.allSatisfy(\.isNumber) { return tok.count >= 2 }
            return tok.count > 1 && !stopWords.contains(lower)
        }
        return meaningful.isEmpty ? rawTokens : meaningful
    }

    private static func relevanceScore(
        for school: SchoolSuggestion,
        query: String,
        tokens: [String],
        postalHint: String?
    ) -> Int {
        var score = 0
        let foldOpts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let lowerQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

        if !lowerQuery.isEmpty {
            if school.name.compare(lowerQuery, options: foldOpts) == .orderedSame {
                score += 120
            } else if school.name.range(of: lowerQuery, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil {
                score += 80
            } else if school.name.range(of: lowerQuery, options: foldOpts) != nil {
                score += 55
            }
        }

        for token in tokens {
            if school.name.range(of: token, options: foldOpts) != nil {
                score += 18
            }
            if school.city.range(of: token, options: foldOpts) != nil {
                score += 12
            }
        }

        if let postalHint, school.postalCode == postalHint {
            score += 40
        }
        if school.normalizedWebsiteURL != nil {
            score += 28
        }
        if school.hasCanteen {
            score += 14
        }
        if school.schoolType.localizedCaseInsensitiveContains("lyc") {
            score += 8
        }
        return score
    }

    private static func inferredDepartmentCode(fromPostal postal: String) -> String {
        if postal.hasPrefix("97") || postal.hasPrefix("98") {
            return String(postal.prefix(3))
        }
        if postal.hasPrefix("20") {
            return "20"
        }
        return String(postal.prefix(2))
    }

    /// Résout le secteur géographique (code postal / commune / lycée) et renvoie tous les lycées & collèges du même endroit.
    static func findNearbySchools(
        for selectedSchool: SchoolSuggestion?,
        areaHint: String?,
        radiusKm: Double = 35,
        limit: Int = 10
    ) async -> NearbySchoolsResolution {
        var anchorLat = selectedSchool?.latitude
        var anchorLon = selectedSchool?.longitude
        var anchorPostal = selectedSchool?.postalCode.nilIfEmpty ?? extractPostalCode(from: areaHint ?? "")
        var zoneLabel = selectedSchool?.city.nilIfEmpty

        // Si l'établissement sélectionné provient d'un ancien cache sans coordonnées, on tente de les récupérer.
        if (anchorLat == nil || anchorLon == nil), let selectedSchool, !selectedSchool.isSectorSearchAnchor {
            if let fresh = (try? await fetchEducationRecords(
                whereClause: "identifiant_de_l_etablissement=\"\(selectedSchool.id)\"",
                orderBy: nil,
                limit: 1
            ))?.first {
                anchorLat = fresh.latitude
                anchorLon = fresh.longitude
                anchorPostal = anchorPostal ?? fresh.postalCode.nilIfEmpty
                zoneLabel = zoneLabel ?? fresh.city.nilIfEmpty
            }
        }

        if anchorLat == nil || anchorLon == nil {
            let queryText = areaHint?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? [selectedSchool?.postalCode, selectedSchool?.city, selectedSchool?.name]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")

            if !queryText.isEmpty, let area = await lookupAreaCenter(query: queryText, postalCode: anchorPostal) {
                anchorLat = area.lat
                anchorLon = area.lon
                anchorPostal = anchorPostal ?? area.postalCode
                zoneLabel = zoneLabel ?? area.label.nilIfEmpty
            }
        }

        guard let lat = anchorLat, let lon = anchorLon else {
            return NearbySchoolsResolution(zoneLabel: zoneLabel, postalCode: anchorPostal, schools: [])
        }

        let candidates = (try? await fetchSchoolsNear(
            latitude: lat,
            longitude: lon,
            radiusKm: radiusKm,
            limit: max(limit * 2, 20),
            highAndMiddleOnly: true
        )) ?? []

        // Priorise les établissements distincts qui ont un site public (déduplication par host + chemin complet pour préserver les domaines ENT/académiques partagés).
        var seenURLKeys: Set<String> = []
        var withWebsite: [SchoolSuggestion] = []
        var fallbackNoWebsite: [SchoolSuggestion] = []

        for school in candidates {
            if let selectedSchool, !selectedSchool.isSectorSearchAnchor, school.id == selectedSchool.id {
                continue
            }
            if let url = school.normalizedWebsiteURL {
                let host = (url.host ?? "").lowercased()
                let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
                let key = "\(host)/\(path)"
                if !seenURLKeys.insert(key).inserted { continue }
                withWebsite.append(school)
            } else if school.hasCanteen {
                fallbackNoWebsite.append(school)
            }
        }

        var filtered = Array(withWebsite.prefix(limit))
        if filtered.count < limit {
            filtered.append(contentsOf: fallbackNoWebsite.prefix(limit - filtered.count))
        }

        let finalZone = [anchorPostal, zoneLabel]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        return NearbySchoolsResolution(
            zoneLabel: finalZone.isEmpty ? nil : finalZone,
            postalCode: anchorPostal,
            schools: filtered
        )
    }

    static func extractPostalCode(from text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "\\b(\\d{5})\\b"),
              let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else {
            return nil
        }
        return (text as NSString).substring(with: match.range(at: 1))
    }

    // MARK: - Helpers internes API

    private static func fetchSchoolsNear(
        latitude: Double,
        longitude: Double,
        radiusKm: Double,
        limit: Int,
        highAndMiddleOnly: Bool
    ) async throws -> [SchoolSuggestion] {
        let kmInt = Int(max(1, round(radiusKm)))
        let posix = Locale(identifier: "en_US_POSIX")
        let geoFilter = String(format: "within_distance(position, geom'POINT(%.6f %.6f)', %dkm)", locale: posix, longitude, latitude, kmInt)
        let orderBy = String(format: "distance(position, geom'POINT(%.6f %.6f)')", locale: posix, longitude, latitude)

        let whereClause = highAndMiddleOnly
            ? "etat=\"OUVERT\" AND (type_etablissement=\"Lycée\" OR type_etablissement=\"Collège\") AND \(geoFilter)"
            : "etat=\"OUVERT\" AND \(geoFilter)"

        let raw = try await fetchEducationRecords(whereClause: whereClause, orderBy: orderBy, limit: limit)
        return raw.map { item in
            let dist: Double?
            if let sLat = item.latitude, let sLon = item.longitude {
                dist = distanceKmBetween(latitude, longitude, sLat, sLon)
            } else {
                dist = nil
            }
            return SchoolSuggestion(
                id: item.id,
                name: item.name,
                schoolType: item.schoolType,
                postalCode: item.postalCode,
                city: item.city,
                websiteURLString: item.websiteURLString,
                hasCanteen: item.hasCanteen,
                departmentCode: item.departmentCode,
                latitude: item.latitude,
                longitude: item.longitude,
                distanceKm: dist
            )
        }
    }

    private static func fetchEducationRecords(
        whereClause: String,
        orderBy: String?,
        limit: Int
    ) async throws -> [SchoolSuggestion] {
        var comps = URLComponents(string: "https://data.education.gouv.fr/api/explore/v2.1/catalog/datasets/fr-en-annuaire-education/records")!
        var items = [
            URLQueryItem(name: "limit", value: "\(limit)"),
            URLQueryItem(name: "select", value: selectFields),
            URLQueryItem(name: "where", value: whereClause)
        ]
        if let orderBy, !orderBy.isEmpty {
            items.append(URLQueryItem(name: "order_by", value: orderBy))
        }
        comps.queryItems = items

        guard let url = comps.url else { return [] }
        var req = URLRequest(url: url)
        req.setValue("OUT-iOS/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await fastSession.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(
                domain: "SchoolDirectoryService",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Annuaire scolaire indisponible (HTTP \(http.statusCode))."]
            )
        }

        let decoded = try JSONDecoder().decode(APIResponse.self, from: data)
        let records = decoded.results ?? []

        return records.compactMap { rec in
            guard let id = rec.identifiant_de_l_etablissement,
                  let name = rec.nom_etablissement,
                  !name.isEmpty else {
                return nil
            }
            return SchoolSuggestion(
                id: id,
                name: name,
                schoolType: rec.type_etablissement ?? "",
                postalCode: rec.code_postal ?? "",
                city: rec.nom_commune ?? "",
                websiteURLString: rec.web,
                hasCanteen: (rec.restauration ?? 0) == 1,
                departmentCode: rec.code_departement,
                latitude: rec.latitude,
                longitude: rec.longitude,
                distanceKm: nil
            )
        }
    }

    private static func lookupAreaCenter(
        query: String,
        postalCode: String?
    ) async -> (lat: Double, lon: Double, label: String, postalCode: String?, departmentCode: String?)? {
        // 1. Si un code postal est présent, geo.api.gouv.fr donne précisément le centroïde de l'ensemble des communes du code postal.
        if let postal = postalCode,
           let url = URL(string: "https://geo.api.gouv.fr/communes?codePostal=\(postal)&fields=centre,nom,codeDepartement") {
            var req = URLRequest(url: url)
            req.setValue("OUT-iOS/1.0", forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await fastSession.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               let communes = try? JSONDecoder().decode([GeoCommune].self, from: data),
               !communes.isEmpty {
                let coords = communes.compactMap { c -> (Double, Double)? in
                    guard let arr = c.centre?.coordinates, arr.count >= 2 else { return nil }
                    return (arr[1], arr[0])
                }
                if !coords.isEmpty {
                    let avgLat = coords.map(\.0).reduce(0, +) / Double(coords.count)
                    let avgLon = coords.map(\.1).reduce(0, +) / Double(coords.count)
                    let label = communes.first?.nom ?? postal
                    return (avgLat, avgLon, label, postal, communes.first?.codeDepartement)
                }
            }
        }

        // 2. Recherche de commune par nom sur geo.api.gouv.fr (boostée par population)
        let tokens = normalizedSearchTokens(from: query).filter { !$0.allSatisfy(\.isNumber) }
        let geoKeywordsToDrop: Set<String> = ["lycee", "lycée", "college", "collège", "ecole", "école", "cantine", "secteur"]
        let cityTokens = tokens.filter { !geoKeywordsToDrop.contains($0.lowercased()) }
        if !cityTokens.isEmpty,
           let encodedName = cityTokens.joined(separator: " ").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let url = URL(string: "https://geo.api.gouv.fr/communes?nom=\(encodedName)&boost=population&fields=centre,nom,codesPostaux,codeDepartement&limit=5") {
            var req = URLRequest(url: url)
            req.setValue("OUT-iOS/1.0", forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await fastSession.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               let communes = try? JSONDecoder().decode([GeoCommune].self, from: data),
               let best = communes.first(where: { ($0.centre?.coordinates?.count ?? 0) >= 2 }),
               let coords = best.centre?.coordinates {
                return (coords[1], coords[0], best.nom ?? cityTokens.joined(separator: " "), best.codesPostaux?.first, best.codeDepartement)
            }
        }

        // 3. Repli sur n'importe quel établissement scolaire ouvert (même primaire) de l'annuaire pour récupérer les coordonnées locales.
        let fallbackWhere: String
        if let postal = postalCode {
            fallbackWhere = "etat=\"OUVERT\" AND code_postal=\"\(postal)\""
        } else if !tokens.isEmpty {
            let clause = tokens.map { "(search(nom_commune,\"\($0)\") OR search(nom_etablissement,\"\($0)\"))" }.joined(separator: " AND ")
            fallbackWhere = "etat=\"OUVERT\" AND (\(clause))"
        } else {
            return nil
        }

        if let records = try? await fetchEducationRecords(whereClause: fallbackWhere, orderBy: nil, limit: 5),
           let first = records.first(where: { $0.latitude != nil && $0.longitude != nil }),
           let lat = first.latitude,
           let lon = first.longitude {
            return (lat, lon, first.city, first.postalCode.nilIfEmpty ?? postalCode, first.departmentCode)
        }

        return nil
    }

    private static func distanceKmBetween(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let earthRadiusKm = 6371.0
        let dLat = (lat2 - lat1) * .pi / 180
        let dLon = (lon2 - lon1) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1 * .pi / 180) * cos(lat2 * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        let c = 2 * atan2(sqrt(a), sqrt(1 - a))
        return earthRadiusKm * c
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
