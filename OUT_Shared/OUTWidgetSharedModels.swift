import Foundation
import SwiftUI

/// Couleur RVB sérialisable partagée entre l'application et l'extension WidgetKit.
struct OUTWidgetRGBColor: Codable, Equatable, Hashable {
    var red: Double
    var green: Double
    var blue: Double

    var swiftUIColor: Color {
        Color(red: red, green: green, blue: blue)
    }

    static let defaultPrimary = OUTWidgetRGBColor(red: 0.08, green: 0.50, blue: 0.96)
    static let defaultSecondary = OUTWidgetRGBColor(red: 0.44, green: 0.34, blue: 0.94)
}

/// Palette de couleurs d'accentuation disponible pour les widgets et l'Activité en direct OUT.
enum OUTWidgetAccentTheme: String, CaseIterable, Codable, Hashable, Identifiable {
    case ocean
    case emerald
    case indigo
    case violet
    case rose
    case amber
    case coral
    case mint
    case graphite
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ocean: return "Océan"
        case .emerald: return "Émeraude"
        case .indigo: return "Indigo"
        case .violet: return "Violet"
        case .rose: return "Rose"
        case .amber: return "Ambre"
        case .coral: return "Corail"
        case .mint: return "Menthe"
        case .graphite: return "Ardoise"
        case .custom: return "Perso"
        }
    }

    var primaryColor: Color {
        switch self {
        case .ocean: return Color(red: 0.08, green: 0.50, blue: 0.96)
        case .emerald: return Color(red: 0.10, green: 0.68, blue: 0.45)
        case .indigo: return Color(red: 0.36, green: 0.34, blue: 0.90)
        case .violet: return Color(red: 0.60, green: 0.28, blue: 0.92)
        case .rose: return Color(red: 0.92, green: 0.26, blue: 0.56)
        case .amber: return Color(red: 0.92, green: 0.52, blue: 0.12)
        case .coral: return Color(red: 0.88, green: 0.28, blue: 0.36)
        case .mint: return Color(red: 0.12, green: 0.72, blue: 0.68)
        case .graphite: return Color(red: 0.38, green: 0.44, blue: 0.52)
        case .custom: return Color(red: 0.24, green: 0.46, blue: 0.96)
        }
    }

    var secondaryColor: Color {
        switch self {
        case .ocean: return Color(red: 0.16, green: 0.72, blue: 0.86)
        case .emerald: return Color(red: 0.22, green: 0.82, blue: 0.62)
        case .indigo: return Color(red: 0.56, green: 0.44, blue: 0.96)
        case .violet: return Color(red: 0.80, green: 0.40, blue: 0.98)
        case .rose: return Color(red: 0.98, green: 0.46, blue: 0.70)
        case .amber: return Color(red: 0.96, green: 0.70, blue: 0.22)
        case .coral: return Color(red: 0.96, green: 0.46, blue: 0.42)
        case .mint: return Color(red: 0.32, green: 0.86, blue: 0.78)
        case .graphite: return Color(red: 0.56, green: 0.62, blue: 0.70)
        case .custom: return Color(red: 0.54, green: 0.34, blue: 0.96)
        }
    }

    static func from(raw: String?) -> OUTWidgetAccentTheme {
        guard let raw, let resolved = OUTWidgetAccentTheme(rawValue: raw) else {
            return .ocean
        }
        return resolved
    }
}

