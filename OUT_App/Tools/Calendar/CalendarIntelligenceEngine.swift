@preconcurrency import EventKit
import Foundation

/// Classificateur intelligent des absences professeurs, cours annulés et changements de salle.
enum CalendarStatusClassifier {
    static func normalize(_ text: String) -> String {
        text
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            .lowercased()
    }

    static func classify(
        statusRaw: String?,
        categoriesRaw: String?,
        title: String,
        notes: String?,
        location: String?
    ) -> (isCancelled: Bool, kind: CalendarModificationKind, reason: String?) {
        if statusRaw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "CANCELLED" {
            return (true, .cancelledOrTeacherAbsent, detectAbsenceReason(in: "\(title) \(notes ?? "") \(categoriesRaw ?? "")") ?? "Séance annulée")
        }

        let corpus = normalize([title, notes ?? "", categoriesRaw ?? "", location ?? ""].joined(separator: " | "))
        if corpus.contains("non annule") || corpus.contains("pas annule") || corpus.contains("cours maintenu") {
            return (false, .none, nil)
        }

        if let reason = detectAbsenceReason(in: corpus) {
            return (true, .cancelledOrTeacherAbsent, reason)
        }

        let modMarkers = [
            "changement de salle",
            "salle modifiee",
            "remplacement",
            "professeur remplacant",
            "prof remplacant",
            "cours deplace",
            "seance deplacee",
            "horaire modifie"
        ]
        for marker in modMarkers where corpus.contains(marker) {
            return (false, .modifiedOrRoomChanged, "Séance modifiée")
        }

        return (false, .none, nil)
    }

    private static func detectAbsenceReason(in normalizedCorpus: String) -> String? {
        let corpus = normalize(normalizedCorpus)
        let teacherAbsentPatterns = [
            "prof. absent",
            "prof absent",
            "professeur absent",
            "enseignant absent",
            "absence prof",
            "absence du prof",
            "absence enseignant",
            "intervenant absent",
            "formateur absent",
            "absent(e)"
        ]
        for p in teacherAbsentPatterns where corpus.contains(p) {
            return "Prof. absent"
        }

        let cancelledPatterns = [
            "cours annule",
            "seance annulee",
            "evenement annule",
            "[annule]",
            "(annule)",
            "annule :",
            "annule -",
            "seance supprimee",
            "cours supprime",
            "pas de cours",
            "exempte",
            "dispense"
        ]
        for p in cancelledPatterns where corpus.contains(p) {
            return "Cours annulé"
        }

        if corpus.contains("ferie") || corpus.contains("vacances scolaire") {
            return "Jour chômé / Vacances"
        }

        return nil
    }
}

/// Moteur de déduplication multi-calendriers (Pronote, MBN, iPhone) et détection des conflits.
enum CalendarDeduplicator {
    struct Result: Equatable {
        let visibleEvents: [CalendarUnifiedEvent]
        let duplicateCount: Int
        let conflictEventIDs: Set<String>
    }

    static func process(_ events: [CalendarUnifiedEvent], hideDuplicates: Bool = true) -> Result {
        guard !events.isEmpty else {
            return Result(visibleEvents: [], duplicateCount: 0, conflictEventIDs: [])
        }

        let sorted = events.sorted { lhs, rhs in
            if lhs.startDate != rhs.startDate {
                return lhs.startDate < rhs.startDate
            }
            return priorityScore(lhs) > priorityScore(rhs)
        }

        guard hideDuplicates else {
            let conflicts = detectConflicts(in: sorted)
            return Result(visibleEvents: sorted, duplicateCount: 0, conflictEventIDs: conflicts)
        }

        var kept: [CalendarUnifiedEvent] = []
        var hiddenDuplicates = 0

        for candidate in sorted {
            if let matchIdx = kept.firstIndex(where: { areDuplicates($0, candidate) }) {
                kept[matchIdx] = mergeEvents(kept[matchIdx], candidate)
                hiddenDuplicates += 1
            } else {
                kept.append(candidate)
            }
        }

        let finalSorted = kept.sorted { $0.startDate < $1.startDate }
        let conflicts = detectConflicts(in: finalSorted)
        return Result(visibleEvents: finalSorted, duplicateCount: hiddenDuplicates, conflictEventIDs: conflicts)
    }

