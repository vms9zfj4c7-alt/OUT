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

/// Service d'autocomplétion des lycées et collèges français via data.education.gouv.fr (sans clé API).
enum SchoolDirectoryService {
    private static let fastSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 10
        return URLSession(configuration: cfg)
    }()

    private struct APIResponse: Decodable {
        let results: [Record]?
    }

    private struct Record: Decodable {
        let identifiant_de_l_etablissement: String?
        let nom_etablissement: String?
        let type_etablissement: String?
        let code_postal: String?
        let nom_commune: String?
        let web: String?
        let restauration: Int?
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

        var comps = URLComponents(string: "https://data.education.gouv.fr/api/explore/v2.1/catalog/datasets/fr-en-annuaire-education/records")!
        comps.queryItems = [
            URLQueryItem(name: "limit", value: "20"),
            URLQueryItem(name: "select", value: "identifiant_de_l_etablissement,nom_etablissement,type_etablissement,code_postal,nom_commune,web,restauration"),
            URLQueryItem(name: "where", value: whereClause)
        ]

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
                hasCanteen: (rec.restauration ?? 0) == 1
            )
        }
        .sorted { lhs, rhs in
            let lIsLycee = lhs.schoolType.localizedCaseInsensitiveContains("lyc")
            let rIsLycee = rhs.schoolType.localizedCaseInsensitiveContains("lyc")
            if lIsLycee != rIsLycee { return lIsLycee }
            if lhs.hasCanteen != rhs.hasCanteen { return lhs.hasCanteen }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}
