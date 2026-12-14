import SwiftUI
import UIKit

/// Réglages du fournisseur d'API IA (OpenAI, Gemini, Groq, Mistral, API personnalisée) et clé Keychain.
struct CantineAISettingsSheet: View {
    @ObservedObject var viewModel: CantineViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var draftConfig: CantineAIConfig
    @State private var draftAPIKey: String
    @State private var revealKey = false
    @State private var isTesting = false
    @State private var testStatusMessage: String?
    @State private var testIsSuccess = false

    init(viewModel: CantineViewModel) {
        self.viewModel = viewModel
        _draftConfig = State(initialValue: viewModel.aiConfig)
        _draftAPIKey = State(initialValue: viewModel.apiKey)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Fournisseur IA", selection: $draftConfig.provider) {
                        ForEach(CantineAIProvider.allCases) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }
                    .onChange(of: draftConfig.provider) { newProvider in
                        draftConfig.modelName = newProvider.defaultModel
                        if newProvider != .custom {
                            draftConfig.customEndpointURL = ""
                        }
                        testStatusMessage = nil
                    }
                } header: {
                    Text("Fournisseur")
                } footer: {
                    Text(draftConfig.provider.helperNote)
                }

                Section {
                    HStack(spacing: 8) {
                        Group {
                            if revealKey {
                                TextField("Colle ta clé API", text: $draftAPIKey)
                            } else {
                                SecureField("Clé API secrète", text: $draftAPIKey)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                        Button {
                            AppHaptics.selection()
                            revealKey.toggle()
                        } label: {
                            Image(systemName: revealKey ? "eye.slash" : "eye")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }

                    Button {
                        if let clip = UIPasteboard.general.string {
                            draftAPIKey = clip.trimmingCharacters(in: .whitespacesAndNewlines)
                            AppHaptics.light()
                        }
                    } label: {
                        Label("Coller la clé du presse-papiers", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.borderless)
                } header: {
                    Text("Clé API (stockée dans le Trousseau iOS)")
                }

                Section {
                    TextField("Modèle (ex. \(draftConfig.provider.defaultModel))", text: $draftConfig.modelName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    if draftConfig.provider == .gemini {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(["gemini-2.5-flash", "gemini-2.5-flash-lite", "gemini-2.5-pro", "gemini-2.0-flash"], id: \.self) { modelOption in
                                    let isSelected = draftConfig.effectiveModelName == modelOption
                                    Button(modelOption) {
                                        AppHaptics.selection()
                                        draftConfig.modelName = modelOption
                                    }
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        isSelected ? Color.orange.opacity(0.20) : Color(uiColor: .tertiarySystemFill),
                                        in: Capsule()
                                    )
                                    .foregroundColor(isSelected ? .orange : .primary)
                                    .buttonStyle(.borderless)
                                }
                            }
                            .padding(.horizontal, 2)
                            .padding(.vertical, 3)
                        }
                    }

                    if draftConfig.provider == .custom || !draftConfig.customEndpointURL.isEmpty {
                        TextField("URL API (ex. \(draftConfig.provider.defaultBaseURL))", text: $draftConfig.customEndpointURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    if draftConfig.provider == .gemini {
                        Toggle("Recherche Google Search intégrée", isOn: $draftConfig.enableGeminiGoogleSearch)
                    }
                } header: {
                    Text("Modèle et options")
                } footer: {
                    if draftConfig.provider == .gemini {
                        Text("En cas d'erreur 429 (quota dépassé), essaie gemini-2.5-flash-lite, désactive Google Search ou passe sur Groq / Mistral.")
                    }
                }

                Section {
                    Button {
                        AppHaptics.selection()
                        isTesting = true
                        testStatusMessage = nil
                        Task {
                            let res = await viewModel.testAISettings(config: draftConfig, apiKey: draftAPIKey)
                            isTesting = false
                            switch res {
                            case .success(let txt):
                                testIsSuccess = true
                                testStatusMessage = "Connexion API valide : \(txt)"
                                AppHaptics.success()
                            case .failure(let err):
                                testIsSuccess = false
                                testStatusMessage = err.localizedDescription
                                AppHaptics.warning()
                            }
                        }
                    } label: {
                        HStack {
                            if isTesting {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "bolt.horizontal.circle.fill")
                            }
                            Text(isTesting ? "Test en cours..." : "Tester la connexion IA")
                        }
                    }
                    .disabled(isTesting || draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let testStatusMessage {
                        Text(testStatusMessage)
                            .font(.caption)
                            .foregroundColor(testIsSuccess ? .green : .red)
                    }
                }
            }
            .navigationTitle("Réglages API IA")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        viewModel.saveAISettings(config: draftConfig, apiKey: draftAPIKey)
                        dismiss()
                    }
                }
            }
        }
    }
}

/// Sélecteur de lycée / collège avec suggestions officielles de l'annuaire Éducation nationale.
struct SchoolPickerSheet: View {
    @ObservedObject var viewModel: CantineViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var manualName: String
    @State private var manualURL: String