    private static func areDuplicates(_ a: CalendarUnifiedEvent, _ b: CalendarUnifiedEvent) -> Bool {
        if a.isAllDay != b.isAllDay {
            return false
        }
        if a.isAllDay && b.isAllDay {
            guard Calendar.current.isDate(a.startDate, inSameDayAs: b.startDate) else { return false }
        } else {
            let startDiff = abs(a.startDate.timeIntervalSince(b.startDate))
            let endDiff = abs(a.endDate.timeIntervalSince(b.endDate))
            guard startDiff <= 180 && endDiff <= 180 else { return false }
        }

        let normA = canonicalTitle(a.title)
        let normB = canonicalTitle(b.title)
        if normA.isEmpty || normB.isEmpty {
            return false
        }
        if normA == normB {
            return true
        }
        if normA.count >= 4 && normB.count >= 4 && (normA.contains(normB) || normB.contains(normA)) {
            return true
        }

        let tokensA = Set(normA.split(separator: " ").map(String.init).filter { $0.count >= 2 })
        let tokensB = Set(normB.split(separator: " ").map(String.init).filter { $0.count >= 2 })
        guard !tokensA.isEmpty && !tokensB.isEmpty else { return false }
        let intersection = tokensA.intersection(tokensB).count
        let union = tokensA.union(tokensB).count
        guard union > 0 else { return false }
        return Double(intersection) / Double(union) >= 0.65
    }

    private static func mergeEvents(_ primary: CalendarUnifiedEvent, _ secondary: CalendarUnifiedEvent) -> CalendarUnifiedEvent {
        let winner = priorityScore(primary) >= priorityScore(secondary) ? primary : secondary
        let other = (winner.id == primary.id) ? secondary : primary

        let combinedCancelled = winner.isCancelled || other.isCancelled
        let combinedModKind: CalendarModificationKind = {
            if combinedCancelled { return .cancelledOrTeacherAbsent }
            if winner.modificationKind == .modifiedOrRoomChanged || other.modificationKind == .modifiedOrRoomChanged {
                return .modifiedOrRoomChanged
            }
            return .none
        }()
        let combinedReason = winner.absenceReason ?? other.absenceReason
        let combinedLocation = (winner.location?.isEmpty == false) ? winner.location : other.location
        let combinedNotes: String? = {
            let wNotes = winner.notes ?? ""
            let oNotes = other.notes ?? ""
            if wNotes.count >= oNotes.count {
                return wNotes.isEmpty ? nil : wNotes
            }
            return oNotes.isEmpty ? nil : oNotes
        }()

        var sources = winner.mergedSources
        if sources.isEmpty {
            sources.append(winner.source.displayLabel)
        }
        for s in (other.mergedSources.isEmpty ? [other.source.displayLabel] : other.mergedSources) {
            if !sources.contains(s) {
                sources.append(s)
            }
        }

        return CalendarUnifiedEvent(
            id: winner.id,
            uid: winner.uid ?? other.uid,
            title: cleanDisplayTitle(from: winner.title, fallback: other.title),
            startDate: winner.startDate,
            endDate: winner.endDate,
            isAllDay: winner.isAllDay,
            location: combinedLocation,
            notes: combinedNotes,
            isCancelled: combinedCancelled,
            modificationKind: combinedModKind,
            absenceReason: combinedReason,
            mergedSources: sources.count > 1 ? sources : [],
            source: winner.source
        )
    }

    private static func priorityScore(_ event: CalendarUnifiedEvent) -> Int {
        var score = 0
        if event.isCancelled { score += 100 }
        if event.modificationKind != .none { score += 40 }
        if !event.source.isPhoneSource { score += 50 }
        if let loc = event.location, !loc.isEmpty { score += 10 }
        if let notes = event.notes, !notes.isEmpty { score += 5 }
        return score
    }

    private static func canonicalTitle(_ raw: String) -> String {
        var text = CalendarStatusClassifier.normalize(raw)
        let stripTokens = [
            "[annule]", "(annule)", "cours annule :", "cours annule -", "cours annule",
            "prof. absent :", "prof. absent -", "prof absent :", "prof absent -", "prof absent",
            "professeur absent", "seance supprimee", "remplacement :"
        ]
        for token in stripTokens {
            text = text.replacingOccurrences(of: token, with: " ")
        }
        let cleaned = text.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(cleaned)
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
    }

    private static func cleanDisplayTitle(from primary: String, fallback: String) -> String {
        let normP = canonicalTitle(primary)
        let normF = canonicalTitle(fallback)
        if normP.isEmpty && !normF.isEmpty {
            return fallback
        }
        return primary
    }