/// Style de surface visuelle pour les cartes widgets dans OUT et sur l'écran verrouillé.
enum OUTWidgetSurfaceStyle: String, CaseIterable, Codable, Hashable, Identifiable {
    case frosted
    case tinted
    case gradient
    case solid
    case oledBlack

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .frosted: return "Verre"
        case .tinted: return "Teinté"
        case .gradient: return "Dégradé"
        case .solid: return "Sombre"
        case .oledBlack: return "Noir pur"
        }
    }

    var descriptionText: String {
        switch self {
        case .frosted: return "Surface claire adaptée au thème iPhone"
        case .tinted: return "Fond légèrement teinté selon votre couleur"
        case .gradient: return "Fond dégradé vif reprenant les 2 couleurs choisies"
        case .solid: return "Fond sombre à contraste élevé"
        case .oledBlack: return "Fond noir OLED épuré"
        }
    }

    var isDarkAppearance: Bool {
        switch self {
        case .gradient, .solid, .oledBlack:
            return true
        case .frosted, .tinted:
            return false
        }
    }

    static func from(raw: String?) -> OUTWidgetSurfaceStyle {
        guard let raw, let resolved = OUTWidgetSurfaceStyle(rawValue: raw) else {
            return .frosted
        }
        return resolved
    }
}

/// Choix direct du contenu principal affiché dans le widget iPhone (écran d'accueil / verrouillé).
enum OUTWidgetHomeDisplayMode: String, CaseIterable, Codable, Hashable, Identifiable {
    case coursesAndCantine = "courses_and_cantine"
    case cantineToday = "cantine_today"
    case coursesOnly = "courses_only"
    case auto = "auto"
    case transfersAndVault = "transfers_vault"
    case customModules = "custom_modules"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .coursesAndCantine: return "Menu + Cours"
        case .cantineToday: return "Menu du jour"
        case .coursesOnly: return "Cours"
        case .auto: return "Automatique"
        case .transfersAndVault: return "Transferts"
        case .customModules: return "Au choix"
        }
    }

    var fullTitle: String {
        switch self {
        case .coursesAndCantine: return "Menu du jour + Cours ensemble"
        case .cantineToday: return "Menu de cantine du jour uniquement"
        case .coursesOnly: return "Prochains cours & Agenda"
        case .auto: return "Automatique (Transferts, Cours & Menu)"
        case .transfersAndVault: return "Transferts, Torrents & Coffre local"
        case .customModules: return "Blocs activés dans l'éditeur"
        }
    }

    var symbolName: String {
        switch self {
        case .coursesAndCantine: return "rectangle.split.2x1.fill"
        case .cantineToday: return "fork.knife"
        case .coursesOnly: return "calendar.badge.clock"
        case .auto: return "sparkles"
        case .transfersAndVault: return "arrow.up.arrow.down.circle.fill"
        case .customModules: return "checklist"
        }
    }
}

/// Densité d'affichage des widgets dans le tableau de bord OUT.
enum OUTWidgetDensity: String, CaseIterable, Codable, Hashable, Identifiable {
    case compact
    case standard
    case detailed

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .compact: return "Compact"
        case .standard: return "Standard"
        case .detailed: return "Détaillé"
        }
    }
}

/// Identifiants des widgets d'activité disponibles dans l'app OUT.
enum OUTActivityWidgetKind: String, CaseIterable, Codable, Hashable, Identifiable {
    case coursesAndMenu
    case cantineMenu
    case calendarUpcoming
    case liveTransfer
    case torrentDownloads
    case activityFeed
    case networkServer
    case localVault

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .coursesAndMenu: return "Cours + Menu du jour"
        case .cantineMenu: return "Menu du jour (Cantine)"
        case .calendarUpcoming: return "Agenda et cours"
        case .liveTransfer: return "Transfert FTP en direct"
        case .torrentDownloads: return "Téléchargements & Vidéos"
        case .activityFeed: return "Activités récentes"
        case .networkServer: return "Réseau et serveur FTP"
        case .localVault: return "Coffre local OUT"
        }
    }

    var subtitle: String {
        switch self {
        case .coursesAndMenu: return "Affiche ensemble vos prochains cours et le menu du jour"
        case .cantineMenu: return "Entrée, plat, accompagnement et dessert calibrés par l'IA"
        case .calendarUpcoming: return "Prochains cours Pronote, MBN et Calendrier iPhone"
        case .liveTransfer: return "Progression, débit, ETA et test écran verrouillé"
        case .torrentDownloads: return "Suivi des téléchargements P2P / Débrideur en cours"
        case .activityFeed: return "Historique des transferts, connexions et erreurs"
        case .networkServer: return "Wi-Fi local, VPN et état de session FTP"
        case .localVault: return "Nombre de fichiers, volume et dernier ajout"
        }
    }

    var symbolName: String {
        switch self {
        case .coursesAndMenu: return "rectangle.split.2x1.fill"
        case .cantineMenu: return "fork.knife"
        case .calendarUpcoming: return "calendar"
        case .liveTransfer: return "arrow.up.arrow.down.circle.fill"
        case .torrentDownloads: return "arrow.down.circle.fill"
        case .activityFeed: return "clock.arrow.circlepath"
        case .networkServer: return "wifi"
        case .localVault: return "internaldrive.fill"
        }
    }
}

