import Foundation
import Combine
import SwiftUI
import UIKit

/// ViewModel central de l'outil Calendrier & Services (Pronote, MBN, iCal, EventKit iPhone).
@MainActor
final class CalendarViewModel: ObservableObject {
    @Published private(set) var services: [CalendarServiceAccount] = []
    @Published var selectedPhoneCalendarIDs: Set<String> = []
    @Published var showPhoneEvents: Bool = true {
        didSet {
            UserDefaults.standard.set(showPhoneEvents, forKey: showPhoneKey)
            syncWidgetSummary()
        }
    }
    @Published var hideDuplicates: Bool = true {
        didSet {
            UserDefaults.standard.set(hideDuplicates, forKey: CalendarShortcutsDataStore.hideDuplicatesKey)
            syncWidgetSummary()
        }
    }
    @Published private(set) var phoneAuthStatus: PhoneCalendarAuthStatus
    @Published private(set) var phoneCalendars: [PhoneCalendarInfo] = []
    @Published private(set) var phoneEvents: [CalendarUnifiedEvent] = []
    @Published private(set) var deduplicatedEvents: [CalendarUnifiedEvent] = []
    @Published private(set) var hiddenDuplicatesCount: Int = 0
    @Published private(set) var conflictEventIDs: Set<String> = []
    @Published private(set) var weekTableLayout: CalendarWeekTableLayout = .empty

    @Published var selectedDate: Date = Date() {
        didSet {
            let cal = CalendarWeekTableLayout.mondayCalendar
            if !cal.isDate(oldValue, equalTo: selectedDate, toGranularity: .weekOfYear) {
                rebuildWeekTableLayout()
            }
        }
    }
    @Published var viewMode: CalendarViewMode = .table
    @Published var tableWeekendPreference: Bool? = nil {
        didSet {
            if tableWeekendPreference != oldValue {
                rebuildWeekTableLayout()
            }
        }
    }
    @Published var searchText: String = "" {
        didSet {
            if searchText != oldValue {
                rebuildWeekTableLayout()
            }
        }
    }
    @Published private(set) var isRefreshing: Bool = false
    @Published var statusNotice: String?
    @Published var errorMessage: String?

    private let phoneService = PhoneCalendarService()
    private weak var widgetCenterStore: OUTWidgetCenterStore?

    private let servicesStorageKey = CalendarShortcutsDataStore.servicesStorageKey
    private let selectedPhoneCalendarsKey = CalendarShortcutsDataStore.selectedPhoneCalendarsKey
    private let phoneSelectionCustomizedKey = CalendarShortcutsDataStore.phoneSelectionCustomizedKey
    private let showPhoneKey = CalendarShortcutsDataStore.showPhoneKey

    init(widgetCenterStore: OUTWidgetCenterStore? = nil) {
        self.widgetCenterStore = widgetCenterStore
        self.phoneAuthStatus = phoneService.currentAuthStatus()
        if UserDefaults.standard.object(forKey: showPhoneKey) != nil {
            self.showPhoneEvents = UserDefaults.standard.bool(forKey: showPhoneKey)
        }
        if UserDefaults.standard.object(forKey: CalendarShortcutsDataStore.hideDuplicatesKey) != nil {
            self.hideDuplicates = UserDefaults.standard.bool(forKey: CalendarShortcutsDataStore.hideDuplicatesKey)
        }
        loadServices()
        loadPhoneCalendarSelection()
        if phoneAuthStatus.canReadEvents {
            refreshPhoneCalendarsAndEvents()
        }
        syncWidgetSummary()
    }

    var writablePhoneCalendars: [PhoneCalendarInfo] {
        phoneCalendars.filter(\.allowsContentModifications)
    }

    var rawCombinedEvents: [CalendarUnifiedEvent] {
        var combined: [CalendarUnifiedEvent] = []
        for service in services where service.isEnabled {
            combined.append(contentsOf: service.cachedEvents)
        }
        if showPhoneEvents && phoneAuthStatus.canReadEvents {
            // Évite les doublons visuels si un service est aussi synchronisé sur un calendrier dédié "OUT - ..."
            let syncedCalendarIDs = Set(services.filter(\.isEnabled).compactMap(\.targetPhoneCalendarID))
            let filteredPhone = phoneEvents.filter { ev in
                if case .phone(let calID, _, _, _, _, _) = ev.source {
                    return !syncedCalendarIDs.contains(calID)
                }
                return true
            }
            combined.append(contentsOf: filteredPhone)
        }
        return combined.sorted { $0.startDate < $1.startDate }
    }