    private static func detectConflicts(in events: [CalendarUnifiedEvent]) -> Set<String> {
        let activeTimed = events.filter { !$0.isAllDay && !$0.isCancelled }
        var conflicts: Set<String> = []
        guard activeTimed.count > 1 else { return conflicts }

        for i in 0..<(activeTimed.count - 1) {
            let a = activeTimed[i]
            for j in (i + 1)..<activeTimed.count {
                let b = activeTimed[j]
                if b.startDate >= a.endDate {
                    break
                }
                let overlap = min(a.endDate, b.endDate).timeIntervalSince(max(a.startDate, b.startDate))
                if overlap >= 300 && !areDuplicates(a, b) {
                    conflicts.insert(a.id)
                    conflicts.insert(b.id)
                }
            }
        }
        return conflicts
    }
}

/// Résultat d'analyse sur une plage horaire précise ("de telle heure à telle heure").
struct ScheduleRangeAnalysis: Equatable {
    let rangeStart: Date
    let rangeEnd: Date
    let allMatchingEvents: [CalendarUnifiedEvent]
    let activeEvents: [CalendarUnifiedEvent]
    let cancelledOrAbsentEvents: [CalendarUnifiedEvent]
    let modifiedEvents: [CalendarUnifiedEvent]

    var hasClass: Bool { !activeEvents.isEmpty }
    var hasTeacherAbsence: Bool { !cancelledOrAbsentEvents.isEmpty }
    var firstActiveEvent: CalendarUnifiedEvent? { activeEvents.first }
    var lastActiveEvent: CalendarUnifiedEvent? { activeEvents.last }

    var humanSummary: String {
        if activeEvents.isEmpty && cancelledOrAbsentEvents.isEmpty {
            return "Aucun cours ni événement prévu sur ce créneau."
        }
        if activeEvents.isEmpty, let firstAbsent = cancelledOrAbsentEvents.first {
            let reason = firstAbsent.absenceReason ?? "Cours annulé"
            if cancelledOrAbsentEvents.count == 1 {
                return "Libre : \(firstAbsent.title) (\(firstAbsent.formattedTimeRange)) annulé (\(reason))."
            }
            return "Libre : \(cancelledOrAbsentEvents.count) cours annulés sur ce créneau."
        }

        var parts: [String] = []
        let summaryLines = activeEvents.prefix(3).map { ev in
            let loc = ev.location.map { " (\($0))" } ?? ""
            return "\(ev.title) [\(ev.formattedTimeRange)]\(loc)"
        }
        parts.append(summaryLines.joined(separator: " • "))
        if activeEvents.count > 3 {
            parts.append("+\(activeEvents.count - 3) autre(s)")
        }
        if !cancelledOrAbsentEvents.isEmpty {
            parts.append("\(cancelledOrAbsentEvents.count) absence(s)/annulé(s)")
        }
        return parts.joined(separator: " — ")
    }
}

/// Synthèse intelligente de la journée en cours ou sélectionnée.
struct DayScheduleInsight: Equatable {
    let date: Date
    let liveStatusHeadline: String
    let firstActiveCourseText: String?
    let lastActiveCourseText: String?
    let activeCount: Int
    let absentCount: Int
    let absenceHighlights: [CalendarUnifiedEvent]
}

/// Analyseur de plages horaires et de journée.
enum CalendarScheduleAnalyzer {
    static func evaluateRange(start: Date, end: Date, in events: [CalendarUnifiedEvent]) -> ScheduleRangeAnalysis {
        let safeEnd = end > start ? end : start.addingTimeInterval(60)
        let matching = events.filter { ev in
            ev.startDate < safeEnd && ev.endDate > start
        }.sorted { $0.startDate < $1.startDate }

        let active = matching.filter { !$0.isCancelled }
        let absent = matching.filter { $0.isCancelled }
        let modified = matching.filter { $0.modificationKind == .modifiedOrRoomChanged }

        return ScheduleRangeAnalysis(
            rangeStart: start,
            rangeEnd: safeEnd,
            allMatchingEvents: matching,
            activeEvents: active,
            cancelledOrAbsentEvents: absent,
            modifiedEvents: modified
        )
    }

    static func evaluateDay(_ date: Date, in events: [CalendarUnifiedEvent], now: Date = Date()) -> DayScheduleInsight {
        let cal = Calendar.current
        let dayStart = cal.startOfDay(for: date)
        let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86400)
        let analysis = evaluateRange(start: dayStart, end: dayEnd, in: events)