/// Événement horodaté affiché dans le journal d'activité et les widgets OUT.
struct OUTActivityEventItem: Identifiable, Codable, Equatable, Hashable {
    enum Category: String, Codable, Hashable {
        case transferUpload
        case transferDownload
        case connection
        case vault
        case liveActivityTest
        case calendar
        case cantine
    }

    enum Status: String, Codable, Hashable {
        case running
        case completed
        case cancelled
        case failed
        case info

        var label: String {
            switch self {
            case .running: return "En cours"
            case .completed: return "Terminé"
            case .cancelled: return "Annulé"
            case .failed: return "Échec"
            case .info: return "Info"
            }
        }
    }

    let id: UUID
    let title: String
    let subtitle: String
    let detail: String?
    let timestamp: Date
    let category: Category
    let status: Status

    init(
        id: UUID = UUID(),
        title: String,
        subtitle: String,
        detail: String? = nil,
        timestamp: Date = Date(),
        category: Category,
        status: Status
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.timestamp = timestamp
        self.category = category
        self.status = status
    }

    var symbolName: String {
        switch status {
        case .failed:
            return "exclamationmark.triangle.fill"
        case .cancelled:
            return "xmark.circle.fill"
        case .running, .completed, .info:
            switch category {
            case .transferUpload:
                return "arrow.up.circle.fill"
            case .transferDownload:
                return "arrow.down.circle.fill"
            case .connection:
                return "server.rack"
            case .vault:
                return "folder.fill"
            case .liveActivityTest:
                return "iphone.gen3"
            case .calendar:
                return "calendar"
            case .cantine:
                return "fork.knife"
            }
        }
    }
}

/// Préférences complètes de personnalisation des widgets et Activités en direct.
struct OUTWidgetCustomization: Codable, Equatable {
    var orderedKinds: [OUTActivityWidgetKind] = OUTActivityWidgetKind.allCases
    var enabledKinds: [OUTActivityWidgetKind] = [
        .coursesAndMenu,
        .liveTransfer,
        .activityFeed,
        .networkServer,
        .localVault
    ]
    var homeDisplayMode: OUTWidgetHomeDisplayMode = .coursesAndCantine
    var accentTheme: OUTWidgetAccentTheme = .ocean
    var customPrimaryRGB: OUTWidgetRGBColor = .defaultPrimary
    var customSecondaryRGB: OUTWidgetRGBColor = .defaultSecondary
    var surfaceStyle: OUTWidgetSurfaceStyle = .frosted
    var density: OUTWidgetDensity = .standard
    var customTitle: String = ""
    var showSpeed: Bool = true
    var showETA: Bool = true
    var showServer: Bool = true
    var showQueue: Bool = true
    var showCantineStarterAndDessert: Bool = true
    var showCantineSchoolName: Bool = true
    var showCourseRoomAndSource: Bool = true
    var maxCoursesInWidget: Int = 3
    var maxHistoryCount: Int = 4
    var schemaVersion: Int = 3

