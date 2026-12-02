import Combine
import Foundation
import PhotosUI
import SwiftUI
import UIKit

/// ViewModel de l'outil Cantine IA : suggestions de lycées, recherche web/MBN/PDF et calibration par IA.
@MainActor
final class CantineViewModel: ObservableObject {
    @Published var aiConfig: CantineAIConfig
    @Published var apiKey: String
    @Published var selectedSchool: SchoolSuggestion?
    @Published var customSchoolName: String
    @Published var customMenuURLString: String

    @Published var lastMealEaten: String
    @Published var lastMealTimingHint: String
    @Published var searchSameAreaSchools: Bool {
        didSet {
            UserDefaults.standard.set(searchSameAreaSchools, forKey: sameAreaKey)
        }
    }

    @Published var schoolSearchQuery: String = ""
    @Published var schoolFilter: SchoolSearchFilter = .highAndMiddleSchool
    @Published private(set) var schoolSuggestions: [SchoolSuggestion] = []
    @Published private(set) var isSearchingSchools: Bool = false

    @Published private(set) var isSearchingMenus: Bool = false
    @Published private(set) var progressStepLabel: String = ""
    @Published private(set) var discoveredDocsCount: Int = 0
    @Published private(set) var lastExploredNearbySchools: [SchoolSuggestion] = []
    @Published private(set) var lastSectorZoneLabel: String?
    @Published private(set) var menuResult: CantineMenuResult? {
        didSet {
            rebuildMenuTableLayout()
        }
    }
    @Published private(set) var menuTableLayout: CantineMenuTableLayout?
    @Published var displayMode: CantineDisplayMode = .table

    @Published var statusNotice: String?
    @Published var errorMessage: String?

    private weak var widgetCenterStore: OUTWidgetCenterStore?
    private var schoolSearchTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    private let configKey = "out_cantine_ai_config_v1"
    private let schoolKey = "out_cantine_school_v1"
    private let customNameKey = "out_cantine_custom_name_v1"
    private let customURLKey = "out_cantine_custom_url_v1"
    private let lastMealKey = "out_cantine_last_meal_v1"
    private let lastTimingKey = "out_cantine_last_timing_v1"
    private let sameAreaKey = "out_cantine_same_area_v1"
    private let cachedResultKey = "out_cantine_cached_result_v1"

    static let timingHints = [
        "Hier midi",
        "Aujourd'hui",
        "Avant-hier",
        "La semaine dernière"
    ]

    init(widgetCenterStore: OUTWidgetCenterStore? = nil) {
        self.widgetCenterStore = widgetCenterStore

        if let cfgData = UserDefaults.standard.data(forKey: configKey),
           let decodedCfg = try? JSONDecoder().decode(CantineAIConfig.self, from: cfgData) {
            self.aiConfig = decodedCfg
        } else {
            self.aiConfig = CantineAIConfig()
        }

        self.apiKey = CantineKeychainStore.loadAPIKey()

        if let schoolData = UserDefaults.standard.data(forKey: schoolKey),
           let decodedSchool = try? JSONDecoder().decode(SchoolSuggestion.self, from: schoolData) {
            self.selectedSchool = decodedSchool
        } else {
            self.selectedSchool = nil
        }

        self.customSchoolName = UserDefaults.standard.string(forKey: customNameKey) ?? ""
        self.customMenuURLString = UserDefaults.standard.string(forKey: customURLKey) ?? ""
        self.lastMealEaten = UserDefaults.standard.string(forKey: lastMealKey) ?? ""
        self.lastMealTimingHint = UserDefaults.standard.string(forKey: lastTimingKey) ?? "Hier midi"
        if UserDefaults.standard.object(forKey: sameAreaKey) != nil {
            self.searchSameAreaSchools = UserDefaults.standard.bool(forKey: sameAreaKey)
        } else {
            self.searchSameAreaSchools = true
        }

        if let resData = UserDefaults.standard.data(forKey: cachedResultKey),
           let decodedRes = try? JSONDecoder().decode(CantineMenuResult.self, from: resData) {
            self.menuResult = decodedRes
            self.menuTableLayout = CantineMenuTableLayout.build(from: decodedRes)
        } else {
            self.menuResult = nil
            self.menuTableLayout = nil
        }

        bindSchoolAutocomplete()
        syncMenuToWidgetStore()
    }

    private func rebuildMenuTableLayout() {
        menuTableLayout = menuResult.flatMap { CantineMenuTableLayout.build(from: $0) }
        syncMenuToWidgetStore()
    }

