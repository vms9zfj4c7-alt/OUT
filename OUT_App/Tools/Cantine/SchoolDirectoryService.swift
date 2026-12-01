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
        let centre: Centre?
    }

    static func searchSchools(query: String, filter: SchoolSearchFilter = .highAndMiddleSchool) async throws -> [SchoolSuggestion] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }

        let escaped = trimmed
            .replacingOccurrences(of: "\"", with: " ")
            .replacingOccurrences(of: "'", with: " ")

        let tokens = escaped.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard !tokens.isEmpty else { return [] }

        let tokenClauses = tokens.map { token in
            "(search(nom_etablissement,\"\(token)\") OR search(nom_commune,\"\(token)\") OR search(code_postal,\"\(token)\"))"
        }.joined(separator: " AND ")

        let whereClause: String
        switch filter {
        case .highAndMiddleSchool:
            whereClause = "(type_etablissement=\"Lycée\" OR type_etablissement=\"Collège\") AND (\(tokenClauses))"
        case .allTypes:
            whereClause = tokenClauses
        }

        var directSchools = try await fetchEducationRecords(whereClause: whereClause, orderBy: nil, limit: 20)
            .sorted { lhs, rhs in
                let lIsLycee = lhs.schoolType.localizedCaseInsensitiveContains("lyc")
                let rIsLycee = rhs.schoolType.localizedCaseInsensitiveContains("lyc")
                if lIsLycee != rIsLycee { return lIsLycee }
                if lhs.hasCanteen != rhs.hasCanteen { return lhs.hasCanteen }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

        let postalHint = extractPostalCode(from: trimmed)
        let shouldExpandToArea = (filter == .highAndMiddleSchool && directSchools.count < 4 && (postalHint != nil || directSchools.isEmpty))
            || (postalHint != nil && directSchools.isEmpty)

        if shouldExpandToArea, let area = await lookupAreaCenter(query: trimmed, postalCode: postalHint) {
            let nearby = (try? await fetchSchoolsNear(
                latitude: area.lat,
                longitude: area.lon,
                radiusKm: 35,
                limit: 18,
                highAndMiddleOnly: true
            )) ?? []

            var merged: [SchoolSuggestion] = []
            var seenIDs: Set<String> = []

            if let postal = postalHint ?? area.postalCode {
                let sectorTitle = area.label.isEmpty
                    ? "Secteur \(postal) (lycées et collèges proches)"
                    : "Secteur \(postal) • \(area.label)"
                let anchor = SchoolSuggestion(
                    id: "sector_\(postal)",
                    name: sectorTitle,
                    schoolType: "Zone même endroit",
                    postalCode: postal,
                    city: area.label,
                    websiteURLString: nil,
                    hasCanteen: true,
                    departmentCode: String(postal.prefix(2)),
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

        // Priorise les établissements distincts qui ont un site public (et exclut l'ancre exacte si déjà traitée séparément).
        var seenHosts: Set<String> = []
        var filtered: [SchoolSuggestion] = []

        for school in candidates {
            if let selectedSchool, !selectedSchool.isSectorSearchAnchor, school.id == selectedSchool.id {
                continue
            }
            if let host = school.normalizedWebsiteURL?.host?.lowercased() {
                if !seenHosts.insert(host).inserted { continue }
            } else if !school.hasCanteen {
                continue
            }
            filtered.append(school)
            if filtered.count >= limit { break }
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
            ? "(type_etablissement=\"Lycée\" OR type_etablissement=\"Collège\") AND \(geoFilter)"
            : geoFilter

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
            return []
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
    ) async -> (lat: Double, lon: Double, label: String, postalCode: String?)? {
        // 1. Si un code postal est présent, geo.api.gouv.fr donne précisément le centroïde de l'ensemble des communes du code postal.
        if let postal = postalCode,
           let url = URL(string: "https://geo.api.gouv.fr/communes?codePostal=\(postal)&fields=centre,nom") {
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
                    return (avgLat, avgLon, label, postal)
                }
            }
        }

        // 2. Repli sur n'importe quel établissement scolaire (même primaire) de l'annuaire pour récupérer les coordonnées locales.
        let clean = query
            .replacingOccurrences(of: "\"", with: " ")
            .replacingOccurrences(of: "'", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }

        let fallbackWhere: String
        if let postal = postalCode {
            fallbackWhere = "code_postal=\"\(postal)\""
        } else {
            let tokens = clean.split(separator: " ").map(String.init)
            fallbackWhere = tokens.map { "(search(nom_commune,\"\($0)\") OR search(nom_etablissement,\"\($0)\"))" }.joined(separator: " AND ")
        }

        if let records = try? await fetchEducationRecords(whereClause: fallbackWhere, orderBy: nil, limit: 5),
           let first = records.first(where: { $0.latitude != nil && $0.longitude != nil }),
           let lat = first.latitude,
           let lon = first.longitude {
            return (lat, lon, first.city, first.postalCode.nilIfEmpty ?? postalCode)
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