    static let `default` = OUTWidgetCustomization()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        orderedKinds = try c.decodeIfPresent([OUTActivityWidgetKind].self, forKey: .orderedKinds) ?? OUTActivityWidgetKind.allCases
        enabledKinds = try c.decodeIfPresent([OUTActivityWidgetKind].self, forKey: .enabledKinds) ?? OUTActivityWidgetKind.allCases
        homeDisplayMode = try c.decodeIfPresent(OUTWidgetHomeDisplayMode.self, forKey: .homeDisplayMode) ?? .coursesAndCantine
        accentTheme = try c.decodeIfPresent(OUTWidgetAccentTheme.self, forKey: .accentTheme) ?? .ocean
        customPrimaryRGB = try c.decodeIfPresent(OUTWidgetRGBColor.self, forKey: .customPrimaryRGB) ?? .defaultPrimary
        customSecondaryRGB = try c.decodeIfPresent(OUTWidgetRGBColor.self, forKey: .customSecondaryRGB) ?? .defaultSecondary
        surfaceStyle = try c.decodeIfPresent(OUTWidgetSurfaceStyle.self, forKey: .surfaceStyle) ?? .frosted
        density = try c.decodeIfPresent(OUTWidgetDensity.self, forKey: .density) ?? .standard
        customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle) ?? ""
        showSpeed = try c.decodeIfPresent(Bool.self, forKey: .showSpeed) ?? true
        showETA = try c.decodeIfPresent(Bool.self, forKey: .showETA) ?? true
        showServer = try c.decodeIfPresent(Bool.self, forKey: .showServer) ?? true
        showQueue = try c.decodeIfPresent(Bool.self, forKey: .showQueue) ?? true
        showCantineStarterAndDessert = try c.decodeIfPresent(Bool.self, forKey: .showCantineStarterAndDessert) ?? true
        showCantineSchoolName = try c.decodeIfPresent(Bool.self, forKey: .showCantineSchoolName) ?? true
        showCourseRoomAndSource = try c.decodeIfPresent(Bool.self, forKey: .showCourseRoomAndSource) ?? true
        maxCoursesInWidget = try c.decodeIfPresent(Int.self, forKey: .maxCoursesInWidget) ?? 3
        maxHistoryCount = try c.decodeIfPresent(Int.self, forKey: .maxHistoryCount) ?? 4
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
    }

    var effectivePrimaryColor: Color {
        accentTheme == .custom ? customPrimaryRGB.swiftUIColor : accentTheme.primaryColor
    }

    var effectiveSecondaryColor: Color {
        accentTheme == .custom ? customSecondaryRGB.swiftUIColor : accentTheme.secondaryColor
    }

    var prefersLightForeground: Bool {
        surfaceStyle.isDarkAppearance
    }

    func isEnabled(_ kind: OUTActivityWidgetKind) -> Bool {
        enabledKinds.contains(kind)
    }

    mutating func setEnabled(_ kind: OUTActivityWidgetKind, _ enabled: Bool) {
        if enabled {
            if !enabledKinds.contains(kind) {
                enabledKinds.append(kind)
            }
        } else {
            enabledKinds.removeAll { $0 == kind }
        }
        normalizeKinds()
    }

    /// Liste ordonnée des widgets actuellement activés par l'utilisateur.
    var visibleOrderedKinds: [OUTActivityWidgetKind] {
        normalizedOrderedKinds.filter { enabledKinds.contains($0) }
    }

    /// Garantit la présence de tous les types de widgets connus sans doublon.
    var normalizedOrderedKinds: [OUTActivityWidgetKind] {
        var result: [OUTActivityWidgetKind] = []
        for kind in orderedKinds where !result.contains(kind) {
            result.append(kind)
        }
        for kind in OUTActivityWidgetKind.allCases where !result.contains(kind) {
            result.append(kind)
        }
        return result
    }

    mutating func normalizeKinds() {
        orderedKinds = normalizedOrderedKinds
        if schemaVersion < 2 {
            if !enabledKinds.contains(.calendarUpcoming) {
                enabledKinds.append(.calendarUpcoming)
            }
            schemaVersion = 2
        }
        if schemaVersion < 3 {
            if !enabledKinds.contains(.coursesAndMenu) {
                enabledKinds.insert(.coursesAndMenu, at: 0)
            }
            schemaVersion = 3
        }
        maxCoursesInWidget = min(max(maxCoursesInWidget, 1), 4)
        maxHistoryCount = min(max(maxHistoryCount, 2), 6)
    }
}

