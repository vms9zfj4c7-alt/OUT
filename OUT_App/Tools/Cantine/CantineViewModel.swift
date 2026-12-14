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
    @Published private(set) var schoolSearchError: String?

    @Published private(set) var isSearchingMenus: Bool = false
    @Published private(set) var progressStepLabel: String = ""
    @Published private(set) var discoveredDocsCount: Int = 0
    @Published private(set) var discoveredDocuments: [CantineExtractedDocument] = []
    @Published private(set) var requiresENTLogin: Bool = false
    @Published private(set) var entLoginURLString: String?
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
    private var activeMenuTask: Task<Void, Never>?
    private var pinnedURLsBySchoolID: [String: String] = [:]
    private var cancellables: Set<AnyCancellable> = []

    private let configKey = "out_cantine_ai_config_v1"
    private let schoolKey = "out_cantine_school_v1"
    private let customNameKey = "out_cantine_custom_name_v1"
    private let customURLKey = "out_cantine_custom_url_v1"
    private let pinnedURLsKey = "out_cantine_pinned_urls_v1"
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
        self.pinnedURLsBySchoolID = (UserDefaults.standard.dictionary(forKey: pinnedURLsKey) as? [String: String]) ?? [:]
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
        guard let result = menuResult, !isMenuResultExpired(result) else {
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
            updatedAt: result.updatedAt
        )
        widgetCenterStore?.syncCantineMenu(summary)
    }

    var isCachedMenuStale: Bool {
        guard let result = menuResult else { return false }
        return isMenuResultExpired(result)
    }

    private func isMenuResultExpired(_ result: CantineMenuResult) -> Bool {
        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: Date())
        let resolvedDates = result.days.compactMap(\.resolvedDate)
        if !resolvedDates.isEmpty {
            return resolvedDates.allSatisfy { $0 < startOfToday }
        }
        return !cal.isDate(result.updatedAt, equalTo: Date(), toGranularity: .weekOfYear)
    }

    var hasConfiguredAPIKey: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var effectiveSchoolDisplayName: String {
        if let selectedSchool { return selectedSchool.name }
        let trimmedName = customSchoolName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { return trimmedName }
        let trimmedURL = customMenuURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedURL.isEmpty {
            return URL(string: trimmedURL)?.host ?? trimmedURL
        }
        return "Choisir un lycée"
    }

    var hasSchoolSelected: Bool {
        selectedSchool != nil
            || !customSchoolName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !customMenuURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
        let changedSchool = selectedSchool?.id != school.id
        selectedSchool = school
        customSchoolName = school.name
        if changedSchool {
            customMenuURLString = pinnedURLsBySchoolID[school.id] ?? ""
            UserDefaults.standard.set(customMenuURLString, forKey: customURLKey)
            discoveredDocuments = []
            discoveredDocsCount = 0
            requiresENTLogin = false
            entLoginURLString = nil
        }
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
        if let current = selectedSchool, !cleanName.isEmpty, current.name != cleanName {
            selectedSchool = nil
            UserDefaults.standard.removeObject(forKey: schoolKey)
        }
        if !cleanName.isEmpty || selectedSchool == nil {
            customSchoolName = cleanName
            UserDefaults.standard.set(cleanName, forKey: customNameKey)
        }
        customMenuURLString = cleanURL
        UserDefaults.standard.set(cleanURL, forKey: customURLKey)
        if !cleanURL.isEmpty, let sid = selectedSchool?.id {
            pinnedURLsBySchoolID[sid] = cleanURL
            UserDefaults.standard.set(pinnedURLsBySchoolID, forKey: pinnedURLsKey)
        }
    }

    func pinMenuSourceURL(_ rawURL: String) {
        let clean = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        customMenuURLString = clean
        UserDefaults.standard.set(clean, forKey: customURLKey)
        if let sid = selectedSchool?.id {
            pinnedURLsBySchoolID[sid] = clean
            UserDefaults.standard.set(pinnedURLsBySchoolID, forKey: pinnedURLsKey)
        }
        statusNotice = "Source enregistrée pour les prochaines recherches."
        AppHaptics.success()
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

    func startMenuSearch() {
        activeMenuTask?.cancel()
        activeMenuTask = Task { [weak self] in
            await self?.searchOnlineAndAnalyzeWithAI()
        }
    }

    func cancelMenuSearch() {
        activeMenuTask?.cancel()
        activeMenuTask = nil
        isSearchingMenus = false
        progressStepLabel = ""
        AppHaptics.light()
    }

    func searchOnlineAndAnalyzeWithAI() async {
        guard hasSchoolSelected else {
            errorMessage = "Sélectionnez d'abord un établissement, un code postal ou un lien."
            return
        }

        isSearchingMenus = true
        progressStepLabel = "Repérage de l'établissement et des sources du secteur..."
        discoveredDocsCount = 0
        discoveredDocuments = []
        requiresENTLogin = false
        entLoginURLString = nil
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
                radiusKm: 30,
                limit: 8
            )
            if Task.isCancelled { return }
            nearbySchools = resolution.schools
            sectorZoneLabel = resolution.zoneLabel ?? areaHint
            lastExploredNearbySchools = nearbySchools
            lastSectorZoneLabel = sectorZoneLabel
        }

        let outcome = await CantineDocumentScraper.discoverMenuSources(
            for: selectedSchool,
            customSchoolName: customSchoolName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : customSchoolName,
            nearbySchools: nearbySchools,
            areaHint: sectorZoneLabel,
            customURLString: customMenuURLString.isEmpty ? nil : customMenuURLString,
            lastMealHint: lastMealEaten
        ) { [weak self] step in
            self?.progressStepLabel = step
        }

        if Task.isCancelled { return }

        let docs = outcome.documents
        discoveredDocuments = docs
        discoveredDocsCount = docs.count
        requiresENTLogin = outcome.requiresENTLogin
        entLoginURLString = outcome.entLoginURLString

        if !hasConfiguredAPIKey {
            if !docs.isEmpty {
                statusNotice = "\(docs.count) source(s) trouvée(s). Ouvrez un PDF ou ajoutez une clé IA."
            } else if outcome.requiresENTLogin {
                errorMessage = "L'accès aux menus sur cet ENT demande une connexion élève/parent. Ouvrez le site dans Safari pour récupérer le PDF ou une capture, puis importez-le ici."
            } else {
                errorMessage = CantineAIError.missingAPIKey.localizedDescription
            }
            return
        }

        if docs.isEmpty && !(aiConfig.provider == .gemini && aiConfig.enableGeminiGoogleSearch) {
            if outcome.requiresENTLogin {
                errorMessage = "Le portail ENT de cet établissement demande une connexion (EduConnect / CAS). Téléchargez le PDF depuis votre navigateur puis importez-le ici."
            } else {
                errorMessage = "Aucun menu public trouvé sur le site ni dans le secteur. Vous pouvez coller l'adresse exacte de la page menu ou importer le PDF / une capture."
            }
            return
        }

        progressStepLabel = "Analyse IA des sources trouvées..."
        await runAIAnalysis(with: docs, nearbySchools: nearbySchools, areaLabel: sectorZoneLabel)
    }

    func analyzeSpecificDocument(_ doc: CantineExtractedDocument) async {
        guard hasConfiguredAPIKey else {
            errorMessage = CantineAIError.missingAPIKey.localizedDescription
            return
        }
        isSearchingMenus = true
        progressStepLabel = "Analyse IA de « \(doc.title) »..."
        defer {
            isSearchingMenus = false
            progressStepLabel = ""
        }
        await runAIAnalysis(with: [doc], nearbySchools: lastExploredNearbySchools, areaLabel: lastSectorZoneLabel)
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
            let doc = try await Task.detached(priority: .userInitiated) {
                try CantineDocumentScraper.extractLocalPDF(at: url)
            }.value
            discoveredDocuments = [doc]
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

        guard let rawData = try? await item.loadTransferable(type: Data.self) else {
            errorMessage = "Impossible de lire la photo sélectionnée."
            return
        }

        let builtDoc: CantineExtractedDocument? = await Task.detached(priority: .userInitiated) {
            guard let original = UIImage(data: rawData) else { return nil }
            let resized = Self.downscaledImageIfNeeded(original, maxDimension: 2048)
            guard let jpeg = resized.jpegData(compressionQuality: 0.78) else { return nil }
            return CantineDocumentScraper.buildDocumentFromImageData(jpeg, title: "Capture du menu")
        }.value

        guard let doc = builtDoc else {
            errorMessage = "Impossible de décoder la photo sélectionnée."
            return
        }

        discoveredDocuments = [doc]
        discoveredDocsCount = 1
        progressStepLabel = "Lecture visuelle IA du menu..."
        await runAIAnalysis(with: [doc], nearbySchools: [], areaLabel: nil)
    }

    nonisolated private static func downscaledImageIfNeeded(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxDimension, longest > 0 else { return image }
        let ratio = maxDimension / longest
        let targetSize = CGSize(width: floor(size.width * ratio), height: floor(size.height * ratio))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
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
            if result.days.isEmpty {
                if let existing = menuResult, !existing.days.isEmpty {
                    statusNotice = "Aucun nouveau menu trouvé : menu précédent conservé."
                } else {
                    menuResult = result
                    statusNotice = "Aucun menu daté identifié sur ces documents."
                }
                AppHaptics.warning()
            } else {
                menuResult = result
                if let encoded = try? JSONEncoder().encode(result) {
                    UserDefaults.standard.set(encoded, forKey: cachedResultKey)
                }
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
                    self.schoolSearchError = nil
                    self.isSearchingSchools = false
                    return
                }
                self.isSearchingSchools = true
                self.schoolSearchError = nil
                self.schoolSearchTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let found = try await SchoolDirectoryService.searchSchools(query: trimmed, filter: filter)
                        guard !Task.isCancelled else { return }
                        self.schoolSuggestions = found
                        self.schoolSearchError = nil
                    } catch {
                        guard !Task.isCancelled else { return }
                        self.schoolSuggestions = []
                        self.schoolSearchError = error.localizedDescription
                    }
                    self.isSearchingSchools = false
                }
            }
            .store(in: &cancellables)
    }
}
