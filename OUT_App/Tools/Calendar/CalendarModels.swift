import Foundation
import SwiftUI

/// Services compatibles avec l'outil Calendrier OUT (flux iCal / webcal / .ics).
enum CalendarServiceProvider: String, CaseIterable, Codable, Identifiable, Hashable {
    case pronote
    case monBureauNumerique
    case ecoleDirecte
    case university
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pronote: return "Pronote"
        case .monBureauNumerique: return "Mon Bureau Numérique"
        case .ecoleDirecte: return "ÉcoleDirecte / ENT"
        case .university: return "Université (ADE / Celcat)"
        case .custom: return "Autre / Lien iCal"
        }
    }

    var defaultServiceName: String {
        switch self {
        case .pronote: return "Pronote"
        case .monBureauNumerique: return "Mon Bureau Numérique"
        case .ecoleDirecte: return "ÉcoleDirecte"
        case .university: return "Emploi du temps Fac"
        case .custom: return "Agenda iCal"
        }
    }

    var symbolName: String {
        switch self {
        case .pronote: return "graduationcap.fill"
        case .monBureauNumerique: return "books.vertical.fill"
        case .ecoleDirecte: return "building.columns.fill"
        case .university: return "calendar.badge.clock"
        case .custom: return "link.circle.fill"
        }
    }

    var defaultColor: CalendarColorToken {
        switch self {
        case .pronote: return .blue
        case .monBureauNumerique: return .teal
        case .ecoleDirecte: return .indigo
        case .university: return .purple
        case .custom: return .orange
        }
    }

    var urlPlaceholder: String {
        switch self {
        case .pronote: return "https://.../ical/... ou webcal://..."
        case .monBureauNumerique: return "https://.../cal/...ics ou webcal://..."
        case .ecoleDirecte: return "https://.../agenda.ics"
        case .university: return "https://.../ADECal.jsp?...ics"
        case .custom: return "https://...ics ou webcal://..."
        }
    }

    var setupHint: String {
        switch self {
        case .pronote:
            return "Scanne directement le QR code mobile depuis Pronote (Compte / App mobile) ou colle le lien iCal (.ics / webcal://)."
        case .monBureauNumerique:
            return "Dans Mon Bureau Numérique (ENT), va dans Agenda > Synchronisation / Exporter iCal et copie l'URL de l'agenda."
        case .ecoleDirecte:
            return "Copie l'URL iCalendar (.ics / webcal://) proposée dans l'emploi du temps de ton établissement."
        case .university:
            return "Colle l'URL d'export iCal générée depuis ADE, Celcat ou ton ENT universitaire."
        case .custom:
            return "Colle n'importe quel lien iCal (Google Agenda, Nextcloud, iCloud, Outlook) ou importe directement un fichier .ics local."
        }
    }
}

/// Couleurs disponibles pour identifier visuellement chaque service.
enum CalendarColorToken: String, CaseIterable, Codable, Identifiable, Hashable {
    case blue
    case teal
    case indigo
    case purple
    case orange
    case red
    case green
    case slate

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .blue: return "Bleu"
        case .teal: return "Turquoise"
        case .indigo: return "Indigo"
        case .purple: return "Violet"
        case .orange: return "Orange"
        case .red: return "Rouge"
        case .green: return "Vert"
        case .slate: return "Ardoise"
        }
    }

    var rgb: (red: Double, green: Double, blue: Double) {
        switch self {
        case .blue: return (0.08, 0.48, 0.96)
        case .teal: return (0.12, 0.68, 0.68)
        case .indigo: return (0.35, 0.34, 0.88)
        case .purple: return (0.58, 0.30, 0.88)
        case .orange: return (0.94, 0.50, 0.14)
        case .red: return (0.90, 0.25, 0.30)
        case .green: return (0.14, 0.70, 0.42)
        case .slate: return (0.42, 0.48, 0.56)
        }
    }

    var color: Color {
        let c = rgb
        return Color(red: c.red, green: c.green, blue: c.blue)
    }
}

