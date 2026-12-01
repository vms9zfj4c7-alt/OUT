import SwiftUI

/// Vue principale de l'outil Calendrier & Services (Pronote, MBN, iCal, EventKit iPhone).
struct CalendarToolView: View {
    @ObservedObject var viewModel: CalendarViewModel

    @State private var showServicesSheet = false
    @State private var showEventEditor = false
    @State private var inspectedEvent: CalendarUnifiedEvent?

    var body: some View {
        List {
            controlsSection

            if viewModel.viewMode == .day {
                datePickerSection
                selectedDayEventsSection
            } else {
                upcomingEventsSections
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Calendrier")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $viewModel.searchText, prompt: "Cours, salle, service, événement...")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    AppHaptics.selection()
                    showEventEditor = true
                } label: {
                    Image(systemName: "plus")
                }

                Button {
                    AppHaptics.light()
                    Task { await viewModel.refreshAllServices() }
                } label: {
                    if viewModel.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(viewModel.isRefreshing)

                Button {
                    AppHaptics.selection()
                    showServicesSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
            }
        }
        .sheet(isPresented: $showServicesSheet) {
            CalendarServicesSheet(viewModel: viewModel)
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

            HStack(spacing: 10) {
                LivePulseBeacon(
                    color: viewModel.phoneAuthStatus.canReadEvents ? .green : .orange,
                    isPulsing: viewModel.isRefreshing,
                    dotSize: 8
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(summaryHeadline)
                        .font(.subheadline.weight(.semibold))
                    Text(summarySubline)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if !viewModel.phoneAuthStatus.canReadEvents {
                    Button(viewModel.phoneAuthStatus == .denied ? "Réglages" : "Connecter iPhone") {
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
                } else {
                    Button("Services") {
                        AppHaptics.selection()
                        showServicesSheet = true
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                }
            }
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
            CalendarEventRowView(event: event)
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

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(event.isCancelled ? Color.orange : event.source.accentColor)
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
                        Text("Annulé")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundColor(.orange)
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
                            Text("Annulé")
                                .font(.caption.weight(.bold))
                                .foregroundColor(.orange)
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