    init(viewModel: CantineViewModel) {
        self.viewModel = viewModel
        _manualName = State(initialValue: viewModel.customSchoolName)
        _manualURL = State(initialValue: viewModel.customMenuURLString)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Type", selection: $viewModel.schoolFilter) {
                        ForEach(SchoolSearchFilter.allCases) { filter in
                            Text(filter.label).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)
                        TextField("Lycée, collège, ville ou code postal (ex. 51290)...", text: $viewModel.schoolSearchQuery)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                        if viewModel.isSearchingSchools {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                } header: {
                    Text("Rechercher un établissement ou un endroit")
                } footer: {
                    Text("Tape par exemple « 51290 » : l'app affiche aussi les lycées et collèges proches autour de cet endroit pour retrouver exactement le même menu.")
                }

                if !viewModel.schoolSuggestions.isEmpty {
                    Section("Établissements et secteur suggérés (\(viewModel.schoolSuggestions.count))") {
                        ForEach(viewModel.schoolSuggestions) { school in
                            Button {
                                viewModel.selectSchool(school)
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: school.isSectorSearchAnchor ? "mappin.and.ellipse" : "building.columns.fill")
                                        .font(.body.weight(.semibold))
                                        .foregroundColor(school.isSectorSearchAnchor ? .blue : .orange)
                                        .frame(width: 24)

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(school.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.primary)
                                        Text(school.subtitleLine)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                        if let web = school.websiteURLString, !web.isEmpty {
                                            Text(web)
                                                .font(.caption2)
                                                .foregroundColor(.blue)
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer(minLength: 4)

                                    if school.isSectorSearchAnchor {
                                        Text("Secteur")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.blue.opacity(0.14), in: Capsule())
                                            .foregroundColor(.blue)
                                    } else if school.hasCanteen {
                                        Text("Self")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.16), in: Capsule())
                                            .foregroundColor(.green)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else if let searchErr = viewModel.schoolSearchError, !viewModel.isSearchingSchools {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Erreur de recherche", systemImage: "wifi.exclamationmark")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.red)
                            Text(searchErr)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                } else if viewModel.schoolSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 && !viewModel.isSearchingSchools {
                    Section {
                        Text("Aucun établissement trouvé pour « \(viewModel.schoolSearchQuery) ». Tu peux saisir le nom ou le lien Mon Bureau Numérique ci-dessous.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Section {
                    TextField("Nom de l'établissement", text: $manualName)
                    TextField("Lien menu Mon Bureau Numérique ou .pdf (optionnel)", text: $manualURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button("Utiliser cet établissement / lien") {
                        viewModel.setCustomSchool(name: manualName, menuURL: manualURL)
                        AppHaptics.success()
                        dismiss()
                    }
                    .disabled(manualName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && manualURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("Saisie manuelle ou lien Mon Bureau Numérique")
                } footer: {
                    Text("Si le menu PDF est sur une page précise de Mon Bureau Numérique, colle directement son adresse ici pour que l'IA l'analyse en priorité.")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Choisir mon lycée")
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

/// Invite demandant quel est le dernier repas mangé pour que l'IA identifie le bon menu et calibre les dates.
struct LastMealQuestionSheet: View {
    @ObservedObject var viewModel: CantineViewModel
    let onLaunchSearch: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var mealInput: String
    @State private var timingInput: String

    init(viewModel: CantineViewModel, onLaunchSearch: @escaping () -> Void) {
        self.viewModel = viewModel
        self.onLaunchSearch = onLaunchSearch
        _mealInput = State(initialValue: viewModel.lastMealEaten)
        _timingInput = State(initialValue: viewModel.lastMealTimingHint)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Quel est le dernier repas que tu as mangé à la cantine ?")
                            .font(.headline)
                        Text("L'IA compare les menus de ton lycée et des lycées/collèges du même secteur (même code postal ou alentours) pour retrouver exactement le même menu et aligner les vraies dates.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)

                    TextField("Ex. Couscous, Steak frites, Poulet rôti...", text: $mealInput)
                        .textInputAutocapitalization(.sentences)

                    Picker("Quand ?", selection: $timingInput) {
                        ForEach(CantineViewModel.timingHints, id: \.self) { hint in
                            Text(hint).tag(hint)
                        }
                    }
                }

                Section {
                    Button {
                        viewModel.saveLastMealPreference(meal: mealInput, timing: timingInput)
                        dismiss()
                        onLaunchSearch()
                    } label: {
                        HStack {
                            Spacer()
                            Label("Trouver le bon menu avec l'IA", systemImage: "sparkles")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                    }
                    .tint(.orange)

                    Button {
                        dismiss()
                        onLaunchSearch()
                    } label: {
                        HStack {
                            Spacer()
                            Text("Rechercher sans modifier")
                                .font(.subheadline)
                            Spacer()
                        }
                    }
                }
            }
            .navigationTitle("Dernier repas mangé")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") {
                        dismiss()
                    }
                }
            }
        }
    }
}