/// Service calendrier externe configuré par l'utilisateur (Pronote, MBN, iCal, fichier .ics).
struct CalendarServiceAccount: Identifiable, Codable, Equatable, Hashable {
    let id: UUID
    var name: String
    var provider: CalendarServiceProvider
    var feedURLString: String
    var pronoteRootURLString: String?
    var pronoteAccountTypeID: Int?
    var pronoteUsername: String?
    var pronoteDeviceUUID: String?
    var color: CalendarColorToken
    var isEnabled: Bool
    var syncToPhoneCalendar: Bool
    var targetPhoneCalendarID: String?
    var lastSyncDate: Date?
    var lastError: String?
    var cachedEvents: [CalendarUnifiedEvent]

    init(
        id: UUID = UUID(),
        name: String,
        provider: CalendarServiceProvider,
        feedURLString: String = "",
        pronoteRootURLString: String? = nil,
        pronoteAccountTypeID: Int? = nil,
        pronoteUsername: String? = nil,
        pronoteDeviceUUID: String? = nil,
        color: CalendarColorToken? = nil,
        isEnabled: Bool = true,
        syncToPhoneCalendar: Bool = false,
        targetPhoneCalendarID: String? = nil,
        lastSyncDate: Date? = nil,
        lastError: String? = nil,
        cachedEvents: [CalendarUnifiedEvent] = []
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.feedURLString = feedURLString
        self.pronoteRootURLString = pronoteRootURLString
        self.pronoteAccountTypeID = pronoteAccountTypeID
        self.pronoteUsername = pronoteUsername
        self.pronoteDeviceUUID = pronoteDeviceUUID
        self.color = color ?? provider.defaultColor
        self.isEnabled = isEnabled
        self.syncToPhoneCalendar = syncToPhoneCalendar
        self.targetPhoneCalendarID = targetPhoneCalendarID
        self.lastSyncDate = lastSyncDate
        self.lastError = lastError
        self.cachedEvents = cachedEvents
    }

    var hasRemoteFeed: Bool {
        normalizedHTTPURL != nil
    }

    var usesPronoteQRToken: Bool {
        provider == .pronote
            && !(pronoteRootURLString ?? "").isEmpty
            && !(pronoteUsername ?? "").isEmpty
            && !(pronoteDeviceUUID ?? "").isEmpty
    }

    var canRefresh: Bool {
        hasRemoteFeed || usesPronoteQRToken
    }

    /// Convertit automatiquement les liens `webcal://` ou `webcals://` en `https://` téléchargeable.
    var normalizedHTTPURL: URL? {
        let trimmed = feedURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let adjusted: String
        if trimmed.lowercased().hasPrefix("webcal://") {
            adjusted = "https://" + trimmed.dropFirst("webcal://".count)
        } else if trimmed.lowercased().hasPrefix("webcals://") {
            adjusted = "https://" + trimmed.dropFirst("webcals://".count)
        } else {
            adjusted = trimmed
        }
        guard let url = URL(string: adjusted),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return nil
        }
        return url
    }
}

/// Origine d'un événement affiché dans OUT (service externe ou calendrier natif iPhone).
enum CalendarEventSource: Codable, Equatable, Hashable {
    case service(
        serviceID: UUID,
        serviceName: String,
        provider: CalendarServiceProvider,
        color: CalendarColorToken
    )
    case phone(
        calendarID: String,
        calendarTitle: String,
        red: Double,
        green: Double,
        blue: Double,
        isEditable: Bool
    )

    var displayLabel: String {
        switch self {
        case .service(_, let name, _, _):
            return name
        case .phone(_, let title, _, _, _, _):
            return title
        }
    }

    var symbolName: String {
        switch self {
        case .service(_, _, let provider, _):
            return provider.symbolName
        case .phone:
            return "iphone.gen3"
        }
    }

    var accentColor: Color {
        switch self {
        case .service(_, _, _, let token):
            return token.color
        case .phone(_, _, let r, let g, let b, _):
            return Color(red: r, green: g, blue: b)
        }
    }

    var isPhoneSource: Bool {
        if case .phone = self { return true }
        return false
    }
}

/// Type de modification détectée sur un cours ou événement (absence prof, annulation, changement de salle).
enum CalendarModificationKind: String, Codable, Equatable, Hashable {
    case none
    case cancelledOrTeacherAbsent
    case modifiedOrRoomChanged
}