    var allCombinedEvents: [CalendarUnifiedEvent] {
        deduplicatedEvents
    }

    var selectedDayInsight: DayScheduleInsight {
        CalendarScheduleAnalyzer.evaluateDay(selectedDate, in: allCombinedEvents)
    }

    var todayInsight: DayScheduleInsight {
        CalendarScheduleAnalyzer.evaluateDay(Date(), in: allCombinedEvents)
    }

    func evaluateRange(start: Date, end: Date) -> ScheduleRangeAnalysis {
        CalendarScheduleAnalyzer.evaluateRange(start: start, end: end, in: allCombinedEvents)
    }

    var filteredEvents: [CalendarUnifiedEvent] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return allCombinedEvents }
        return allCombinedEvents.filter { ev in
            ev.title.localizedCaseInsensitiveContains(query)
                || (ev.location?.localizedCaseInsensitiveContains(query) ?? false)
                || (ev.notes?.localizedCaseInsensitiveContains(query) ?? false)
                || ev.source.displayLabel.localizedCaseInsensitiveContains(query)
                || (ev.absenceReason?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var eventsForSelectedDate: [CalendarUnifiedEvent] {
        let cal = Calendar.current
        let dayStart = cal.startOfDay(for: selectedDate)
        guard let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) else { return [] }
        return filteredEvents.filter { ev in
            ev.startDate < dayEnd && ev.endDate > dayStart
        }
    }

    var upcomingGroupedDays: [(dayStart: Date, label: String, events: [CalendarUnifiedEvent])] {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        guard let endHorizon = cal.date(byAdding: .day, value: 21, to: todayStart) else { return [] }

        let relevant = filteredEvents.filter { $0.endDate >= Date() && $0.startDate < endHorizon }
        var buckets: [Date: [CalendarUnifiedEvent]] = [:]
        for ev in relevant {
            let bucketDay = max(todayStart, cal.startOfDay(for: ev.startDate))
            buckets[bucketDay, default: []].append(ev)
        }

        return buckets.keys.sorted().map { day in
            let label = relativeDayLabel(for: day)
            let dayEvents = (buckets[day] ?? []).sorted { $0.startDate < $1.startDate }
            return (day, label, dayEvents)
        }
    }

    var nextEventsForWidget: [CalendarUnifiedEvent] {
        let now = Date()
        return allCombinedEvents
            .filter { $0.endDate >= now && !$0.isCancelled }
            .prefix(4)
            .map { $0 }
    }

    func refreshOnAppear() {
        phoneAuthStatus = phoneService.currentAuthStatus()
        if phoneAuthStatus.canReadEvents {
            refreshPhoneCalendarsAndEvents()
        }
        syncWidgetSummary()
    }

    func jumpToToday() {
        selectedDate = Date()
        AppHaptics.selection()
    }

    func shiftSelectedWeek(by deltaWeeks: Int) {
        let cal = CalendarWeekTableLayout.mondayCalendar
        if let next = cal.date(byAdding: .day, value: deltaWeeks * 7, to: selectedDate) {
            selectedDate = next
            AppHaptics.selection()
        }
    }

    func selectDayFromTable(_ date: Date) {
        selectedDate = date
        AppHaptics.selection()
    }

    func toggleTableWeekend() {
        tableWeekendPreference = !weekTableLayout.showingWeekend
        AppHaptics.selection()
    }

    func connectPhoneCalendar() async {
        let status = await phoneService.requestAccess()
        phoneAuthStatus = status
        if status.canReadEvents {
            refreshPhoneCalendarsAndEvents()
            statusNotice = "Calendrier iPhone connecté."
            widgetCenterStore?.recordActivity(
                title: "Calendrier iPhone connecté",
                subtitle: "\(phoneCalendars.count) calendrier(s) disponible(s)",
                category: .calendar,
                status: .completed
            )
            AppHaptics.success()
        } else if status == .writeOnly {
            statusNotice = "Accès écriture seule accordé."
            AppHaptics.selection()
        } else {
            errorMessage = PhoneCalendarError.permissionDenied.localizedDescription
            widgetCenterStore?.recordActivity(
                title: "Accès Calendrier refusé",
                subtitle: "Réglages > OUT requis",
                category: .calendar,
                status: .failed
            )
            AppHaptics.warning()
        }
    }

    func refreshPhoneCalendarsAndEvents() {
        phoneAuthStatus = phoneService.currentAuthStatus()
        guard phoneAuthStatus.canReadEvents else {
            phoneCalendars = []
            phoneEvents = []
            syncWidgetSummary()
            return
        }

        let cals = phoneService.fetchPhoneCalendars()
        phoneCalendars = cals
        if !UserDefaults.standard.bool(forKey: phoneSelectionCustomizedKey) {
            selectedPhoneCalendarIDs = Set(cals.map(\.id))
            savePhoneCalendarSelection()
        }

        phoneEvents = phoneService.fetchEvents(selectedCalendarIDs: selectedPhoneCalendarIDs)
        syncWidgetSummary()
    }

    func togglePhoneCalendar(id: String) {
        if selectedPhoneCalendarIDs.contains(id) {
            selectedPhoneCalendarIDs.remove(id)
        } else {
            selectedPhoneCalendarIDs.insert(id)
        }
        UserDefaults.standard.set(true, forKey: phoneSelectionCustomizedKey)
        savePhoneCalendarSelection()
        refreshPhoneCalendarsAndEvents()
    }

    func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    func addOrUpdateService(
        existingID: UUID?,
        provider: CalendarServiceProvider,
        name: String,
        feedURL: String,
        color: CalendarColorToken,
        syncToPhone: Bool
    ) async {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? provider.defaultServiceName : trimmedName
        let trimmedURL = feedURL.trimmingCharacters(in: .whitespacesAndNewlines)

        let serviceID: UUID
        if let existingID, let idx = services.firstIndex(where: { $0.id == existingID }) {
            services[idx].provider = provider
            services[idx].name = resolvedName
            services[idx].feedURLString = trimmedURL
            services[idx].color = color
            services[idx].syncToPhoneCalendar = syncToPhone
            serviceID = existingID
        } else {
            let created = CalendarServiceAccount(
                name: resolvedName,
                provider: provider,
                feedURLString: trimmedURL,
                color: color,
                isEnabled: true,
                syncToPhoneCalendar: syncToPhone
            )
            services.append(created)
            serviceID = created.id
        }

        saveServices()

        if !trimmedURL.isEmpty {
            await refreshService(serviceID)
        } else {
            statusNotice = "Service enregistré : \(resolvedName)"
            AppHaptics.success()
        }
    }

    func importICSFile(
        at url: URL,
        provider: CalendarServiceProvider,
        name: String,
        color: CalendarColorToken,
        syncToPhone: Bool
    ) async {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? url.deletingPathExtension().lastPathComponent : trimmedName
        let account = CalendarServiceAccount(
            name: resolvedName.isEmpty ? provider.defaultServiceName : resolvedName,
            provider: provider,
            feedURLString: "",
            color: color,
            isEnabled: true,
            syncToPhoneCalendar: syncToPhone
        )

        let source = CalendarEventSource.service(
            serviceID: account.id,
            serviceName: account.name,
            provider: account.provider,
            color: account.color
        )

        do {
            let parsed = try ICSParser.parseLocalFile(at: url, source: source)
            var updated = account
            updated.cachedEvents = parsed
            updated.lastSyncDate = Date()
            updated.lastError = nil
            services.append(updated)
            saveServices()

            if syncToPhone {
                syncServiceNowToPhone(updated.id)
            } else {
                statusNotice = "\(updated.name) : \(parsed.count) événement(s) importé(s)."
                widgetCenterStore?.recordActivity(
                    title: "Import iCal : \(updated.name)",
                    subtitle: "\(parsed.count) événement(s)",
                    category: .calendar,
                    status: .completed
                )
                AppHaptics.success()
            }
            syncWidgetSummary()
        } catch {
            errorMessage = error.localizedDescription
            AppHaptics.warning()
        }
    }

    func connectPronoteViaQRCode(
        payload: PronoteQRCodePayload,
        pin: String,
        customName: String,
        color: CalendarColorToken,
        syncToPhone: Bool
    ) async throws -> CalendarServiceAccount {
        let serviceID = UUID()
        let authResult = try await PronoteQRClient.authenticateWithQRCode(
            payload: payload,
            pin: pin,
            serviceID: serviceID,
            color: color
        )

        let cleanCustomName = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = cleanCustomName.isEmpty
            ? "Pronote (\(authResult.studentName))"
            : cleanCustomName

        PronoteTokenKeychainStore.saveToken(authResult.nextTimeToken, for: serviceID)

        let account = CalendarServiceAccount(
            id: serviceID,
            name: resolvedName,
            provider: .pronote,
            feedURLString: authResult.iCalFeedURLString ?? "",
            pronoteRootURLString: authResult.rootURLString,
            pronoteAccountTypeID: authResult.accountTypeID,
            pronoteUsername: authResult.username,
            pronoteDeviceUUID: authResult.deviceUUID,
            color: color,
            isEnabled: true,
            syncToPhoneCalendar: syncToPhone,
            lastSyncDate: Date(),
            lastError: nil,
            cachedEvents: authResult.initialEvents
        )

        services.append(account)
        saveServices()

        if syncToPhone {
            syncServiceNowToPhone(account.id, silent: true)
        } else {
            statusNotice = "\(resolvedName) connecté (\(authResult.initialEvents.count) cours)."
            AppHaptics.success()
        }

        widgetCenterStore?.recordActivity(
            title: "Connexion QR Pronote : \(resolvedName)",
            subtitle: "\(authResult.initialEvents.count) cours chargés",
            category: .calendar,
            status: .completed
        )
        syncWidgetSummary()
        return account
    }

    func importInlineICSCalendar(
        icsText: String,
        provider: CalendarServiceProvider,
        name: String,
        color: CalendarColorToken,
        syncToPhone: Bool
    ) {
        let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? provider.defaultServiceName
            : name.trimmingCharacters(in: .whitespacesAndNewlines)

        let account = CalendarServiceAccount(
            name: resolvedName,
            provider: provider,
            feedURLString: "",
            color: color,
            isEnabled: true,
            syncToPhoneCalendar: syncToPhone
        )
        let source = CalendarEventSource.service(
            serviceID: account.id,
            serviceName: account.name,
            provider: account.provider,
            color: account.color
        )

        do {
            let parsed = try ICSParser.parse(icsText: icsText, source: source)
            var updated = account
            updated.cachedEvents = parsed
            updated.lastSyncDate = Date()
            services.append(updated)
            saveServices()
            if syncToPhone {
                syncServiceNowToPhone(updated.id, silent: true)
            } else {
                statusNotice = "\(updated.name) : \(parsed.count) événement(s) ajouté(s)."
                AppHaptics.success()
            }
            syncWidgetSummary()
        } catch {
            errorMessage = error.localizedDescription
            AppHaptics.warning()
        }
    }

    func refreshAllServices(syncToPhoneWhenEnabled: Bool = true) async {
        isRefreshing = true
        defer { isRefreshing = false }

        let targetServices = services.filter { $0.isEnabled && $0.canRefresh }
        guard !targetServices.isEmpty else {
            refreshPhoneCalendarsAndEvents()
            syncWidgetSummary()
            return
        }

        // Chargement simultané de tous les flux (Pronote QR/iCal, MBN, iCal) pour un rafraîchissement rapide
        let results: [(id: UUID, events: [CalendarUnifiedEvent]?, nextToken: String?, iCalURL: String?, error: String?)] = await withTaskGroup(
            of: (UUID, [CalendarUnifiedEvent]?, String?, String?, String?).self
        ) { group in
            for account in targetServices {
                group.addTask {
                    do {
                        let res = try await Self.fetchEventsForAccount(account)
                        return (account.id, res.events, res.nextToken, res.iCalURL, nil)
                    } catch {
                        return (account.id, nil, nil, nil, error.localizedDescription)
                    }
                }
            }
            var collected: [(UUID, [CalendarUnifiedEvent]?, String?, String?, String?)] = []
            for await item in group {
                collected.append(item)
            }
            return collected
        }

        var updatedCount = 0
        var lastErrorText: String?

        for res in results {
            guard let idx = services.firstIndex(where: { $0.id == res.id }) else { continue }
            let account = services[idx]
            if let parsed = res.events {
                services[idx].cachedEvents = parsed
                services[idx].lastSyncDate = Date()
                services[idx].lastError = nil
                if let newTok = res.nextToken, !newTok.isEmpty {
                    PronoteTokenKeychainStore.saveToken(newTok, for: account.id)
                }
                if let foundICal = res.iCalURL, services[idx].feedURLString.isEmpty {
                    services[idx].feedURLString = foundICal
                }
                updatedCount += 1

                widgetCenterStore?.recordActivity(
                    title: "Agenda actualisé : \(account.name)",
                    subtitle: "\(parsed.count) événement(s)",
                    category: .calendar,
                    status: .completed
                )
                let upcomingAbsent = parsed.filter { $0.isCancelled && $0.endDate >= Date() }
                if let firstAbsent = upcomingAbsent.first {
                    widgetCenterStore?.recordActivity(
                        title: "Absence / Annulé : \(firstAbsent.title)",
                        subtitle: "\(firstAbsent.absenceReason ?? "Annulé") • \(firstAbsent.formattedTimeRange)",
                        detail: upcomingAbsent.count > 1 ? "+\(upcomingAbsent.count - 1) autre(s)" : account.name,
                        category: .calendar,
                        status: .info
                    )
                }

                if syncToPhoneWhenEnabled && account.syncToPhoneCalendar {
                    syncServiceNowToPhone(account.id, silent: true)
                }
            } else if let errText = res.error {
                services[idx].lastError = errText
                lastErrorText = "\(account.name) : \(errText)"
                widgetCenterStore?.recordActivity(
                    title: "Échec synchro \(account.name)",
                    subtitle: errText,
                    category: .calendar,
                    status: .failed
                )
            }
        }

        saveServices()
        refreshPhoneCalendarsAndEvents()

        if updatedCount > 0 {
            statusNotice = "Agendas actualisés (\(updatedCount) service(s))."
            AppHaptics.success()
        } else if let lastErrorText {
            errorMessage = lastErrorText
            AppHaptics.warning()
        }
        syncWidgetSummary()
    }

    func refreshService(_ serviceID: UUID) async {
        guard let idx = services.firstIndex(where: { $0.id == serviceID }) else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let syncIfNeeded = services[idx].syncToPhoneCalendar
        await performRefresh(at: idx, syncIfNeeded: syncIfNeeded)
        syncWidgetSummary()
    }

    private func performRefresh(at index: Int, syncIfNeeded: Bool) async {
        let account = services[index]
        guard account.canRefresh else {
            services[index].lastError = ICSParserError.invalidURL.localizedDescription
            saveServices()
            return
        }

        do {
            let res = try await Self.fetchEventsForAccount(account)
            services[index].cachedEvents = res.events
            services[index].lastSyncDate = Date()
            services[index].lastError = nil
            if let newTok = res.nextToken, !newTok.isEmpty {
                PronoteTokenKeychainStore.saveToken(newTok, for: account.id)
            }
            if let foundICal = res.iCalURL, services[index].feedURLString.isEmpty {
                services[index].feedURLString = foundICal
            }
            saveServices()

            widgetCenterStore?.recordActivity(
                title: "Agenda actualisé : \(account.name)",
                subtitle: "\(res.events.count) événement(s)",
                category: .calendar,
                status: .completed
            )

            let upcomingAbsent = res.events.filter { $0.isCancelled && $0.endDate >= Date() }
            if let firstAbsent = upcomingAbsent.first {
                widgetCenterStore?.recordActivity(
                    title: "Absence / Annulé : \(firstAbsent.title)",
                    subtitle: "\(firstAbsent.absenceReason ?? "Annulé") • \(firstAbsent.formattedTimeRange)",
                    detail: upcomingAbsent.count > 1 ? "+\(upcomingAbsent.count - 1) autre(s)" : account.name,
                    category: .calendar,
                    status: .info
                )
            }

            if syncIfNeeded {
                syncServiceNowToPhone(account.id, silent: true)
            } else {
                statusNotice = "\(account.name) : \(res.events.count) événement(s) récupéré(s)."
                AppHaptics.success()
            }
        } catch {
            services[index].lastError = error.localizedDescription
            saveServices()
            errorMessage = "\(account.name) : \(error.localizedDescription)"
            widgetCenterStore?.recordActivity(
                title: "Échec synchro \(account.name)",
                subtitle: error.localizedDescription,
                category: .calendar,
                status: .failed
            )
            AppHaptics.warning()
        }
    }

    private static func fetchEventsForAccount(
        _ account: CalendarServiceAccount
    ) async throws -> (events: [CalendarUnifiedEvent], nextToken: String?, iCalURL: String?) {
        let source = CalendarEventSource.service(
            serviceID: account.id,
            serviceName: account.name,
            provider: account.provider,
            color: account.color
        )

        if let url = account.normalizedHTTPURL {
            do {
                let parsed = try await ICSParser.fetchAndParse(from: url, source: source)
                return (parsed, nil, nil)
            } catch {
                // Si le flux iCal échoue mais qu'un jeton QR Pronote est enregistré, on bascule dessus automatiquement
                if !account.usesPronoteQRToken {
                    throw error
                }
            }
        }

        if account.usesPronoteQRToken,
           let rootURL = account.pronoteRootURLString,
           let username = account.pronoteUsername,
           let deviceUUID = account.pronoteDeviceUUID,
           let token = PronoteTokenKeychainStore.loadToken(for: account.id) {
            let refreshed = try await PronoteQRClient.refreshEventsWithSavedToken(
                rootURLString: rootURL,
                accountTypeID: account.pronoteAccountTypeID ?? 6,
                username: username,
                token: token,
                deviceUUID: deviceUUID,
                serviceID: account.id,
                serviceName: account.name,
                color: account.color
            )
            return (refreshed.events, refreshed.nextToken, refreshed.iCalURL)
        }

        throw ICSParserError.invalidURL
    }

    func syncServiceNowToPhone(_ serviceID: UUID, silent: Bool = false) {
        guard let idx = services.firstIndex(where: { $0.id == serviceID }) else { return }
        if !phoneAuthStatus.canWriteEvents {
            Task {
                await connectPhoneCalendar()
                if phoneAuthStatus.canWriteEvents {
                    syncServiceNowToPhone(serviceID, silent: silent)
                }
            }
            return
        }

        do {
            let result = try phoneService.syncServiceToPhoneCalendar(services[idx])
            services[idx].syncToPhoneCalendar = true
            services[idx].targetPhoneCalendarID = result.calendarID
            services[idx].lastError = nil
            saveServices()
            refreshPhoneCalendarsAndEvents()
            statusNotice = "\(services[idx].name) : \(result.syncedCount) événement(s) dans Calendrier iPhone."
            widgetCenterStore?.recordActivity(
                title: "Synchro iPhone : \(services[idx].name)",
                subtitle: "\(result.syncedCount) événement(s) écrits",
                category: .calendar,
                status: .completed
            )
            if !silent {
                AppHaptics.success()
            }
        } catch {
            errorMessage = error.localizedDescription
            AppHaptics.warning()
        }
    }

    func toggleServiceEnabled(_ serviceID: UUID) {
        guard let idx = services.firstIndex(where: { $0.id == serviceID }) else { return }
        services[idx].isEnabled.toggle()
        saveServices()
        syncWidgetSummary()
        AppHaptics.selection()
    }

    func deleteService(_ serviceID: UUID) {
        services.removeAll { $0.id == serviceID }
        PronoteTokenKeychainStore.deleteToken(for: serviceID)
        saveServices()
        syncWidgetSummary()
    }

    func addSingleEventToPhone(_ event: CalendarUnifiedEvent, calendarID: String?) {
        if !phoneAuthStatus.canWriteEvents {
            Task {
                await connectPhoneCalendar()
                if phoneAuthStatus.canWriteEvents {
                    addSingleEventToPhone(event, calendarID: calendarID)
                }
            }
            return
        }

        do {
            let calName = try phoneService.saveSingleEvent(
                title: event.title,
                startDate: event.startDate,
                endDate: event.endDate,
                isAllDay: event.isAllDay,
                location: event.location,
                notes: [event.notes, "Ajouté depuis OUT (\(event.source.displayLabel))"]
                    .compactMap { $0 }
                    .joined(separator: "\n\n"),
                calendarID: calendarID
            )
            refreshPhoneCalendarsAndEvents()
            statusNotice = "Ajouté au calendrier « \(calName) »."
            widgetCenterStore?.recordActivity(
                title: "Ajouté à l'iPhone : \(event.title)",
                subtitle: calName,
                category: .calendar,
                status: .completed
            )
            AppHaptics.success()
        } catch {
            errorMessage = error.localizedDescription
            AppHaptics.warning()
        }
    }

    func createCustomPhoneEvent(
        title: String,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool,
        location: String?,
        notes: String?,
        calendarID: String?
    ) {
        if !phoneAuthStatus.canWriteEvents {
            Task {
                await connectPhoneCalendar()
                if phoneAuthStatus.canWriteEvents {
                    createCustomPhoneEvent(
                        title: title,
                        startDate: startDate,
                        endDate: endDate,
                        isAllDay: isAllDay,
                        location: location,
                        notes: notes,
                        calendarID: calendarID
                    )
                }
            }
            return
        }

        do {
            let calName = try phoneService.saveSingleEvent(
                title: title,
                startDate: startDate,
                endDate: endDate,
                isAllDay: isAllDay,
                location: location,
                notes: notes,
                calendarID: calendarID
            )
            refreshPhoneCalendarsAndEvents()
            statusNotice = "Événement enregistré dans « \(calName) »."
            widgetCenterStore?.recordActivity(
                title: "Nouvel événement : \(title)",
                subtitle: calName,
                category: .calendar,
                status: .completed
            )
            AppHaptics.success()
        } catch {
            errorMessage = error.localizedDescription
            AppHaptics.warning()
        }
    }

    func deletePhoneEvent(_ event: CalendarUnifiedEvent) {
        guard let uid = event.uid else { return }
        do {
            try phoneService.deletePhoneEvent(eventIdentifier: uid)
            refreshPhoneCalendarsAndEvents()
            statusNotice = "Événement supprimé du calendrier iPhone."
            AppHaptics.medium()
        } catch {
            errorMessage = error.localizedDescription
            AppHaptics.warning()
        }
    }

    private func rebuildScheduleIntelligence() {
        let result = CalendarDeduplicator.process(rawCombinedEvents, hideDuplicates: hideDuplicates)
        deduplicatedEvents = result.visibleEvents
        hiddenDuplicatesCount = result.duplicateCount
        conflictEventIDs = result.conflictEventIDs
        rebuildWeekTableLayout()
    }

    private func rebuildWeekTableLayout() {
        weekTableLayout = CalendarWeekTableLayout.build(
            for: selectedDate,
            events: filteredEvents,
            conflictEventIDs: conflictEventIDs,
            weekendPreference: tableWeekendPreference
        )
    }

    func syncWidgetSummary() {
        rebuildScheduleIntelligence()
        let summaries = nextEventsForWidget.map { ev in
            let prefix = Calendar.current.isDateInToday(ev.startDate)
                ? ""
                : "\(Self.shortDayFormatter.string(from: ev.startDate)) • "
            return OUTWidgetSnapshot.UpcomingCalendarSummary(
                id: ev.id,
                title: ev.title,
                timeText: prefix + ev.formattedTimeRange,
                location: ev.location,
                sourceName: ev.source.displayLabel,
                isHappeningNow: ev.isHappeningNow
            )
        }
        widgetCenterStore?.syncUpcomingCalendarEvents(summaries)
    }

    private func relativeDayLabel(for day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) {
            return "Aujourd'hui • \(Self.mediumDateFormatter.string(from: day))"
        }
        if cal.isDateInTomorrow(day) {
            return "Demain • \(Self.mediumDateFormatter.string(from: day))"
        }
        return Self.fullDayFormatter.string(from: day).capitalized
    }

    private func loadServices() {
        guard let data = UserDefaults.standard.data(forKey: servicesStorageKey),
              let decoded = try? JSONDecoder().decode([CalendarServiceAccount].self, from: data) else {
            services = []
            return
        }
        services = decoded
    }

    private func saveServices() {
        guard let data = try? JSONEncoder().encode(services) else { return }
        UserDefaults.standard.set(data, forKey: servicesStorageKey)
    }

    private func loadPhoneCalendarSelection() {
        let array = UserDefaults.standard.stringArray(forKey: selectedPhoneCalendarsKey) ?? []
        selectedPhoneCalendarIDs = Set(array)
    }

    private func savePhoneCalendarSelection() {
        UserDefaults.standard.set(Array(selectedPhoneCalendarIDs), forKey: selectedPhoneCalendarsKey)
    }

    private static let shortDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "E d"
        return f
    }()

    private static let mediumDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "d MMMM"
        return f
    }()

    private static let fullDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "EEEE d MMMM"
        return f
    }()
}
