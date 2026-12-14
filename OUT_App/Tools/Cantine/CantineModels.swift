import Foundation
import SwiftUI

/// Fournisseurs d'API IA compatibles avec l'outil Cantine IA d'OUT.
enum CantineAIProvider: String, CaseIterable, Codable, Identifiable, Hashable {
    case gemini
    case openAI
    case groq
    case mistral
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gemini: return "Google Gemini"
        case .openAI: return "OpenAI (ChatGPT)"
        case .groq: return "Groq"
        case .mistral: return "Mistral AI"
        case .custom: return "Autre (API compatible OpenAI)"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .openAI: return "https://api.openai.com/v1/chat/completions"
        case .groq: return "https://api.groq.com/openai/v1/chat/completions"
        case .mistral: return "https://api.mistral.ai/v1/chat/completions"
        case .custom: return "https://api.openai.com/v1/chat/completions"
        }
    }

    var defaultModel: String {
        switch self {
        case .gemini: return "gemini-2.5-flash"
        case .openAI: return "gpt-4o-mini"
        case .groq: return "llama-3.3-70b-versatile"
        case .mistral: return "mistral-small-latest"
        case .custom: return "gpt-4o-mini"
        }
    }

    var helperNote: String {
        switch self {
        case .gemini:
            return "Prend en charge les PDF scannés, les images et la recherche Google Search intégrée."
        case .openAI:
            return "Compatible texte, PDF extrait et vision sur captures d'écran / PDF scannés."
        case .groq:
            return "Inférence ultra rapide pour l'analyse de pages web et PDF texte."
        case .mistral:
            return "Modèle français performant pour les menus scolaires et Mon Bureau Numérique."
        case .custom:
            return "Compatible avec tout endpoint /v1/chat/completions (OpenRouter, Ollama, serveur local...)."
        }
    }

    var supportsImageVisionByDefault: Bool {
        switch self {
        case .gemini, .openAI, .mistral, .custom:
            return true
        case .groq:
            return false
        }
    }
}

/// Configuration persistée de l'API IA (la clé secrète est stockée dans le Keychain iOS).
struct CantineAIConfig: Codable, Equatable {
    var provider: CantineAIProvider = .gemini
    var customEndpointURL: String = ""
    var modelName: String = CantineAIProvider.gemini.defaultModel
    var enableGeminiGoogleSearch: Bool = true

    var effectiveEndpointURL: String {
        let trimmed = customEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? provider.defaultBaseURL : trimmed
    }

    var effectiveModelName: String {
        let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? provider.defaultModel : trimmed
    }
}

/// Établissement scolaire suggéré via l'annuaire officiel de l'Éducation nationale.
struct SchoolSuggestion: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: String
    let name: String
    let schoolType: String
    let postalCode: String
    let city: String
    let websiteURLString: String?
    let hasCanteen: Bool
    let departmentCode: String?
    let latitude: Double?
    let longitude: Double?
    let distanceKm: Double?

    init(
        id: String,
        name: String,
        schoolType: String,
        postalCode: String,
        city: String,
        websiteURLString: String?,
        hasCanteen: Bool,
        departmentCode: String? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        distanceKm: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.schoolType = schoolType
        self.postalCode = postalCode
        self.city = city
        self.websiteURLString = websiteURLString
        self.hasCanteen = hasCanteen
        self.departmentCode = departmentCode
        self.latitude = latitude
        self.longitude = longitude
        self.distanceKm = distanceKm
    }

    var subtitleLine: String {
        let place = [postalCode, city].filter { !$0.isEmpty }.joined(separator: " ")
        var parts = [schoolType, place].filter { !$0.isEmpty }
        if let distanceKm, distanceKm >= 0.5 {
            parts.append(String(format: "à %.0f km", distanceKm))
        }
        return parts.joined(separator: " • ")
    }

    var isSectorSearchAnchor: Bool {
        id.hasPrefix("sector_")
    }

    var normalizedWebsiteURL: URL? {
        guard let raw = websiteURLString?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        let upgraded: String
        if raw.lowercased().hasPrefix("http://") {
            upgraded = "https://" + raw.dropFirst("http://".count)
        } else if raw.lowercased().hasPrefix("https://") {
            upgraded = raw
        } else {
            upgraded = "https://\(raw)"
        }
        return URL(string: upgraded)
            ?? upgraded.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap { URL(string: $0) }
    }
}