/// Modèle unifié d'événement/cours pour Pronote, MBN, flux iCal et EventKit iPhone.
struct CalendarUnifiedEvent: Identifiable, Codable, Equatable, Hashable {
    let id: String
    let uid: String?
    let title: String
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
    let location: String?
    let notes: String?
    let isCancelled: Bool
    let modificationKind: CalendarModificationKind
    let absenceReason: String?
    let mergedSources: [String]
    let source: CalendarEventSource

    init(
        id: String,
        uid: String?,
        title: String,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool,
        location: String?,
        notes: String?,
        isCancelled: Bool,
        modificationKind: CalendarModificationKind? = nil,
        absenceReason: String? = nil,
        mergedSources: [String] = [],
        source: CalendarEventSource
    ) {
        self.id = id
        self.uid = uid
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.isAllDay = isAllDay
        self.location = location
        self.notes = notes
        self.isCancelled = isCancelled
        self.modificationKind = modificationKind ?? (isCancelled ? .cancelledOrTeacherAbsent : .none)
        self.absenceReason = absenceReason
        self.mergedSources = mergedSources
        self.source = source
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        uid = try c.decodeIfPresent(String.self, forKey: .uid)
        title = try c.decode(String.self, forKey: .title)
        startDate = try c.decode(Date.self, forKey: .startDate)
        endDate = try c.decode(Date.self, forKey: .endDate)
        isAllDay = try c.decodeIfPresent(Bool.self, forKey: .isAllDay) ?? false
        location = try c.decodeIfPresent(String.self, forKey: .location)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        isCancelled = try c.decodeIfPresent(Bool.self, forKey: .isCancelled) ?? false
        modificationKind = try c.decodeIfPresent(CalendarModificationKind.self, forKey: .modificationKind)
            ?? (isCancelled ? .cancelledOrTeacherAbsent : .none)
        absenceReason = try c.decodeIfPresent(String.self, forKey: .absenceReason)
        mergedSources = try c.decodeIfPresent([String].self, forKey: .mergedSources) ?? []
        source = try c.decode(CalendarEventSource.self, forKey: .source)
    }

    var isHappeningNow: Bool {
        let now = Date()
        return startDate <= now && endDate >= now
    }

    var shortStartTime: String {
        isAllDay ? "Journée" : Self.hourFormatter.string(from: startDate)
    }

    var shortEndTime: String {
        isAllDay ? "" : Self.hourFormatter.string(from: endDate)
    }

    var formattedTimeRange: String {
        if isAllDay {
            return "Toute la journée"
        }
        return "\(Self.hourFormatter.string(from: startDate)) - \(Self.hourFormatter.string(from: endDate))"
    }

    var formattedDayHeader: String {
        Self.dayHeaderFormatter.string(from: startDate).capitalized
    }

    private static let hourFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let dayHeaderFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "EEEE d MMMM"
        return f
    }()
}

/// Informations sur un calendrier configuré dans l'application Calendrier de l'iPhone.
struct PhoneCalendarInfo: Identifiable, Equatable, Hashable {
    let id: String
    let title: String
    let sourceTitle: String
    let red: Double
    let green: Double
    let blue: Double
    let allowsContentModifications: Bool

    var color: Color {
        Color(red: red, green: green, blue: blue)
    }
}

/// État d'autorisation iOS pour l'accès au calendrier du téléphone (EventKit).
enum PhoneCalendarAuthStatus: Equatable {
    case notDetermined
    case authorized
    case writeOnly
    case denied
    case restricted

    var canReadEvents: Bool {
        self == .authorized
    }

    var canWriteEvents: Bool {
        self == .authorized || self == .writeOnly
    }

    var statusLabel: String {
        switch self {
        case .notDetermined: return "Non connecté"
        case .authorized: return "Connecté (lecture et synchro)"
        case .writeOnly: return "Écriture seule (autorisez l'accès complet dans Réglages)"
        case .denied: return "Accès refusé dans Réglages"
        case .restricted: return "Restreint par l'appareil"
        }
    }
}

/// Mode d'affichage de l'outil Calendrier OUT.
enum CalendarViewMode: String, CaseIterable, Identifiable {
    case table
    case day
    case upcoming

    var id: String { rawValue }

    var label: String {
        switch self {
        case .table: return "Tableau"
        case .day: return "Par jour"
        case .upcoming: return "À venir"
        }
    }
}
