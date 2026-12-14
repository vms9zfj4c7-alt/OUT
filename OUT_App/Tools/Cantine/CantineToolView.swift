import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Vue principale de l'outil Cantine IA (recherche de lycée, analyse PDF/ENT par IA et affichage daté des menus).
struct CantineToolView: View {
    @ObservedObject var viewModel: CantineViewModel

    @State private var showAISettings = false
    @State private var showSchoolPicker = false
    @State private var showLastMealQuestion = false
    @State private var showDiscoveredSources = false
    @State private var showPDFImporter = false
    @State private var showPhotosPicker = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var inspectedDay: CantineDayMenu?
    @State private var selectedTableDayID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        List {
            if let result = viewModel.menuResult {
                compactControlsSection(result)

                if viewModel.isSearchingMenus {
                    loadingSection
                }

                menuDaysSection(result)
                menuHeaderSection(result)
            } else {
                configurationSection

                if viewModel.isSearchingMenus {
                    loadingSection
                } else {
                    if !viewModel.discoveredDocuments.isEmpty {
                        discoveredSourcesBannerSection
                    }
                    emptyMenuGuideSection
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Cantine IA")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button {
                        AppHaptics.medium()
                        triggerDirectSearchAction()
                    } label: {
                        Label("Rechercher en ligne", systemImage: "magnifyingglass")
                    }

                    Button {
                        AppHaptics.selection()
                        showLastMealQuestion = true
                    } label: {
                        Label("Calibrer avec le dernier repas", systemImage: "fork.knife")
                    }

                    Button {
                        AppHaptics.selection()
                        if !viewModel.hasConfiguredAPIKey {
                            showAISettings = true
                        } else {
                            showPDFImporter = true
                        }
                    } label: {
                        Label("Importer un PDF", systemImage: "doc.richtext")
                    }

                    Button {
                        AppHaptics.selection()
                        if !viewModel.hasConfiguredAPIKey {
                            showAISettings = true
                        } else {
                            showPhotosPicker = true
                        }
                    } label: {
                        Label("Importer une photo", systemImage: "photo")
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(viewModel.isSearchingMenus)
                .accessibilityLabel("Charger un menu")

                Menu {
                    Button {
                        AppHaptics.selection()
                        showSchoolPicker = true
                    } label: {
                        Label("Choisir mon lycée", systemImage: "building.columns")
                    }

                    Button {
                        AppHaptics.selection()
                        showAISettings = true
                    } label: {
                        Label("Réglages IA & clé API", systemImage: "sparkles")
                    }

                    Toggle("Lycées du même secteur", isOn: $viewModel.searchSameAreaSchools)

                    if !viewModel.discoveredDocuments.isEmpty {
                        Button {
                            AppHaptics.selection()
                            showDiscoveredSources = true
                        } label: {
                            Label("Sources trouvées (\(viewModel.discoveredDocuments.count))", systemImage: "doc.text.magnifyingglass")
                        }
                    }

                    if viewModel.menuResult != nil {
                        Divider()
                        Button(role: .destructive) {
                            AppHaptics.soft()
                            viewModel.clearCachedMenu()
                        } label: {
                            Label("Effacer le menu affiché", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Options Cantine")
            }
        }
        .sheet(isPresented: $showAISettings) {
            CantineAISettingsSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showSchoolPicker) {
            SchoolPickerSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showLastMealQuestion) {
            LastMealQuestionSheet(viewModel: viewModel) {
                viewModel.startMenuSearch()
            }
        }
        .sheet(isPresented: $showDiscoveredSources) {
            CantineDiscoveredSourcesSheet(viewModel: viewModel)
        }
        .sheet(item: $inspectedDay) { day in
            CantineDayDetailSheet(day: day)
        }
        .fileImporter(
            isPresented: $showPDFImporter,
            allowedContentTypes: [.pdf],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let first = urls.first {
                    Task {
                        await viewModel.analyzeImportedPDF(at: first)
                    }
                }
            case .failure(let error):
                viewModel.errorMessage = "Impossible d'ouvrir le PDF : \(error.localizedDescription)"
                AppHaptics.warning()
            }
        }
        .photosPicker(
            isPresented: $showPhotosPicker,
            selection: $selectedPhotoItem,
            matching: .images
        )
        .onChange(of: selectedPhotoItem) { newItem in
            guard let newItem else { return }
            selectedPhotoItem = nil
            Task {
                await viewModel.analyzeImportedPhoto(newItem)
            }
        }
        .onChange(of: viewModel.menuResult?.updatedAt) { _ in
            selectedTableDayID = nil
        }
        .alert("Cantine IA", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            if let msg = viewModel.errorMessage,
               msg.contains("429") || msg.contains("401") || msg.contains("403") || msg.contains("clé API") {
                Button("Réglages IA") {
                    viewModel.errorMessage = nil
                    showAISettings = true
                }
            }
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
    }

    private func triggerDirectSearchAction() {
        if !viewModel.hasSchoolSelected {
            showSchoolPicker = true
        } else {
            viewModel.startMenuSearch()
        }
    }

    private func triggerSearchAction() {
        if !viewModel.hasSchoolSelected {
            showSchoolPicker = true
        } else {
            viewModel.startMenuSearch()
        }
    }

    private func compactControlsSection(_ result: CantineMenuResult) -> some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "building.columns.fill")
                    .font(.body.weight(.semibold))
                    .foregroundColor(.orange)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(result.schoolName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let week = result.weekSummary, !week.isEmpty {
                        Text(week)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    if viewModel.isCachedMenuStale {
                        Text("Menu d'une semaine précédente — appuyez sur Actualiser")
                            .font(.caption2.weight(.medium))
                            .foregroundColor(.orange)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                Button {
                    AppHaptics.medium()
                    triggerSearchAction()
                } label: {
                    Label("Actualiser", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(.orange)
                .controlSize(.small)
                .fixedSize()
                .disabled(viewModel.isSearchingMenus)
            }
            .padding(.vertical, 2)
        }
    }

    private var configurationSection: some View {
        Group {
            Section {
                Button {
                    AppHaptics.selection()
                    showSchoolPicker = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "building.columns.fill")
                            .font(.body.weight(.semibold))
                            .foregroundColor(.orange)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Lycée")
                                .font(.body)
                                .foregroundColor(.primary)
                            Text(viewModel.hasSchoolSelected ? viewModel.effectiveSchoolDisplayName : "Choisir ton établissement")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    AppHaptics.selection()
                    showAISettings = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles")
                            .font(.body.weight(.semibold))
                            .foregroundColor(viewModel.hasConfiguredAPIKey ? .green : .red)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Assistant IA")
                                .font(.body)
                                .foregroundColor(.primary)
                            Text(
                                viewModel.hasConfiguredAPIKey
                                    ? "\(viewModel.aiConfig.provider.displayName) • \(viewModel.aiConfig.effectiveModelName)"
                                    : "Ajouter une clé API"
                            )
                            .font(.caption)
                            .foregroundColor(viewModel.hasConfiguredAPIKey ? .secondary : .red)
                            .lineLimit(1)
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Toggle("Lycées du même secteur", isOn: $viewModel.searchSameAreaSchools)
                    .tint(.orange)
            } header: {
                Text("Configuration")
            }

            Section {
                Button {
                    AppHaptics.medium()
                    triggerSearchAction()
                } label: {
                    Label("Rechercher le menu (IA)", systemImage: "magnifyingglass")
                        .font(.body.weight(.semibold))
                        .foregroundColor(.orange)
                }
                .disabled(viewModel.isSearchingMenus)

                Button {
                    AppHaptics.selection()
                    if !viewModel.hasConfiguredAPIKey {
                        showAISettings = true
                    } else {
                        showPDFImporter = true
                    }
                } label: {
                    Label("Importer un PDF", systemImage: "doc.richtext")
                }
                .disabled(viewModel.isSearchingMenus)

                Button {
                    AppHaptics.selection()
                    if !viewModel.hasConfiguredAPIKey {
                        showAISettings = true
                    } else {
                        showPhotosPicker = true
                    }
                } label: {
                    Label("Importer une photo ou capture", systemImage: "photo")
                }
                .disabled(viewModel.isSearchingMenus)
            } header: {
                Text("Charger le menu")
            } footer: {
                Text("Si le menu est dans Mon Bureau Numérique élève, importe directement le PDF ou une capture d'écran.")
            }
        }
    }

    private var loadingSection: some View {
        Section {
            HStack(spacing: 12) {
                ProgressView()
                VStack(alignment: .leading, spacing: 3) {
                    Text(viewModel.progressStepLabel.isEmpty ? "Analyse en cours..." : viewModel.progressStepLabel)
                        .font(.subheadline.weight(.medium))
                    if viewModel.discoveredDocsCount > 0 {
                        Text("\(viewModel.discoveredDocsCount) document(s) en cours de lecture")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                Button("Annuler", role: .destructive) {
                    viewModel.cancelMenuSearch()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .fixedSize()
            }
            .padding(.vertical, 4)
        }
    }

    private var discoveredSourcesBannerSection: some View {
        Section("Sources trouvées") {
            Button {
                AppHaptics.selection()
                showDiscoveredSources = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .foregroundColor(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(viewModel.discoveredDocuments.count) document(s) détecté(s)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                        Text("Ouvrir un PDF, analyser une autre semaine ou épingler le lien")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func menuHeaderSection(_ result: CantineMenuResult) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Label(result.sourceTitle, systemImage: "doc.text")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    if let rawURL = result.sourceURLString, let url = URL(string: rawURL) {
                        Link("Source", destination: url)
                            .font(.caption.weight(.semibold))
                            .fixedSize()
                    }
                }

                if let matched = result.matchedViaSchool, !matched.isEmpty {
                    Label("Menu exact trouvé via : \(matched)", systemImage: "scope")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.indigo)
                }

                if let explored = result.exploredSchoolsCount, explored > 1 {
                    Text("\(explored) lycées / collèges du même secteur comparés")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                if let explanation = result.aiExplanation, !explanation.isEmpty {
                    Text(explanation)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                if !viewModel.discoveredDocuments.isEmpty {
                    Button {
                        AppHaptics.selection()
                        showDiscoveredSources = true
                    } label: {
                        Label("Voir les \(viewModel.discoveredDocuments.count) sources trouvées", systemImage: "doc.on.doc")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .padding(.top, 2)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Source")
        }
    }

    @ViewBuilder
    private func menuDaysSection(_ result: CantineMenuResult) -> some View {
        if result.days.isEmpty {
            Section("Résultat") {
                VStack(alignment: .leading, spacing: 10) {
                    Text(viewModel.requiresENTLogin
                         ? "Le portail ENT de l'établissement demande une connexion élève/parent. Ouvrez le site, téléchargez le PDF du menu puis importez-le ici."
                         : "Aucun plat daté trouvé dans les sources analysées.")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    HStack(spacing: 8) {
                        Button("Coller un lien") {
                            showSchoolPicker = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Importer PDF") {
                            showPDFImporter = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)

                        if let siteURL = viewModel.selectedSchool?.normalizedWebsiteURL {
                            Link("Site lycée", destination: siteURL)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        } else {
            Section {
                Picker("Affichage", selection: $viewModel.displayMode) {
                    ForEach(CantineDisplayMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                if viewModel.displayMode == .table, let tableLayout = viewModel.menuTableLayout {
                    if tableLayout.columns.count > 1 {
                        CantineMenuDayFilterBar(
                            columns: tableLayout.columns,
                            selectedDayID: $selectedTableDayID
                        )
                        .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }

                    let displayedColumns: [CantineMenuTableLayout.DayColumn] = {
                        if let selectedID = selectedTableDayID,
                           let match = tableLayout.columns.first(where: { $0.id == selectedID }) {
                            return [match]
                        }
                        return tableLayout.columns
                    }()

                    ForEach(displayedColumns) { col in
                        CantineDayTableCard(column: col) { selectedDay in
                            inspectedDay = selectedDay
                        }
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 7, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                } else {
                    ForEach(result.days) { day in
                        CantineDayRowView(day: day)
                    }
                }
            } header: {
                Text("Menus de la semaine (\(result.days.count))")
            } footer: {
                if viewModel.displayMode == .table {
                    Text("Touche un jour ou un plat pour afficher la fiche complète et la partager.")
                }
            }
        }
    }

    private var emptyMenuGuideSection: some View {
        Section("Comment ça fonctionne") {
            VStack(alignment: .leading, spacing: 8) {
                Label("1. Choisis ton lycée dans la liste officielle", systemImage: "building.columns")
                    .font(.caption)
                Label("2. Renseigne ta clé API IA (Gemini, OpenAI, Groq, Mistral)", systemImage: "key")
                    .font(.caption)
                Label("3. Indique ton dernier repas mangé pour trouver le bon PDF et aligner les dates", systemImage: "fork.knife")
                    .font(.caption)
            }
            .foregroundColor(.secondary)
            .padding(.vertical, 4)
        }
    }
}

private struct CantineDayRowView: View {
    let day: CantineDayMenu

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(day.dayLabel)
                    .font(.subheadline.weight(.bold))

                if day.isToday {
                    Text("Aujourd'hui")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundColor(.orange)
                } else if day.isTomorrow {
                    Text("Demain")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.teal.opacity(0.16), in: Capsule())
                        .foregroundColor(.teal)
                }

                if day.matchedLastMeal {
                    Text("Dernier repas")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.indigo.opacity(0.16), in: Capsule())
                        .foregroundColor(.indigo)
                }

                Spacer()

                ShareLink(item: day.plainShareText) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }

            Text(day.mainCourse)
                .font(.body.weight(.semibold))
                .foregroundColor(.primary)

            VStack(alignment: .leading, spacing: 3) {
                if let starter = day.starter, !starter.isEmpty {
                    menuDetailLine(label: "Entrée", value: starter)
                }
                if let side = day.sideDish, !side.isEmpty {
                    menuDetailLine(label: "Accompagnement", value: side)
                }
                if let dairy = day.dairyOrCheese, !dairy.isEmpty {
                    menuDetailLine(label: "Laitage", value: dairy)
                }
                if let dessert = day.dessert, !dessert.isEmpty {
                    menuDetailLine(label: "Dessert", value: dessert)
                }
                if let notes = day.extraNotes, !notes.isEmpty {
                    Text(notes)
                        .font(.caption2)
                        .foregroundColor(.orange)
                        .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func menuDetailLine(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Text("\(label) :")
                .font(.caption.weight(.medium))
                .foregroundColor(.secondary)
            Text(value)
                .font(.caption)
                .foregroundColor(.primary)
        }
    }
}

private struct CantineDiscoveredSourcesSheet: View {
    @ObservedObject var viewModel: CantineViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if viewModel.discoveredDocuments.isEmpty {
                    Text("Aucune source détectée.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } else {
                    Section {
                        ForEach(viewModel.discoveredDocuments) { doc in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: doc.isPDF ? "doc.richtext.fill" : "doc.text")
                                        .foregroundColor(.orange)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(doc.title)
                                            .font(.subheadline.weight(.semibold))
                                            .lineLimit(2)
                                        if let school = doc.sourceSchoolName, !school.isEmpty {
                                            Text(school)
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    Spacer()
                                }

                                HStack(spacing: 10) {
                                    if viewModel.hasConfiguredAPIKey {
                                        Button("Analyser") {
                                            dismiss()
                                            Task {
                                                await viewModel.analyzeSpecificDocument(doc)
                                            }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(.orange)
                                        .controlSize(.mini)
                                        .fixedSize()
                                    }

                                    if let rawURL = doc.sourceURLString, let url = URL(string: rawURL) {
                                        Link("Ouvrir", destination: url)
                                            .font(.caption.weight(.semibold))
                                            .fixedSize()
                                    }

                                    Spacer()

                                    if let rawURL = doc.sourceURLString, !rawURL.isEmpty {
                                        Button {
                                            viewModel.pinMenuSourceURL(rawURL)
                                        } label: {
                                            Label("Épingler", systemImage: "pin")
                                                .font(.caption.weight(.medium))
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                        .fixedSize()
                                    }
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    } header: {
                        Text("\(viewModel.discoveredDocuments.count) document(s) classés par pertinence et date")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Sources trouvées")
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
}
