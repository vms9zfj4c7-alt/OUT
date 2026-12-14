import SwiftUI

/// Vue principale de l'outil Calendrier & Services (Pronote, MBN, iCal, EventKit iPhone).
struct CalendarToolView: View {
    @ObservedObject var viewModel: CalendarViewModel
    var isRootTab: Bool = false

    @State private var showServicesSheet = false
    @State private var showEventEditor = false
    @State private var showRangeChecker = false
    @State private var inspectedEvent: CalendarUnifiedEvent?

    var body: some View {
        List {
            controlsSection

            if viewModel.viewMode == .table {
                compactTableInsightSection
                weekTableSection
            } else {
                insightSection

                if viewModel.viewMode == .day {
                    datePickerSection
                    selectedDayEventsSection
                } else {
                    upcomingEventsSections
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(isRootTab ? "Agenda" : "Calendrier")
        .navigationBarTitleDisplayMode(isRootTab ? .large : .inline)
        .searchable(text: $viewModel.searchText, prompt: "Cours, salle, service, événement...")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if viewModel.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                }

                Button {
                    AppHaptics.selection()
                    showEventEditor = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Nouvel événement")

                Menu {
                    Button {
                        AppHaptics.selection()
                        showServicesSheet = true
                    } label: {
                        Label("Comptes et services", systemImage: "slider.horizontal.3")
                    }

                    Button {
                        AppHaptics.selection()
                        showRangeChecker = true
                    } label: {
                        Label("Vérifier un créneau libre", systemImage: "clock.badge.questionmark")
                    }

                    Button {
                        AppHaptics.light()
                        Task { await viewModel.refreshAllServices() }
                    } label: {
                        Label("Actualiser", systemImage: "arrow.clockwise")
                    }
                    .disabled(viewModel.isRefreshing)

                    if viewModel.viewMode == .table {
                        Divider()
                        Button {
                            AppHaptics.selection()
                            viewModel.jumpToToday()
                        } label: {
                            Label("Aller à aujourd'hui", systemImage: "calendar.circle")
                        }
                        Button {
                            AppHaptics.selection()
                            viewModel.toggleTableWeekend()
                        } label: {
                            Label(
                                viewModel.weekTableLayout.showingWeekend ? "Masquer le week-end (5j)" : "Afficher le week-end (7j)",
                                systemImage: "calendar.day.timeline.left"
                            )
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Options Calendrier")
            }
        }
        .sheet(isPresented: $showServicesSheet) {
            CalendarServicesSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showRangeChecker) {
            CalendarTimeRangeCheckerSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showEventEditor) {
            CalendarEventEditorSheet(
                viewModel: viewModel,
                initialDate: viewModel.selectedDate
            )
        }
        .sheet(item: $inspectedEvent) { event in
            CalendarEventDetailSheet(
                event: event,
                writablePhoneCalendars: viewModel.writablePhoneCalendars,
                canWriteToPhone: viewModel.phoneAuthStatus.canWriteEvents,
                onAddToPhone: { targetID in
                    viewModel.addSingleEventToPhone(event, calendarID: targetID)
                },
                onDeletePhoneEvent: {
                    viewModel.deletePhoneEvent(event)
                }
            )
        }
        .alert("Calendrier", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {
                viewModel.errorMessage = nil
            }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .overlay(alignment: .bottom) {
            if let notice = viewModel.statusNotice {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(notice)
                        .font(.caption.weight(.medium))
                        .lineLimit(2)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .padding(.bottom, 16)
                .onTapGesture {
                    viewModel.statusNotice = nil
                }
                .task(id: notice) {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    if viewModel.statusNotice == notice {
                        viewModel.statusNotice = nil
                    }
                }
            }
        }
        .onAppear {
            viewModel.refreshOnAppear()
        }
    }

    private var controlsSection: some View {
        Section {
            Picker("Affichage", selection: $viewModel.viewMode) {
                ForEach(CalendarViewMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .listRowBackground(Color.clear)

            if !viewModel.phoneAuthStatus.canReadEvents {
                HStack(spacing: 10) {
                    LivePulseBeacon(color: .orange, isPulsing: viewModel.isRefreshing, dotSize: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Calendrier iPhone non connecté")
                            .font(.subheadline.weight(.semibold))
                        Text("Autoriser l'accès pour afficher tes agendas iPhone")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    Button(viewModel.phoneAuthStatus == .denied ? "Réglages" : "Connecter") {
                        AppHaptics.selection()
                        if viewModel.phoneAuthStatus == .denied {
                            viewModel.openAppSettings()
                        } else {
                            Task { await viewModel.connectPhoneCalendar() }
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                    .fixedSize()
                }
            }

            if viewModel.services.isEmpty {
                Button {
                    AppHaptics.selection()
                    showServicesSheet = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "qrcode.viewfinder")
                            .foregroundColor(.blue)
                        Text("Connecter Pronote / Mon Bureau Numérique")
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var compactTableInsightSection: some View {
        let insight = viewModel.selectedDayInsight
        let isToday = Calendar.current.isDateInToday(viewModel.selectedDate)

        return Section {
            Button {
                AppHaptics.selection()
                showRangeChecker = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: insight.absentCount > 0 ? "exclamationmark.triangle.fill" : "sparkles")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(insight.absentCount > 0 ? .orange : .red)

                    VStack(alignment: .leading, spacing: 2) {
                        if !isToday {
                            Text(selectedDateTitle)
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.red)
                        }
                        Text(insight.liveStatusHeadline)
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.primary)
                            .lineLimit(2)
                        if let first = insight.firstActiveCourseText {
                            Text(first)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    if insight.absentCount > 0 {
                        Text("\(insight.absentCount) absent")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.16), in: Capsule())
                            .foregroundColor(.orange)
                            .fixedSize()
                    }

                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var weekTableSection: some View {
        Section {
            CalendarWeekTableView(
                layout: viewModel.weekTableLayout,
                selectedDate: viewModel.selectedDate,
                hasAnySourceConfigured: !viewModel.services.isEmpty || viewModel.phoneAuthStatus.canReadEvents,
                onShiftWeek: { delta in
                    viewModel.shiftSelectedWeek(by: delta)
                },
                onJumpToToday: {
                    viewModel.jumpToToday()
                },
                onToggleWeekend: {
                    viewModel.toggleTableWeekend()
                },
                onSelectDay: { day in
                    viewModel.selectDayFromTable(day)
                },
                onSelectEvent: { event in
                    inspectedEvent = event
                },
                onOpenServices: {
                    showServicesSheet = true
                },
                onCreateEvent: {
                    showEventEditor = true
                }
            )
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private var insightSection: some View {
        let insight = viewModel.selectedDayInsight
        return Section {
            Button {
                AppHaptics.selection()
                showRangeChecker = true
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: insight.absentCount > 0 ? "exclamationmark.triangle.fill" : "sparkles")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(insight.absentCount > 0 ? .orange : .red)

                        Text(insight.liveStatusHeadline)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                            .lineLimit(2)

                        Spacer(minLength: 4)

                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.secondary)
                    }

                    if let first = insight.firstActiveCourseText {
                        Label("Début : \(first)", systemImage: "sunrise.fill")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    if let last = insight.lastActiveCourseText {
                        Label(last, systemImage: "sunset.fill")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    if insight.absentCount > 0 || viewModel.hiddenDuplicatesCount > 0 {
                        HStack(spacing: 8) {
                            if viewModel.hiddenDuplicatesCount > 0 {
                                Text("\(viewModel.hiddenDuplicatesCount) doublon(s) fusionné(s)")
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.teal.opacity(0.14), in: Capsule())
                                    .foregroundColor(.teal)
                            }

                            if insight.absentCount > 0 {
                                Text("\(insight.absentCount) absence/annulé")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.orange.opacity(0.16), in: Capsule())
                                    .foregroundColor(.orange)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var datePickerSection: some View {
        Section {
            DatePicker(
                "Date",
                selection: $viewModel.selectedDate,
                displayedComponents: [.date]
            )
            .datePickerStyle(.graphical)
            .tint(.red)
        } header: {
            HStack {
                Text(selectedDateTitle)
                Spacer()
                if !Calendar.current.isDateInToday(viewModel.selectedDate) {
                    Button("Aujourd'hui") {
                        viewModel.jumpToToday()
                    }
                    .font(.caption.weight(.semibold))
                    .textCase(nil)
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    private var selectedDayEventsSection: some View {
        Section {
            let dayEvents = viewModel.eventsForSelectedDate
            if dayEvents.isEmpty {
                emptyDayRow
            } else {
                ForEach(dayEvents) { ev in
                    eventButtonRow(ev)
                }
            }
        } header: {
            Text("Programme du jour (\(viewModel.eventsForSelectedDate.count))")
        }
    }

    @ViewBuilder
    private var upcomingEventsSections: some View {
        let grouped = viewModel.upcomingGroupedDays
        if grouped.isEmpty {
            Section {
                emptyDayRow
            }
        } else {
            ForEach(grouped, id: \.dayStart) { group in
                Section(group.label) {
                    ForEach(group.events) { ev in
                        eventButtonRow(ev)
                    }
                }
            }
        }
    }

    private func eventButtonRow(_ event: CalendarUnifiedEvent) -> some View {
        Button {
            AppHaptics.selection()
            inspectedEvent = event
        } label: {
            CalendarEventRowView(
                event: event,
                isConflict: viewModel.conflictEventIDs.contains(event.id)
            )
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            if event.source.isPhoneSource {
                if case .phone(_, _, _, _, _, let isEditable) = event.source, isEditable {
                    Button(role: .destructive) {
                        viewModel.deletePhoneEvent(event)
                    } label: {
                        Label("Supprimer", systemImage: "trash")
                    }
                }
            } else {
                Button {
                    viewModel.addSingleEventToPhone(
                        event,
                        calendarID: viewModel.writablePhoneCalendars.first?.id
                    )
                } label: {
                    Label("Sur iPhone", systemImage: "iphone.and.arrow.forward")
                }
                .tint(.red)
            }
        }
    }

    private var emptyDayRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Aucun événement prévu")
                .font(.subheadline.weight(.medium))
            Text("Ajoute Pronote, Mon Bureau Numérique ou connecte le calendrier du téléphone pour afficher ton emploi du temps.")
                .font(.caption)
                .foregroundColor(.secondary)
            HStack(spacing: 10) {
                Button("Configurer un service") {
                    AppHaptics.selection()
                    showServicesSheet = true
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(.red)

                Button("Nouvel événement") {
                    AppHaptics.selection()
                    showEventEditor = true
                }
                .font(.caption.weight(.medium))
                .buttonStyle(.bordered)
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 6)
    }

    private var summaryHeadline: String {
        let serviceCount = viewModel.services.filter(\.isEnabled).count
        let phoneLabel = viewModel.phoneAuthStatus.canReadEvents ? "iPhone connecté" : "iPhone non connecté"
        if serviceCount == 0 {
            return phoneLabel
        }
        return "\(serviceCount) service(s) • \(phoneLabel)"
    }

    private var summarySubline: String {
        if viewModel.services.isEmpty {
            return "Ajoute Pronote, Mon Bureau Numérique ou un lien iCal"
        }
        return viewModel.services.filter(\.isEnabled).map(\.name).joined(separator: ", ")
    }

    private var selectedDateTitle: String {
        Self.sectionDateFormatter.string(from: viewModel.selectedDate).capitalized
    }

    private static let sectionDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "EEEE d MMMM"
        return f
    }()
}

private struct CalendarEventRowView: View {
    let event: CalendarUnifiedEvent
    let isConflict: Bool

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(event.isCancelled ? Color.orange : (isConflict ? Color.purple : event.source.accentColor))
                .frame(width: 4)
                .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(event.formattedTimeRange)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundColor(event.isHappeningNow ? .red : .secondary)

                    if event.isHappeningNow && !event.isCancelled {
                        Text("En cours")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.red.opacity(0.16), in: Capsule())
                            .foregroundColor(.red)
                    } else if event.isCancelled {
                        Text(event.absenceReason ?? "Annulé")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundColor(.orange)
                    } else if event.modificationKind == .modifiedOrRoomChanged {
                        Text("Modifié")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.blue.opacity(0.16), in: Capsule())
                            .foregroundColor(.blue)
                    }

                    if isConflict {
                        Text("Conflit")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.purple.opacity(0.16), in: Capsule())
                            .foregroundColor(.purple)
                    }

                    Spacer(minLength: 4)

                    Label(event.source.displayLabel, systemImage: event.source.symbolName)
                        .font(.caption2.weight(.medium))
                        .foregroundColor(event.source.accentColor)
                        .lineLimit(1)
                }

                Text(event.title)
                    .font(.subheadline.weight(.semibold))
                    .strikethrough(event.isCancelled)
                    .foregroundColor(event.isCancelled ? .secondary : .primary)
                    .lineLimit(2)

                if let location = event.location, !location.isEmpty {
                    Label(location, systemImage: "mappin.and.ellipse")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

private struct CalendarEventDetailSheet: View {
    let event: CalendarUnifiedEvent
    let writablePhoneCalendars: [PhoneCalendarInfo]
    let canWriteToPhone: Bool
    let onAddToPhone: (String?) -> Void
    let onDeletePhoneEvent: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedTargetCalendarID: String = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(event.source.accentColor)
                            .frame(width: 12, height: 12)
                        Text(event.source.displayLabel)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        if event.isCancelled {
                            Text(event.absenceReason ?? "Annulé")
                                .font(.caption.weight(.bold))
                                .foregroundColor(.orange)
                        } else if event.modificationKind == .modifiedOrRoomChanged {
                            Text("Modifié")
                                .font(.caption.weight(.bold))
                                .foregroundColor(.blue)
                        }
                    }

                    Text(event.title)
                        .font(.headline)
                        .strikethrough(event.isCancelled)

                    Label(
                        "\(event.formattedDayHeader) • \(event.formattedTimeRange)",
                        systemImage: "clock"
                    )
                    .font(.subheadline)

                    if let loc = event.location, !loc.isEmpty {
                        Label(loc, systemImage: "mappin.and.ellipse")
                            .font(.subheadline)
                    }

                    if !event.mergedSources.isEmpty {
                        Label(
                            "Dédupliqué entre : \(event.mergedSources.joined(separator: ", "))",
                            systemImage: "arrow.triangle.merge"
                        )
                        .font(.caption)
                        .foregroundColor(.teal)
                    }
                }

                if let notes = event.notes, !notes.isEmpty {
                    Section("Détails et notes") {
                        Text(notes)
                            .font(.body)
                            .textSelection(.enabled)
                    }
                }

                if !event.source.isPhoneSource {
                    Section("Calendrier du téléphone") {
                        if !writablePhoneCalendars.isEmpty {
                            Picker("Calendrier cible", selection: $selectedTargetCalendarID) {
                                ForEach(writablePhoneCalendars) { cal in
                                    Text(cal.title).tag(cal.id)
                                }
                            }
                        }
                        Button {
                            onAddToPhone(selectedTargetCalendarID.isEmpty ? nil : selectedTargetCalendarID)
                            dismiss()
                        } label: {
                            Label(
                                canWriteToPhone ? "Ajouter au calendrier iPhone" : "Connecter et ajouter à l'iPhone",
                                systemImage: "iphone.and.arrow.forward"
                            )
                        }
                    }
                } else if case .phone(_, _, _, _, _, let isEditable) = event.source, isEditable {
                    Section {
                        Button(role: .destructive) {
                            onDeletePhoneEvent()
                            dismiss()
                        } label: {
                            Label("Supprimer du calendrier iPhone", systemImage: "trash")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Événement")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fermer") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                if selectedTargetCalendarID.isEmpty, let first = writablePhoneCalendars.first?.id {
                    selectedTargetCalendarID = first
                }
            }
        }
    }
}

/// Vérificateur de plage horaire précis : répond immédiatement ce qui est prévu de telle heure à telle heure.
private struct CalendarTimeRangeCheckerSheet: View {
    @ObservedObject var viewModel: CalendarViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var targetDay: Date
    @State private var startTime: Date
    @State private var endTime: Date

    init(viewModel: CalendarViewModel) {
        self.viewModel = viewModel
        let baseDay = viewModel.selectedDate
        let cal = Calendar.current
        let nowHour = cal.component(.hour, from: Date())
        let defStart = cal.date(bySettingHour: min(max(nowHour, 8), 20), minute: 0, second: 0, of: baseDay) ?? baseDay
        _targetDay = State(initialValue: baseDay)
        _startTime = State(initialValue: defStart)
        _endTime = State(initialValue: defStart.addingTimeInterval(7200))
    }

    private var combinedRange: (start: Date, end: Date) {
        let cal = Calendar.current
        let dayComp = cal.dateComponents([.year, .month, .day], from: targetDay)
        let sComp = cal.dateComponents([.hour, .minute], from: startTime)
        let eComp = cal.dateComponents([.hour, .minute], from: endTime)

        var mergedStart = DateComponents()
        mergedStart.year = dayComp.year
        mergedStart.month = dayComp.month
        mergedStart.day = dayComp.day
        mergedStart.hour = sComp.hour
        mergedStart.minute = sComp.minute

        var mergedEnd = DateComponents()
        mergedEnd.year = dayComp.year
        mergedEnd.month = dayComp.month
        mergedEnd.day = dayComp.day
        mergedEnd.hour = eComp.hour
        mergedEnd.minute = eComp.minute

        let sDate = cal.date(from: mergedStart) ?? targetDay
        let rawEnd = cal.date(from: mergedEnd) ?? sDate.addingTimeInterval(3600)
        let eDate = rawEnd > sDate ? rawEnd : sDate.addingTimeInterval(1800)
        return (sDate, eDate)
    }

    private var analysis: ScheduleRangeAnalysis {
        let r = combinedRange
        return viewModel.evaluateRange(start: r.start, end: r.end)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Choisir le créneau") {
                    DatePicker("Jour", selection: $targetDay, displayedComponents: [.date])
                    DatePicker("De", selection: $startTime, displayedComponents: [.hourAndMinute])
                    DatePicker("À", selection: $endTime, displayedComponents: [.hourAndMinute])

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            presetButton("Maintenant (1h)") {
                                targetDay = Date()
                                startTime = Date()
                                endTime = Date().addingTimeInterval(3600)
                            }
                            presetButton("Matin (08h-12h)") {
                                applyHourPreset(startH: 8, startM: 0, endH: 12, endM: 0, dayOffset: 0)
                            }
                            presetButton("Après-midi (13h30-18h)") {
                                applyHourPreset(startH: 13, startM: 30, endH: 18, endM: 0, dayOffset: 0)
                            }
                            presetButton("Demain matin") {
                                applyHourPreset(startH: 8, startM: 0, endH: 12, endM: 0, dayOffset: 1)
                            }
                        }
                        .padding(.horizontal, 2)
                        .padding(.vertical, 2)
                    }
                }

                Section("Réponse") {
                    HStack(spacing: 12) {
                        Image(systemName: analysis.hasClass ? "calendar.badge.clock" : (analysis.hasTeacherAbsence ? "person.crop.circle.badge.xmark" : "checkmark.circle.fill"))
                            .font(.title2.weight(.semibold))
                            .foregroundColor(analysis.hasClass ? .red : (analysis.hasTeacherAbsence ? .orange : .green))

                        VStack(alignment: .leading, spacing: 3) {
                            Text(verdictTitle)
                                .font(.headline)
                            Text(analysis.humanSummary)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                if !analysis.activeEvents.isEmpty {
                    Section("Cours / événements maintenus (\(analysis.activeEvents.count))") {
                        ForEach(analysis.activeEvents) { ev in
                            CalendarEventRowView(
                                event: ev,
                                isConflict: viewModel.conflictEventIDs.contains(ev.id)
                            )
                        }
                    }
                }

                if !analysis.cancelledOrAbsentEvents.isEmpty {
                    Section("Absences professeurs / annulés (\(analysis.cancelledOrAbsentEvents.count))") {
                        ForEach(analysis.cancelledOrAbsentEvents) { ev in
                            CalendarEventRowView(event: ev, isConflict: false)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Vérifier un créneau")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fermer") {
                        dismiss()
                    }
                }
            }
        }
    }

    private var verdictTitle: String {
        if analysis.hasClass {
            return "Tu as cours / événement (\(analysis.activeEvents.count))"
        }
        if analysis.hasTeacherAbsence {
            return "Libre (professeur absent / annulé)"
        }
        return "Libre sur ce créneau"
    }

    private func presetButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            AppHaptics.selection()
            action()
        } label: {
            Text(title)
                .font(.caption.weight(.medium))
        }
        .buttonStyle(.bordered)
        .tint(.red)
    }

    private func applyHourPreset(startH: Int, startM: Int, endH: Int, endM: Int, dayOffset: Int) {
        let cal = Calendar.current
        let base = cal.date(byAdding: .day, value: dayOffset, to: Date()) ?? Date()
        targetDay = base
        startTime = cal.date(bySettingHour: startH, minute: startM, second: 0, of: base) ?? base
        endTime = cal.date(bySettingHour: endH, minute: endM, second: 0, of: base) ?? base
    }
}
