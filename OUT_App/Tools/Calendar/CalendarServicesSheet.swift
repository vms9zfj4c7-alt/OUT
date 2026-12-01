import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Gestion des services externes (Pronote, Mon Bureau Numérique, iCal) et du Calendrier iPhone.
struct CalendarServicesSheet: View {
    @ObservedObject var viewModel: CalendarViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var editingDraft: ServiceDraft?
    @State private var isImportingICS = false
    @State private var importProvider: CalendarServiceProvider = .pronote

    struct ServiceDraft: Identifiable {
        let id = UUID()
        let existingID: UUID?
        var provider: CalendarServiceProvider
        var name: String
        var feedURL: String
        var color: CalendarColorToken
        var syncToPhone: Bool
    }

    private var icsContentTypes: [UTType] {
        var list: [UTType] = []
        if let ics = UTType(filenameExtension: "ics") {
            list.append(ics)
        }
        if let calType = UTType("public.calendar-event") {
            list.append(calType)
        }
        list.append(.plainText)
        return list
    }

    var body: some View {
        NavigationStack {
            List {
                phoneCalendarSection
                quickAddProvidersSection
                configuredServicesSection
                if viewModel.phoneAuthStatus.canReadEvents && !viewModel.phoneCalendars.isEmpty {
                    phoneCalendarsListSection
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Services et Calendrier")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Terminé") {
                        AppHaptics.light()
                        dismiss()
                    }
                }
            }
            .sheet(item: $editingDraft) { draft in
                CalendarServiceEditorSheet(
                    initialDraft: draft,
                    onSave: { updated in
                        Task {
                            await viewModel.addOrUpdateService(
                                existingID: updated.existingID,
                                provider: updated.provider,
                                name: updated.name,
                                feedURL: updated.feedURL,
                                color: updated.color,
                                syncToPhone: updated.syncToPhone
                            )
                        }
                    },
                    onImportFile: { provider in
                        importProvider = provider
                        editingDraft = nil
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 350_000_000)
                            isImportingICS = true
                        }
                    }
                )
            }
            .fileImporter(
                isPresented: $isImportingICS,
                allowedContentTypes: icsContentTypes,
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let first = urls.first {
                    Task {
                        await viewModel.importICSFile(
                            at: first,
                            provider: importProvider,
                            name: importProvider.defaultServiceName,
                            color: importProvider.defaultColor,
                            syncToPhone: viewModel.phoneAuthStatus.canWriteEvents
                        )
                    }
                }
            }
        }
    }

    private var phoneCalendarSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "iphone.gen3")
                    .font(.title3.weight(.semibold))
                    .foregroundColor(viewModel.phoneAuthStatus.canReadEvents ? .green : .red)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Calendrier du téléphone")
                        .font(.subheadline.weight(.semibold))
                    Text(viewModel.phoneAuthStatus.statusLabel)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer(minLength: 6)

                switch viewModel.phoneAuthStatus {
                case .notDetermined:
                    Button("Connecter") {
                        AppHaptics.selection()
                        Task {
                            await viewModel.connectPhoneCalendar()
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                case .denied, .writeOnly:
                    Button("Réglages") {
                        AppHaptics.selection()
                        viewModel.openAppSettings()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                case .authorized:
                    Button("Actualiser") {
                        AppHaptics.light()
                        viewModel.refreshPhoneCalendarsAndEvents()
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.bordered)
                case .restricted:
                    EmptyView()
                }
            }

            if viewModel.phoneAuthStatus.canReadEvents {
                Toggle("Afficher les événements de l'iPhone", isOn: $viewModel.showPhoneEvents)
            }
            Toggle("Fusionner les doublons (Pronote / MBN / iPhone)", isOn: $viewModel.hideDuplicates)
        } header: {
            Text("Connexion iPhone (EventKit)")
        } footer: {
            Text("Permet d'afficher tes calendriers Apple/iCloud, de copier Pronote ou Mon Bureau Numérique sur l'iPhone et d'éviter les cours en double.")
        }
    }

    private var quickAddProvidersSection: some View {
        Section {
            ForEach(CalendarServiceProvider.allCases) { provider in
                Button {
                    AppHaptics.selection()
                    editingDraft = ServiceDraft(
                        existingID: nil,
                        provider: provider,
                        name: provider.defaultServiceName,
                        feedURL: "",
                        color: provider.defaultColor,
                        syncToPhone: viewModel.phoneAuthStatus.canWriteEvents
                    )
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: provider.symbolName)
                            .font(.body.weight(.semibold))
                            .foregroundColor(provider.defaultColor.color)
                            .frame(width: 26)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Ajouter \(provider.displayName)")
                                .font(.subheadline.weight(.medium))
                                .foregroundColor(.primary)
                            Text("Lien iCal (.ics / webcal://) ou import de fichier")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        Spacer()

                        Image(systemName: "plus.circle.fill")
                            .foregroundColor(provider.defaultColor.color)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Ajouter un service scolaire ou agenda")
        }
    }

    private var configuredServicesSection: some View {
        Section {
            if viewModel.services.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "calendar.badge.plus")
                        .foregroundColor(.secondary)
                    Text("Aucun service configuré pour le moment.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else {
                ForEach(viewModel.services) { service in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(service.color.color)
                                .frame(width: 10, height: 10)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(service.name)
                                    .font(.subheadline.weight(.semibold))
                                Text("\(service.provider.displayName) • \(service.cachedEvents.count) événement(s)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            Toggle("", isOn: Binding(
                                get: { service.isEnabled },
                                set: { _ in viewModel.toggleServiceEnabled(service.id) }
                            ))
                            .labelsHidden()
                        }

                        if let err = service.lastError {
                            Text(err)
                                .font(.caption2)
                                .foregroundColor(.red)
                        } else if let last = service.lastSyncDate {
                            Text("Actualisé \(OUTFormatters.formatDate(last))")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }

                        HStack(spacing: 8) {
                            if service.hasRemoteFeed {
                                Button {
                                    AppHaptics.light()
                                    Task { await viewModel.refreshService(service.id) }
                                } label: {
                                    Label("Actualiser", systemImage: "arrow.clockwise")
                                        .font(.caption.weight(.medium))
                                }
                                .buttonStyle(.bordered)
                            }

                            Button {
                                AppHaptics.selection()
                                viewModel.syncServiceNowToPhone(service.id)
                            } label: {
                                Label(
                                    service.syncToPhoneCalendar ? "Synchro iPhone OK" : "Copier sur iPhone",
                                    systemImage: "iphone.and.arrow.forward"
                                )
                                .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .tint(service.color.color)

                            Spacer()

                            Button("Modifier") {
                                AppHaptics.selection()
                                editingDraft = ServiceDraft(
                                    existingID: service.id,
                                    provider: service.provider,
                                    name: service.name,
                                    feedURL: service.feedURLString,
                                    color: service.color,
                                    syncToPhone: service.syncToPhoneCalendar
                                )
                            }
                            .font(.caption.weight(.medium))
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.vertical, 4)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            viewModel.deleteService(service.id)
                        } label: {
                            Label("Supprimer", systemImage: "trash")
                        }
                    }
                }
            }
        } header: {
            Text("Mes services connectés")
        }
    }

    private var phoneCalendarsListSection: some View {
        Section {
            ForEach(viewModel.phoneCalendars) { cal in
                let selected = viewModel.selectedPhoneCalendarIDs.contains(cal.id)
                Button {
                    AppHaptics.selection()
                    viewModel.togglePhoneCalendar(id: cal.id)
                } label: {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(cal.color)
                            .frame(width: 10, height: 10)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(cal.title)
                                .font(.subheadline)
                                .foregroundColor(.primary)
                            Text(cal.sourceTitle)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }

                        Spacer()

                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(selected ? .red : .secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Calendriers iPhone affichés dans OUT")
        }
    }
}

/// Formulaire d'ajout ou d'édition d'un service calendrier (Pronote, MBN, iCal).
private struct CalendarServiceEditorSheet: View {
    @State var draft: CalendarServicesSheet.ServiceDraft
    let onSave: (CalendarServicesSheet.ServiceDraft) -> Void
    let onImportFile: (CalendarServiceProvider) -> Void

    @Environment(\.dismiss) private var dismiss

    init(
        initialDraft: CalendarServicesSheet.ServiceDraft,
        onSave: @escaping (CalendarServicesSheet.ServiceDraft) -> Void,
        onImportFile: @escaping (CalendarServiceProvider) -> Void
    ) {
        _draft = State(initialValue: initialDraft)
        self.onSave = onSave
        self.onImportFile = onImportFile
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Type de service", selection: $draft.provider) {
                        ForEach(CalendarServiceProvider.allCases) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }

                    TextField("Nom affiché (ex. Pronote)", text: $draft.name)
                } header: {
                    Text("Service")
                } footer: {
                    Text(draft.provider.setupHint)
                }

                Section {
                    TextField(draft.provider.urlPlaceholder, text: $draft.feedURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button {
                        if let clip = UIPasteboard.general.string {
                            draft.feedURL = clip.trimmingCharacters(in: .whitespacesAndNewlines)
                            AppHaptics.light()
                        }
                    } label: {
                        Label("Coller le lien iCal du presse-papiers", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.borderless)

                    Button {
                        AppHaptics.selection()
                        onImportFile(draft.provider)
                    } label: {
                        Label("Ou importer un fichier .ics local", systemImage: "doc.badge.plus")
                    }
                    .buttonStyle(.borderless)
                } header: {
                    Text("Adresse du flux iCal (.ics / webcal://)")
                }

                Section("Couleur et synchronisation") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(CalendarColorToken.allCases) { token in
                                let isSelected = (draft.color == token)
                                Button {
                                    AppHaptics.selection()
                                    draft.color = token
                                } label: {
                                    Circle()
                                        .fill(token.color)
                                        .frame(width: 28, height: 28)
                                        .overlay {
                                            if isSelected {
                                                Image(systemName: "checkmark")
                                                    .font(.caption.weight(.bold))
                                                    .foregroundColor(.white)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    Toggle("Synchroniser dans Calendrier iPhone", isOn: $draft.syncToPhone)
                }
            }
            .navigationTitle(draft.existingID == nil ? "Nouveau service" : "Modifier le service")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        AppHaptics.success()
                        onSave(draft)
                        dismiss()
                    }
                    .disabled(draft.feedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft.existingID == nil)
                }
            }
        }
    }
}
