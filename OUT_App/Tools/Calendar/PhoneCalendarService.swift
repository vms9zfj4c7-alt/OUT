@preconcurrency import EventKit
import Foundation
import UIKit

/// Erreurs liées à la connexion et l'écriture dans l'application Calendrier iPhone (EventKit).
enum PhoneCalendarError: LocalizedError {
    case permissionDenied
    case noWritableCalendar
    case calendarCreationFailed
    case saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "L'accès au calendrier de l'iPhone est requis. Activez-le dans Réglages > OUT."
        case .noWritableCalendar:
            return "Aucun calendrier modifiable trouvé sur cet iPhone (vérifiez iCloud ou Sur mon iPhone)."
        case .calendarCreationFailed:
            return "Impossible de créer un calendrier dédié dans l'app Calendrier."
        case .saveFailed(let detail):
            return "Échec d'enregistrement dans le calendrier iPhone : \(detail)"
        }
    }
}

/// Service EventKit connectant OUT au calendrier natif de l'iPhone (lecture, ajout et synchro sans doublon).
@MainActor
final class PhoneCalendarService {
    private let store = EKEventStore()
    private let syncedMapKey = "out_calendar_ek_synced_map_v1"

    func currentAuthStatus() -> PhoneCalendarAuthStatus {
        let raw = EKEventStore.authorizationStatus(for: .event)
        #if compiler(>=5.9)
        if #available(iOS 17.0, *) {
            switch raw {
            case .notDetermined: return .notDetermined
            case .fullAccess: return .authorized
            case .writeOnly: return .writeOnly
            case .denied: return .denied
            case .restricted: return .restricted
            @unknown default: return .denied
            }
        }
        #endif
        switch raw {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        default: return .denied
        }
    }

    func requestAccess() async -> PhoneCalendarAuthStatus {
        let current = currentAuthStatus()
        if current == .authorized {
            return .authorized
        }

        let ekStore = self.store
        #if compiler(>=5.9)
        if #available(iOS 17.0, *) {
            _ = try? await ekStore.requestFullAccessToEvents()
            return currentAuthStatus()
        }
        #endif

        _ = await Self.requestLegacyAccess(store: ekStore)
        return currentAuthStatus()
    }

    private static func requestLegacyAccess(store: EKEventStore) async -> Bool {
        await withCheckedContinuation { continuation in
            store.requestAccess(to: .event) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }

    func fetchPhoneCalendars() -> [PhoneCalendarInfo] {
        guard currentAuthStatus().canReadEvents else { return [] }
        return store.calendars(for: .event)
            .map { cal in
                let rgb = extractRGB(from: cal.cgColor)
                return PhoneCalendarInfo(
                    id: cal.calendarIdentifier,
                    title: cal.title,
                    sourceTitle: cal.source?.title ?? "iPhone",
                    red: rgb.red,
                    green: rgb.green,
                    blue: rgb.blue,
                    allowsContentModifications: cal.allowsContentModifications
                )
            }
            .sorted { lhs, rhs in
                if lhs.allowsContentModifications != rhs.allowsContentModifications {
                    return lhs.allowsContentModifications && !rhs.allowsContentModifications
                }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
    }

    func fetchEvents(
        daysBack: Int = 14,
        daysForward: Int = 90,
        selectedCalendarIDs: Set<String>?
    ) -> [CalendarUnifiedEvent] {
        guard currentAuthStatus().canReadEvents else { return [] }
        let allCalendars = store.calendars(for: .event)
        let targetCalendars: [EKCalendar]
        if let selectedCalendarIDs {
            targetCalendars = allCalendars.filter { selectedCalendarIDs.contains($0.calendarIdentifier) }
        } else {
            targetCalendars = allCalendars
        }
        guard !targetCalendars.isEmpty else { return [] }

        let now = Date()
        let start = Calendar.current.date(byAdding: .day, value: -daysBack, to: now) ?? now
        let end = Calendar.current.date(byAdding: .day, value: daysForward, to: now) ?? now
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: targetCalendars)

        return store.events(matching: predicate)
            .map { ev in
                let cal = ev.calendar
                let rgb = extractRGB(from: cal?.cgColor)
                let calID = cal?.calendarIdentifier ?? "iphone"
                let calTitle = cal?.title ?? "Calendrier iPhone"
                let uid = ev.eventIdentifier ?? "\(ev.title ?? "evt")_\(Int(ev.startDate.timeIntervalSince1970))"
                let stableID = "ek::\(calID)::\(uid)::\(Int(ev.startDate.timeIntervalSince1970))"
                let evTitle = (ev.title?.isEmpty == false ? ev.title : nil) ?? "Événement"
                let evLocation = (ev.location?.isEmpty == false ? ev.location : nil)
                let evNotes = (ev.notes?.isEmpty == false ? ev.notes : nil)
                let classification = CalendarStatusClassifier.classify(
                    statusRaw: ev.status == .canceled ? "CANCELLED" : nil,
                    categoriesRaw: nil,
                    title: evTitle,
                    notes: evNotes,
                    location: evLocation
                )

                return CalendarUnifiedEvent(
                    id: stableID,
                    uid: ev.eventIdentifier,
                    title: evTitle,
                    startDate: ev.startDate,
                    endDate: ev.endDate,
                    isAllDay: ev.isAllDay,
                    location: evLocation,
                    notes: evNotes,
                    isCancelled: classification.isCancelled,
                    modificationKind: classification.kind,
                    absenceReason: classification.reason,
                    mergedSources: [],
                    source: .phone(
                        calendarID: calID,
                        calendarTitle: calTitle,
                        red: rgb.red,
                        green: rgb.green,
                        blue: rgb.blue,
                        isEditable: cal?.allowsContentModifications ?? false
                    )
                )
            }
            .sorted { $0.startDate < $1.startDate }
    }

    func syncServiceToPhoneCalendar(_ service: CalendarServiceAccount) throws -> (syncedCount: Int, calendarID: String) {
        let auth = currentAuthStatus()
        guard auth.canWriteEvents else {
            throw PhoneCalendarError.permissionDenied
        }

        let targetCalendar = try resolveOrCreateCalendar(for: service)
        let now = Date()
        let windowStart = Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now
        let windowEnd = Calendar.current.date(byAdding: .day, value: 120, to: now) ?? now

        let serviceEvents = service.cachedEvents.filter { ev in
            ev.endDate >= windowStart && ev.startDate <= windowEnd && !ev.isCancelled
        }

        var map = loadSyncedMap()
        let servicePrefix = "\(service.id.uuidString)::"
        var activeKeys: Set<String> = []
        var savedCount = 0

        for ev in serviceEvents {
            let syncKey = "\(servicePrefix)\(ev.uid ?? ev.id)"
            activeKeys.insert(syncKey)

            let ekEvent: EKEvent
            if let existingID = map[syncKey],
               let existing = store.event(withIdentifier: existingID),
               existing.calendar?.calendarIdentifier == targetCalendar.calendarIdentifier {
                ekEvent = existing
            } else {
                ekEvent = EKEvent(eventStore: store)
                ekEvent.calendar = targetCalendar
            }

            ekEvent.title = ev.title
            ekEvent.startDate = ev.startDate
            ekEvent.endDate = ev.endDate > ev.startDate ? ev.endDate : ev.startDate.addingTimeInterval(3600)
            ekEvent.isAllDay = ev.isAllDay
            ekEvent.location = ev.location
            ekEvent.notes = [ev.notes, "Synchronisé via OUT (\(service.name))"]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")

            do {
                try store.save(ekEvent, span: .thisEvent, commit: false)
                if let newID = ekEvent.eventIdentifier {
                    map[syncKey] = newID
                }
                savedCount += 1
            } catch {
                throw PhoneCalendarError.saveFailed(error.localizedDescription)
            }
        }

        // Supprime les anciens cours/événements disparus du flux pour éviter les doublons fantômes
        for (key, identifier) in map where key.hasPrefix(servicePrefix) && !activeKeys.contains(key) {
            if let obsolete = store.event(withIdentifier: identifier),
               obsolete.calendar?.calendarIdentifier == targetCalendar.calendarIdentifier {
                try? store.remove(obsolete, span: .thisEvent, commit: false)
            }
            map.removeValue(forKey: key)
        }

        do {
            try store.commit()
        } catch {
            throw PhoneCalendarError.saveFailed(error.localizedDescription)
        }

        saveSyncedMap(map)
        return (savedCount, targetCalendar.calendarIdentifier)
    }

    func saveSingleEvent(
        title: String,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool,
        location: String?,
        notes: String?,
        calendarID: String?
    ) throws -> String {
        guard currentAuthStatus().canWriteEvents else {
            throw PhoneCalendarError.permissionDenied
        }

        let target: EKCalendar
        if let calendarID,
           let matched = store.calendar(withIdentifier: calendarID),
           matched.allowsContentModifications {
            target = matched
        } else if let def = store.defaultCalendarForNewEvents, def.allowsContentModifications {
            target = def
        } else if let firstWritable = store.calendars(for: .event).first(where: { $0.allowsContentModifications }) {
            target = firstWritable
        } else {
            throw PhoneCalendarError.noWritableCalendar
        }

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let ekEvent = EKEvent(eventStore: store)
        ekEvent.calendar = target
        ekEvent.title = cleanTitle.isEmpty ? "Événement OUT" : cleanTitle
        ekEvent.isAllDay = isAllDay
        ekEvent.startDate = startDate
        ekEvent.endDate = isAllDay
            ? max(endDate, startDate)
            : (endDate > startDate ? endDate : startDate.addingTimeInterval(3600))
        ekEvent.location = location?.trimmingCharacters(in: .whitespacesAndNewlines)
        ekEvent.notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            try store.save(ekEvent, span: .thisEvent, commit: true)
            return target.title
        } catch {
            throw PhoneCalendarError.saveFailed(error.localizedDescription)
        }
    }

    func deletePhoneEvent(eventIdentifier: String) throws {
        guard currentAuthStatus().canWriteEvents else {
            throw PhoneCalendarError.permissionDenied
        }
        guard let event = store.event(withIdentifier: eventIdentifier),
              event.calendar?.allowsContentModifications == true else {
            return
        }
        do {
            try store.remove(event, span: .thisEvent, commit: true)
        } catch {
            throw PhoneCalendarError.saveFailed(error.localizedDescription)
        }
    }

    private func resolveOrCreateCalendar(for service: CalendarServiceAccount) throws -> EKCalendar {
        if let existingID = service.targetPhoneCalendarID,
           let existing = store.calendar(withIdentifier: existingID),
           existing.allowsContentModifications {
            return existing
        }

        let desiredTitle = "OUT - \(service.name)"
        if let byTitle = store.calendars(for: .event).first(where: {
            $0.title == desiredTitle && $0.allowsContentModifications
        }) {
            return byTitle
        }

        let writableSources: [EKSource] = {
            var candidates: [EKSource] = []
            if let defSource = store.defaultCalendarForNewEvents?.source {
                candidates.append(defSource)
            }
            for src in store.sources where src.sourceType == .calDAV || src.sourceType == .local {
                if !candidates.contains(where: { $0.sourceIdentifier == src.sourceIdentifier }) {
                    candidates.append(src)
                }
            }
            return candidates
        }()

        for source in writableSources {
            let newCal = EKCalendar(for: .event, eventStore: store)
            newCal.title = desiredTitle
            newCal.source = source
            let rgb = service.color.rgb
            newCal.cgColor = UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1.0).cgColor
            if (try? store.saveCalendar(newCal, commit: true)) != nil {
                return newCal
            }
        }

        if let def = store.defaultCalendarForNewEvents, def.allowsContentModifications {
            return def
        }
        if let fallback = store.calendars(for: .event).first(where: { $0.allowsContentModifications }) {
            return fallback
        }
        throw PhoneCalendarError.noWritableCalendar
    }

    private func extractRGB(from cgColor: CGColor?) -> (red: Double, green: Double, blue: Double) {
        guard let cgColor else { return (0.08, 0.48, 0.96) }
        let ui = UIColor(cgColor: cgColor)
        var r: CGFloat = 0.08
        var g: CGFloat = 0.48
        var b: CGFloat = 0.96
        var a: CGFloat = 1.0
        if ui.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return (Double(r), Double(g), Double(b))
        }
        return (0.08, 0.48, 0.96)
    }

    private func loadSyncedMap() -> [String: String] {
        (UserDefaults.standard.dictionary(forKey: syncedMapKey) as? [String: String]) ?? [:]
    }

    private func saveSyncedMap(_ map: [String: String]) {
        UserDefaults.standard.set(map, forKey: syncedMapKey)
    }
}