    private func syncMenuToWidgetStore() {
        guard let result = menuResult else {
            widgetCenterStore?.syncCantineMenu(nil)
            return
        }
        let chosen = result.days.first(where: { $0.isToday })
            ?? result.days.first(where: { $0.isTomorrow })
            ?? result.days.first
        guard let day = chosen else {
            widgetCenterStore?.syncCantineMenu(nil)
            return
        }
        let summary = OUTWidgetSnapshot.CantineTodaySummary(
            schoolName: result.schoolName,
            dayLabel: day.dayLabel,
            mealPeriod: day.mealPeriod,
            starter: day.starter,
            mainCourse: day.mainCourse,
            sideDish: day.sideDish,
            dairyOrCheese: day.dairyOrCheese,
            dessert: day.dessert,
            updatedAt: Date()
        )
        widgetCenterStore?.syncCantineMenu(summary)
    }

    var hasConfiguredAPIKey: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var effectiveSchoolDisplayName: String {
        if let selectedSchool { return selectedSchool.name }
        let trimmed = customSchoolName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Choisir un lycée" : trimmed
    }

    var hasSchoolSelected: Bool {
        selectedSchool != nil || !customSchoolName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var todayMenu: CantineDayMenu? {
        menuResult?.days.first(where: { $0.isToday })
    }

    func saveAISettings(config: CantineAIConfig, apiKey: String) {
        self.aiConfig = config
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = cleanKey
        CantineKeychainStore.saveAPIKey(cleanKey)
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: configKey)
        }
        statusNotice = "Configuration IA enregistrée (\(config.provider.displayName))."
        AppHaptics.success()
    }

    func testAISettings(config: CantineAIConfig, apiKey: String) async -> Result<String, Error> {
        do {
            let reply = try await CantineAIService.testConnection(config: config, apiKey: apiKey)
            return .success(reply)
        } catch {
            return .failure(error)
        }
    }

    func selectSchool(_ school: SchoolSuggestion) {
        selectedSchool = school
        customSchoolName = school.name
        if let data = try? JSONEncoder().encode(school) {
            UserDefaults.standard.set(data, forKey: schoolKey)
        }
        UserDefaults.standard.set(school.name, forKey: customNameKey)
        statusNotice = "Établissement sélectionné : \(school.name)"
        AppHaptics.selection()
    }

    func setCustomSchool(name: String, menuURL: String) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanURL = menuURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if let current = selectedSchool, current.name != cleanName {
            selectedSchool = nil
            UserDefaults.standard.removeObject(forKey: schoolKey)
        }
        customSchoolName = cleanName
        customMenuURLString = cleanURL
        UserDefaults.standard.set(cleanName, forKey: customNameKey)
        UserDefaults.standard.set(cleanURL, forKey: customURLKey)
    }

    func updateCustomMenuURL(_ urlString: String) {
        customMenuURLString = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(customMenuURLString, forKey: customURLKey)
    }

    func saveLastMealPreference(meal: String, timing: String) {
        lastMealEaten = meal.trimmingCharacters(in: .whitespacesAndNewlines)
        lastMealTimingHint = timing
        UserDefaults.standard.set(lastMealEaten, forKey: lastMealKey)
        UserDefaults.standard.set(lastMealTimingHint, forKey: lastTimingKey)
    }

    func searchOnlineAndAnalyzeWithAI() async {
        guard hasConfiguredAPIKey else {
            errorMessage = CantineAIError.missingAPIKey.localizedDescription
            return
        }
        guard hasSchoolSelected else {
            errorMessage = "Sélectionne d'abord ton lycée ou un code postal dans la liste."
            return
        }

        isSearchingMenus = true
        progressStepLabel = "Repérage des lycées et collèges du même secteur..."
        discoveredDocsCount = 0
        lastExploredNearbySchools = []
        lastSectorZoneLabel = nil
        defer {
            isSearchingMenus = false
            progressStepLabel = ""
        }

        let areaHint = selectedSchool?.postalCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? selectedSchool?.postalCode
            : (SchoolDirectoryService.extractPostalCode(from: customSchoolName) ?? (customSchoolName.isEmpty ? nil : customSchoolName))

        let shouldExploreArea = searchSameAreaSchools || (selectedSchool?.isSectorSearchAnchor ?? false) || selectedSchool == nil
        var nearbySchools: [SchoolSuggestion] = []
        var sectorZoneLabel: String? = areaHint

        if shouldExploreArea {
            let resolution = await SchoolDirectoryService.findNearbySchools(
                for: selectedSchool,
                areaHint: areaHint,
                radiusKm: 35,
                limit: 10
            )
            nearbySchools = resolution.schools
            sectorZoneLabel = resolution.zoneLabel ?? areaHint
            lastExploredNearbySchools = nearbySchools
            lastSectorZoneLabel = sectorZoneLabel
        }

        let docs = await CantineDocumentScraper.discoverMenuDocuments(
            for: selectedSchool,
            nearbySchools: nearbySchools,
            areaHint: sectorZoneLabel,
            customURLString: customMenuURLString.isEmpty ? nil : customMenuURLString,
            lastMealHint: lastMealEaten
        ) { [weak self] step in
            self?.progressStepLabel = step
        }

        discoveredDocsCount = docs.count
        if docs.isEmpty && !(aiConfig.provider == .gemini && aiConfig.enableGeminiGoogleSearch) {
            errorMessage = "Aucun menu public trouvé dans cet établissement ni dans les lycées/collèges du même secteur. Tu peux importer le PDF depuis Mon Bureau Numérique ou coller le lien direct."
            return
        }

        progressStepLabel = "Analyse IA et recherche exacte du même menu..."
        await runAIAnalysis(with: docs, nearbySchools: nearbySchools, areaLabel: sectorZoneLabel)
    }

    func analyzeImportedPDF(at url: URL) async {
        guard hasConfiguredAPIKey else {
            errorMessage = CantineAIError.missingAPIKey.localizedDescription
            return
        }

        isSearchingMenus = true
        progressStepLabel = "Extraction du PDF avec PDFKit..."
        defer {
            isSearchingMenus = false
            progressStepLabel = ""
        }

        do {
            let doc = try CantineDocumentScraper.extractLocalPDF(at: url)
            discoveredDocsCount = 1
            progressStepLabel = "Analyse IA du PDF et calibration des dates..."
            await runAIAnalysis(with: [doc], nearbySchools: [], areaLabel: nil)
        } catch {
            errorMessage = error.localizedDescription
            AppHaptics.warning()
        }
    }

    func analyzeImportedPhoto(_ item: PhotosPickerItem) async {
        guard hasConfiguredAPIKey else {
            errorMessage = CantineAIError.missingAPIKey.localizedDescription
            return
        }

        isSearchingMenus = true
        progressStepLabel = "Préparation de l'image pour l'IA..."
        defer {
            isSearchingMenus = false
            progressStepLabel = ""
        }

        guard let rawData = try? await item.loadTransferable(type: Data.self),
              let uiImg = UIImage(data: rawData),
              let compressed = uiImg.jpegData(compressionQuality: 0.72) else {
            errorMessage = "Impossible de lire la photo sélectionnée."
            return
        }

        let doc = CantineDocumentScraper.buildDocumentFromImageData(compressed, title: "Capture du menu")
        discoveredDocsCount = 1
        progressStepLabel = "Lecture visuelle IA du menu..."
        await runAIAnalysis(with: [doc], nearbySchools: [], areaLabel: nil)
    }

    func clearCachedMenu() {
        menuResult = nil
        UserDefaults.standard.removeObject(forKey: cachedResultKey)
        AppHaptics.light()
    }

    private func runAIAnalysis(
        with docs: [CantineExtractedDocument],
        nearbySchools: [SchoolSuggestion],
        areaLabel: String?
    ) async {
        do {
            let result = try await CantineAIService.analyzeAndResolveMenu(
                school: selectedSchool,
                nearbySchools: nearbySchools,
                areaLabel: areaLabel,
                customSchoolLabel: customSchoolName,
                documents: docs,
                lastMealText: lastMealEaten,
                lastMealTimingHint: lastMealTimingHint,
                config: aiConfig,
                apiKey: apiKey
            )
            menuResult = result
            if let encoded = try? JSONEncoder().encode(result) {
                UserDefaults.standard.set(encoded, forKey: cachedResultKey)
            }

            if result.days.isEmpty {
                statusNotice = "Aucun menu daté identifié sur ces documents."
                AppHaptics.warning()
            } else {
                statusNotice = "Menu trouvé : \(result.days.count) jour(s) calibré(s)."
                widgetCenterStore?.recordActivity(
                    title: "Menu cantine : \(result.schoolName)",
                    subtitle: todayMenu?.mainCourse ?? "\(result.days.count) jour(s) chargés",
                    category: .cantine,
                    status: .completed
                )
                AppHaptics.success()
            }
        } catch {
            errorMessage = error.localizedDescription
            widgetCenterStore?.recordActivity(
                title: "Échec recherche cantine IA",
                subtitle: error.localizedDescription,
                category: .cantine,
                status: .failed
            )
            AppHaptics.warning()
        }
    }

    private func bindSchoolAutocomplete() {
        Publishers.CombineLatest($schoolSearchQuery, $schoolFilter)
            .debounce(for: .milliseconds(320), scheduler: RunLoop.main)
            .sink { [weak self] query, filter in
                guard let self else { return }
                self.schoolSearchTask?.cancel()
                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.count >= 2 else {
                    self.schoolSuggestions = []
                    self.isSearchingSchools = false
                    return
                }
                self.isSearchingSchools = true
                self.schoolSearchTask = Task { [weak self] in
                    guard let self else { return }
                    let found = (try? await SchoolDirectoryService.searchSchools(query: trimmed, filter: filter)) ?? []
                    guard !Task.isCancelled else { return }
                    self.schoolSuggestions = found
                    self.isSearchingSchools = false
                }
            }
            .store(in: &cancellables)
    }
}