/// Résumé léger partagé vers les widgets écran d'accueil / écran verrouillé WidgetKit.
struct OUTWidgetSnapshot: Codable, Equatable {
    struct ActiveTransferSummary: Codable, Equatable {
        var filename: String
        var isUpload: Bool
        var serverLabel: String
        var progress: Double?
        var progressPercent: Int?
        var bytesText: String
        var speedText: String
        var etaText: String?
        var queueSummary: String?
    }

    struct UpcomingCalendarSummary: Identifiable, Codable, Equatable {
        var id: String
        var title: String
        var timeText: String
        var location: String?
        var sourceName: String
        var isHappeningNow: Bool
    }

    struct CantineTodaySummary: Codable, Equatable {
        var schoolName: String
        var dayLabel: String
        var mealPeriod: String
        var starter: String?
        var mainCourse: String
        var sideDish: String?
        var dairyOrCheese: String?
        var dessert: String?
        var updatedAt: Date
    }

    var updatedAt: Date
    var isFTPConnected: Bool
    var ftpServerLabel: String
    var wifiIPv4: String?
    var isVPNActive: Bool
    var localFilesCount: Int
    var localTotalSizeText: String
    var latestLocalFilename: String?
    var activeTransfer: ActiveTransferSummary?
    var recentEvents: [OUTActivityEventItem]
    var nextCalendarEvents: [UpcomingCalendarSummary] = []
    var todayMenu: CantineTodaySummary? = nil
    var torrentActiveDownloadsCount: Int = 0
    var latestTorrentDownloadName: String? = nil

    init(
        updatedAt: Date,
        isFTPConnected: Bool,
        ftpServerLabel: String,
        wifiIPv4: String?,
        isVPNActive: Bool,
        localFilesCount: Int,
        localTotalSizeText: String,
        latestLocalFilename: String?,
        activeTransfer: ActiveTransferSummary?,
        recentEvents: [OUTActivityEventItem],
        nextCalendarEvents: [UpcomingCalendarSummary] = [],
        todayMenu: CantineTodaySummary? = nil,
        torrentActiveDownloadsCount: Int = 0,
        latestTorrentDownloadName: String? = nil
    ) {
        self.updatedAt = updatedAt
        self.isFTPConnected = isFTPConnected
        self.ftpServerLabel = ftpServerLabel
        self.wifiIPv4 = wifiIPv4
        self.isVPNActive = isVPNActive
        self.localFilesCount = localFilesCount
        self.localTotalSizeText = localTotalSizeText
        self.latestLocalFilename = latestLocalFilename
        self.activeTransfer = activeTransfer
        self.recentEvents = recentEvents
        self.nextCalendarEvents = nextCalendarEvents
        self.todayMenu = todayMenu
        self.torrentActiveDownloadsCount = torrentActiveDownloadsCount
        self.latestTorrentDownloadName = latestTorrentDownloadName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        isFTPConnected = try c.decodeIfPresent(Bool.self, forKey: .isFTPConnected) ?? false
        ftpServerLabel = try c.decodeIfPresent(String.self, forKey: .ftpServerLabel) ?? "Prêt à connecter"
        wifiIPv4 = try c.decodeIfPresent(String.self, forKey: .wifiIPv4)
        isVPNActive = try c.decodeIfPresent(Bool.self, forKey: .isVPNActive) ?? false
        localFilesCount = try c.decodeIfPresent(Int.self, forKey: .localFilesCount) ?? 0
        localTotalSizeText = try c.decodeIfPresent(String.self, forKey: .localTotalSizeText) ?? "0 o"
        latestLocalFilename = try c.decodeIfPresent(String.self, forKey: .latestLocalFilename)
        activeTransfer = try c.decodeIfPresent(ActiveTransferSummary.self, forKey: .activeTransfer)
        recentEvents = try c.decodeIfPresent([OUTActivityEventItem].self, forKey: .recentEvents) ?? []
        nextCalendarEvents = try c.decodeIfPresent([UpcomingCalendarSummary].self, forKey: .nextCalendarEvents) ?? []
        todayMenu = try c.decodeIfPresent(CantineTodaySummary.self, forKey: .todayMenu)
        torrentActiveDownloadsCount = try c.decodeIfPresent(Int.self, forKey: .torrentActiveDownloadsCount) ?? 0
        latestTorrentDownloadName = try c.decodeIfPresent(String.self, forKey: .latestTorrentDownloadName)
    }