        let firstTimed = analysis.activeEvents.filter { !$0.isAllDay }.first ?? analysis.activeEvents.first
        let lastTimed = analysis.activeEvents.filter { !$0.isAllDay }.last ?? analysis.activeEvents.last

        let firstText = firstTimed.map { ev in
            let loc = ev.location.map { " • \($0)" } ?? ""
            return "\(ev.shortStartTime) — \(ev.title)\(loc)"
        }
        let lastText = lastTimed.map { ev in
            ev.isAllDay ? ev.title : "Fin à \(ev.shortEndTime) (\(ev.title))"
        }

        let isSelectedToday = cal.isDate(date, inSameDayAs: now)
        let headline: String
        if isSelectedToday {
            if let current = analysis.activeEvents.first(where: { !$0.isAllDay && $0.startDate <= now && $0.endDate > now }) {
                let loc = current.location.map { " (\($0))" } ?? ""
                headline = "En cours : \(current.title)\(loc) jusqu'à \(current.shortEndTime)"
            } else if let upcoming = analysis.activeEvents.first(where: { !$0.isAllDay && $0.startDate > now }) {
                if let absentNow = analysis.cancelledOrAbsentEvents.first(where: { $0.startDate <= now && $0.endDate > now }) {
                    headline = "Libre maintenant (\(absentNow.absenceReason ?? "Annulé")) • Reprise à \(upcoming.shortStartTime)"
                } else {
                    headline = "Prochain cours à \(upcoming.shortStartTime) : \(upcoming.title)"
                }
            } else if !analysis.cancelledOrAbsentEvents.isEmpty && analysis.activeEvents.isEmpty {
                headline = "Aucun cours maintenu aujourd'hui (\(analysis.cancelledOrAbsentEvents.count) absence/annulation)"
            } else if analysis.activeEvents.isEmpty {
                headline = "Aucun cours ni événement aujourd'hui"
            } else {
                headline = "Journée terminée — plus de cours aujourd'hui"
            }
        } else {
            if analysis.activeEvents.isEmpty && analysis.cancelledOrAbsentEvents.isEmpty {
                headline = "Journée libre — aucun événement"
            } else if analysis.activeEvents.isEmpty {
                headline = "Aucun cours maintenu (\(analysis.cancelledOrAbsentEvents.count) annulé/absent)"
            } else {
                headline = "\(analysis.activeEvents.count) cours/événement(s) prévu(s)"
            }
        }

        return DayScheduleInsight(
            date: date,
            liveStatusHeadline: headline,
            firstActiveCourseText: firstText,
            lastActiveCourseText: lastText,
            activeCount: analysis.activeEvents.count,
            absentCount: analysis.cancelledOrAbsentEvents.count,
            absenceHighlights: analysis.cancelledOrAbsentEvents
        )
    }
}

/// Accès thread-safe en arrière-plan pour les actions Raccourcis iOS (`AppIntents`).
enum CalendarShortcutsDataStore {
    static let servicesStorageKey = "out_calendar_services_v1"
    static let selectedPhoneCalendarsKey = "out_calendar_selected_phone_ids_v1"
    static let phoneSelectionCustomizedKey = "out_calendar_phone_customized_v1"
    static let showPhoneKey = "out_calendar_show_phone_v1"
    static let hideDuplicatesKey = "out_calendar_hide_duplicates_v1"

    static func loadDeduplicatedEvents(refreshRemote: Bool) async -> [CalendarUnifiedEvent] {
        var services: [CalendarServiceAccount] = []
        if let data = UserDefaults.standard.data(forKey: servicesStorageKey),
           let decoded = try? JSONDecoder().decode([CalendarServiceAccount].self, from: data) {
            services = decoded
        }

        if refreshRemote {
            services = await refreshEnabledRemoteServices(services)
        }

        var combined: [CalendarUnifiedEvent] = []
        for s in services where s.isEnabled {
            combined.append(contentsOf: s.cachedEvents)
        }

        let showPhone = UserDefaults.standard.object(forKey: showPhoneKey) == nil
            ? true
            : UserDefaults.standard.bool(forKey: showPhoneKey)
        if showPhone {
            let syncedIDs = Set(services.filter(\.isEnabled).compactMap(\.targetPhoneCalendarID))
            let phoneEvents = loadPhoneEventsSafely(excludingCalendarIDs: syncedIDs)
            combined.append(contentsOf: phoneEvents)
        }

        let hideDuplicates = UserDefaults.standard.object(forKey: hideDuplicatesKey) == nil
            ? true
            : UserDefaults.standard.bool(forKey: hideDuplicatesKey)

        return CalendarDeduplicator.process(combined, hideDuplicates: hideDuplicates).visibleEvents
    }

