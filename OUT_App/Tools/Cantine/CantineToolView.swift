import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Vue principale de l'outil Cantine IA (recherche de lycée, analyse PDF/ENT par IA et affichage daté des menus).
struct CantineToolView: View {
    @ObservedObject var viewModel: CantineViewModel

    @State private var showAISettings = false
    @State private var showSchoolPicker = false
    @State private var showLastMealQuestion = false
    @State private var showPDFImporter = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var inspectedDay: CantineDayMenu?
    @State private var selectedTableDayID: String?
    @State private var isConfigExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        List {
            if let result = viewModel.menuResult {
                compactControlsSection(result)

                if isConfigExpanded {
                    configurationSection
                }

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
                    emptyMenuGuideSection
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Cantine IA")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    AppHaptics.selection()
                    showSchoolPicker = true
                } label: {
                    Image(systemName: "building.columns")
                }

                Button {
                    AppHaptics.selection()
                    showAISettings = true
                } label: {
                    Image(systemName: "key.fill")
                }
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
                Task {
                    await viewModel.searchOnlineAndAnalyzeWithAI()
                }
            }
        }
        .sheet(item: $inspectedDay) { day in
            CantineDayDetailSheet(day: day)
        }
        .fileImporter(
            isPresented: $showPDFImporter,
            allowedContentTypes: [.pdf],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let first = urls.first {
                Task {
                    await viewModel.analyzeImportedPDF(at: first)
                }
            }
        }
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

    private func compactControlsSection(_ result: CantineMenuResult) -> some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: "building.columns.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.orange)

                VStack(alignment: .leading, spacing: 2) {
                    Text(result.schoolName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let week = result.weekSummary, !week.isEmpty {
                        Text(week)
                            .font(.caption)
                            .foregroundColor(.orange)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    AppHaptics.selection()
                    withAnimation(AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion)) {
                        isConfigExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(isConfigExpanded ? "Masquer" : "Options")
                        Image(systemName: isConfigExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.bold))
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.borderless)
            }

            HStack(spacing: 8) {
                Button {
                    AppHaptics.medium()
                    if !viewModel.hasConfiguredAPIKey {
                        showAISettings = true
                    } else if !viewModel.hasSchoolSelected {
                        showSchoolPicker = true
                    } else {
                        showLastMealQuestion = true
                    }
                } label: {
                    Label("Actualiser", systemImage: "magnifyingglass")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Color.orange, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.borderless)
                .disabled(viewModel.isSearchingMenus)

                Button {
                    AppHaptics.selection()
                    if !viewModel.hasConfiguredAPIKey {
                        showAISettings = true
                    } else {
                        showPDFImporter = true
                    }
                } label: {
                    Label("PDF", systemImage: "doc.richtext.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.orange)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.borderless)
                .disabled(viewModel.isSearchingMenus)

                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    Label("Photo", systemImage: "photo.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.orange)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.borderless)
                .disabled(viewModel.isSearchingMenus)
            }
        }
    }

    private var configurationSection: some View {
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
                        Text(viewModel.effectiveSchoolDisplayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                        if let school = viewModel.selectedSchool {
                            Text(school.subtitleLine)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            Text("Appuie pour rechercher ton lycée ou coller un lien")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    Spacer()

                    Text(viewModel.hasSchoolSelected ? "Changer" : "Choisir")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.orange)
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
                        Text("\(viewModel.aiConfig.provider.displayName) • \(viewModel.aiConfig.effectiveModelName)")
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        Text(viewModel.hasConfiguredAPIKey ? "Clé API configurée (Trousseau)" : "Ajoute une clé API pour analyser les menus")
                            .font(.caption)
                            .foregroundColor(viewModel.hasConfiguredAPIKey ? .secondary : .red)
                    }

                    Spacer()

                    Text(viewModel.hasConfiguredAPIKey ? "Réglages" : "Configurer")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.orange)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Toggle("Chercher aussi dans les lycées / collèges du secteur", isOn: $viewModel.searchSameAreaSchools)
                .font(.subheadline)
                .tint(.orange)

            Button {
                AppHaptics.medium()
                if !viewModel.hasConfiguredAPIKey {
                    showAISettings = true
                } else if !viewModel.hasSchoolSelected {
                    showSchoolPicker = true
                } else {
                    showLastMealQuestion = true
                }
            } label: {
                HStack {
                    Spacer()
                    Label("Rechercher le menu avec l'IA", systemImage: "magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                }
                .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .disabled(viewModel.isSearchingMenus)

            HStack(spacing: 10) {
                Button {
                    AppHaptics.selection()
                    if !viewModel.hasConfiguredAPIKey {
                        showAISettings = true
                    } else {
                        showPDFImporter = true
                    }
                } label: {
                    Label("Importer un PDF", systemImage: "doc.richtext.fill")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.orange)

                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    Label("Capture / Photo", systemImage: "photo.fill")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.orange)
            }
            .disabled(viewModel.isSearchingMenus)
        } header: {
            Text("Lycée et assistant IA")
        } footer: {
            Text("Si le menu est protégé dans Mon Bureau Numérique élève, importe directement le PDF ou une capture d'écran ci-dessus.")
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
            }
            .padding(.vertical, 4)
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

                    Spacer()

                    if let rawURL = result.sourceURLString, let url = URL(string: rawURL) {
                        Link("Source", destination: url)
                            .font(.caption.weight(.semibold))
                    }

                    Button("Effacer") {
                        viewModel.clearCachedMenu()
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .foregroundColor(.secondary)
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
            }
            .padding(.vertical, 4)
        } header: {
            Text("Source et analyse IA")
        }
    }

    @ViewBuilder
    private func menuDaysSection(_ result: CantineMenuResult) -> some View {
        if result.days.isEmpty {
            Section("Résultat") {
                Text("Aucun plat daté trouvé dans les sources analysées. Essaie d'importer le PDF du menu ou de préciser le lien Mon Bureau Numérique dans Choisir mon lycée.")
                    .font(.caption)
                    .foregroundColor(.secondary)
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