    static let placeholder = OUTWidgetSnapshot(
        updatedAt: Date(),
        isFTPConnected: false,
        ftpServerLabel: "Prêt à connecter",
        wifiIPv4: nil,
        isVPNActive: false,
        localFilesCount: 0,
        localTotalSizeText: "0 o",
        latestLocalFilename: nil,
        activeTransfer: nil,
        recentEvents: [],
        nextCalendarEvents: [],
        todayMenu: nil,
        torrentActiveDownloadsCount: 0,
        latestTorrentDownloadName: nil
    )
}

/// Stockage partagé défensif (UserDefaults standard + App Group optionnel sans bloquer les IPA sideloadés).
enum OUTWidgetSharedStorage {
    static let appGroupID = "group.com.out.app"
    static let customizationKey = "out_widget_customization_v1"
    static let eventsKey = "out_activity_events_v1"
    static let snapshotKey = "out_widget_snapshot_v1"

    static func loadCustomization() -> OUTWidgetCustomization {
        let data = UserDefaults.standard.data(forKey: customizationKey)
            ?? appGroupDefaults()?.data(forKey: customizationKey)
        guard let data,
              var decoded = try? JSONDecoder().decode(OUTWidgetCustomization.self, from: data) else {
            return .default
        }
        decoded.normalizeKinds()
        return decoded
    }

    static func saveCustomization(_ value: OUTWidgetCustomization) {
        var clean = value
        clean.normalizeKinds()
        guard let data = try? JSONEncoder().encode(clean) else { return }
        UserDefaults.standard.set(data, forKey: customizationKey)
        appGroupDefaults()?.set(data, forKey: customizationKey)
    }

    static func loadEvents() -> [OUTActivityEventItem] {
        let data = UserDefaults.standard.data(forKey: eventsKey)
            ?? appGroupDefaults()?.data(forKey: eventsKey)
        guard let data,
              let decoded = try? JSONDecoder().decode([OUTActivityEventItem].self, from: data) else {
            return []
        }
        return decoded
    }

    static func saveEvents(_ events: [OUTActivityEventItem]) {
        guard let data = try? JSONEncoder().encode(events) else { return }
        UserDefaults.standard.set(data, forKey: eventsKey)
        appGroupDefaults()?.set(data, forKey: eventsKey)
    }

    static func loadSnapshot() -> OUTWidgetSnapshot {
        let data = appGroupDefaults()?.data(forKey: snapshotKey)
            ?? UserDefaults.standard.data(forKey: snapshotKey)
        guard let data,
              let decoded = try? JSONDecoder().decode(OUTWidgetSnapshot.self, from: data) else {
            return .placeholder
        }
        return decoded
    }

    static func saveSnapshot(_ snapshot: OUTWidgetSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults.standard.set(data, forKey: snapshotKey)
        appGroupDefaults()?.set(data, forKey: snapshotKey)
    }

    private static func appGroupDefaults() -> UserDefaults? {
        UserDefaults(suiteName: appGroupID)
    }
}