    private static func refreshEnabledRemoteServices(_ input: [CalendarServiceAccount]) async -> [CalendarServiceAccount] {
        var updated = input
        var didUpdateAny = false

        await withTaskGroup(of: (Int, [CalendarUnifiedEvent]?, Date?).self) { group in
            for idx in updated.indices where updated[idx].isEnabled {
                guard let url = updated[idx].normalizedHTTPURL else { continue }
                let account = updated[idx]
                let source = CalendarEventSource.service(
                    serviceID: account.id,
                    serviceName: account.name,
                    provider: account.provider,
                    color: account.color
                )
                group.addTask {
                    if let parsed = try? await ICSParser.fetchAndParse(from: url, source: source) {
                        return (idx, parsed, Date())
                    }
                    return (idx, nil, nil)
                }
            }

            for await (idx, parsed, syncDate) in group {
                if let parsed, let syncDate {
                    updated[idx].cachedEvents = parsed
                    updated[idx].lastSyncDate = syncDate
                    updated[idx].lastError = nil
                    didUpdateAny = true
                }
            }
        }

        if didUpdateAny, let encoded = try? JSONEncoder().encode(updated) {
            UserDefaults.standard.set(encoded, forKey: servicesStorageKey)
        }
        return updated
    }

    private static func loadPhoneEventsSafely(excludingCalendarIDs: Set<String>) -> [CalendarUnifiedEvent] {
        let status = EKEventStore.authorizationStatus(for: .event)
        let canRead: Bool = {
            #if compiler(>=5.9)
            if #available(iOS 17.0, *) {
                return status == .fullAccess
            }
            #endif
            return status == .authorized
        }()
        guard canRead else { return [] }

        let store = EKEventStore()
        let allCals = store.calendars(for: .event)
        let isCustomized = UserDefaults.standard.bool(forKey: phoneSelectionCustomizedKey)
        let selectedIDs = Set(UserDefaults.standard.stringArray(forKey: selectedPhoneCalendarsKey) ?? [])

        let activeCals = allCals.filter { cal in
            if excludingCalendarIDs.contains(cal.calendarIdentifier) {
                return false
            }
            if isCustomized {
                return selectedIDs.contains(cal.calendarIdentifier)
            }
            return true
        }
        guard !activeCals.isEmpty else { return [] }

        let now = Date()
        let start = Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now
        let end = Calendar.current.date(byAdding: .day, value: 60, to: now) ?? now
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: activeCals)

        return store.events(matching: predicate).map { ev in
            let title = (ev.title?.isEmpty == false ? ev.title : nil) ?? "Événement"
            let classification = CalendarStatusClassifier.classify(
                statusRaw: ev.status == .canceled ? "CANCELLED" : nil,
                categoriesRaw: nil,
                title: title,
                notes: ev.notes,
                location: ev.location
            )
            let calID = ev.calendar?.calendarIdentifier ?? "iphone"
            let calTitle = ev.calendar?.title ?? "Calendrier iPhone"
            let uid = ev.eventIdentifier ?? "\(title)_\(Int(ev.startDate.timeIntervalSince1970))"
            return CalendarUnifiedEvent(
                id: "ek::\(calID)::\(uid)::\(Int(ev.startDate.timeIntervalSince1970))",
                uid: ev.eventIdentifier,
                title: title,
                startDate: ev.startDate,
                endDate: ev.endDate,
                isAllDay: ev.isAllDay,
                location: (ev.location?.isEmpty == false ? ev.location : nil),
                notes: (ev.notes?.isEmpty == false ? ev.notes : nil),
                isCancelled: classification.isCancelled,
                modificationKind: classification.kind,
                absenceReason: classification.reason,
                mergedSources: [],
                source: .phone(
                    calendarID: calID,
                    calendarTitle: calTitle,
                    red: 0.90,
                    green: 0.25,
                    blue: 0.30,
                    isEditable: ev.calendar?.allowsContentModifications ?? false
                )
            )
        }
    }
}