/// Menu structuré d'un jour de cantine avec date résolue par l'IA.
struct CantineDayMenu: Identifiable, Codable, Equatable, Hashable {
    let id: String
    let isoDateString: String?
    let dayLabel: String
    let mealPeriod: String
    let starter: String?
    let mainCourse: String
    let sideDish: String?
    let dairyOrCheese: String?
    let dessert: String?
    let extraNotes: String?
    let matchedLastMeal: Bool

    var resolvedDate: Date? {
        guard let isoDateString else { return nil }
        return Self.isoParser.date(from: isoDateString)
    }

    var isToday: Bool {
        guard let d = resolvedDate else { return false }
        return Calendar.current.isDateInToday(d)
    }

    var isTomorrow: Bool {
        guard let d = resolvedDate else { return false }
        return Calendar.current.isDateInTomorrow(d)
    }

    var plainShareText: String {
        var lines: [String] = ["\(dayLabel) (\(mealPeriod))"]
        if let starter, !starter.isEmpty { lines.append("Entrée : \(starter)") }
        lines.append("Plat : \(mainCourse)")
        if let sideDish, !sideDish.isEmpty { lines.append("Accompagnement : \(sideDish)") }
        if let dairyOrCheese, !dairyOrCheese.isEmpty { lines.append("Laitage / Fromage : \(dairyOrCheese)") }
        if let dessert, !dessert.isEmpty { lines.append("Dessert : \(dessert)") }
        if let extraNotes, !extraNotes.isEmpty { lines.append("Note : \(extraNotes)") }
        return lines.joined(separator: "\n")
    }

    private static let isoParser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}

/// Résultat complet d'une recherche et analyse IA de menu de cantine.
struct CantineMenuResult: Codable, Equatable {
    let schoolName: String
    let sourceTitle: String
    let sourceURLString: String?
    let weekSummary: String?
    let lastMealReference: String?
    let aiExplanation: String?
    let matchedViaSchool: String?
    let exploredSchoolsCount: Int?
    let days: [CantineDayMenu]
    let updatedAt: Date

    init(
        schoolName: String,
        sourceTitle: String,
        sourceURLString: String?,
        weekSummary: String?,
        lastMealReference: String?,
        aiExplanation: String?,
        matchedViaSchool: String? = nil,
        exploredSchoolsCount: Int? = nil,
        days: [CantineDayMenu],
        updatedAt: Date
    ) {
        self.schoolName = schoolName
        self.sourceTitle = sourceTitle
        self.sourceURLString = sourceURLString
        self.weekSummary = weekSummary
        self.lastMealReference = lastMealReference
        self.aiExplanation = aiExplanation
        self.matchedViaSchool = matchedViaSchool
        self.exploredSchoolsCount = exploredSchoolsCount
        self.days = days
        self.updatedAt = updatedAt
    }
}

/// Source candidate découverte sur Internet, Mon Bureau Numérique ou importée localement.
struct CantineExtractedDocument: Identifiable, Equatable, Sendable {
    enum ContentKind: Equatable, Sendable {
        case text(String)
        case images([Data])
    }

    let id = UUID()
    let title: String
    let sourceURLString: String?
    let isPDF: Bool
    let content: ContentKind
    let sourceSchoolName: String?
    let sourceLocationLabel: String?
    let ocrOrExtractedText: String?
    let preScore: Int

    init(
        title: String,
        sourceURLString: String?,
        isPDF: Bool,
        content: ContentKind,
        sourceSchoolName: String? = nil,
        sourceLocationLabel: String? = nil,
        ocrOrExtractedText: String? = nil,
        preScore: Int = 0
    ) {
        self.title = title
        self.sourceURLString = sourceURLString
        self.isPDF = isPDF
        self.content = content
        self.sourceSchoolName = sourceSchoolName
        self.sourceLocationLabel = sourceLocationLabel
        self.ocrOrExtractedText = ocrOrExtractedText
        self.preScore = preScore
    }
}

/// Résultat complet d'une phase de découverte web des menus de cantine.
struct CantineScrapeOutcome: Sendable {
    let documents: [CantineExtractedDocument]
    let requiresENTLogin: Bool
    let entLoginURLString: String?
}

/// Mode d'affichage des menus de cantine dans OUT.
enum CantineDisplayMode: String, CaseIterable, Identifiable {
    case table
    case list

    var id: String { rawValue }

    var label: String {
        switch self {
        case .table: return "Tableau"
        case .list: return "Liste"
        }
    }
}
