import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Feuille d'ajout de source (Magnet, .torrent, Liste Films/Jeux, Lien direct)

struct TorrentSourceInputSheet: View {
    @ObservedObject var viewModel: TorrentViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var inputText: String = ""
    @State private var directUnlockURL: String = ""
    @State private var showingFileImporter = false
    @State private var localFiles: [URL] = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ZStack(alignment: .topLeading) {
                        if inputText.isEmpty {
                            Text("Collez un lien magnet:?, un hash, l'URL d'un .torrent ou une liste entière de films / jeux vidéo (1 par ligne ou JSON)...")
                                .font(.footnote)
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 4)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $inputText)
                            .font(.callout)
                            .frame(minHeight: 110)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }

                    HStack(spacing: 10) {
                        Button {
                            if let clip = UIPasteboard.general.string {
                                inputText = clip
                            }
                            AppHaptics.light()
                        } label: {
                            Label("Coller", systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(.bordered)

                        Spacer()

                        Button {
                            let payload = inputText
                            Task {
                                await viewModel.loadFromUserInput(payload)
                                if viewModel.errorMessage == nil {
                                    dismiss()
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if viewModel.isInspectingSource {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Image(systemName: "sparkle.magnifyingglass")
                                }
                                Text("Analyser")
                                    .fontWeight(.semibold)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isInspectingSource)
                    }
                } header: {
                    Text("Magnet, .torrent ou Liste Médias")
                } footer: {
                    Text("Détecte automatiquement les dossiers, sous-dossiers, films, séries et jeux vidéo (ROMs, Switch, 3DS, ISO, MKV...) et fusionne les doublons.")
                }

                Section {
                    Button {
                        showingFileImporter = true
                    } label: {
                        Label("Importer un fichier (.torrent, .txt, .json, .m3u, .dat...)", systemImage: "folder.badge.plus")
                    }

                    if !localFiles.isEmpty {
                        ForEach(localFiles, id: \.self) { fileURL in
                            Button {
                                Task {
                                    await viewModel.importFile(at: fileURL)
                                    if viewModel.errorMessage == nil {
                                        dismiss()
                                    }
                                }
                            } label: {
                                HStack {
                                    Image(systemName: fileURL.pathExtension.lowercased() == "torrent" ? "doc.badge.gearshape.fill" : "doc.text.fill")
                                        .foregroundStyle(.purple)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(fileURL.lastPathComponent)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("Présent dans OUT Fichiers")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Importer depuis un fichier")
                }

                Section {
                    TextField("https://1fichier.com/... ou lien hébergeur", text: $directUnlockURL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    Button {
                        let urlToUnlock = directUnlockURL
                        Task {
                            await viewModel.unrestrictAndDownloadStandaloneURL(urlToUnlock)
                            if viewModel.errorMessage == nil {
                                dismiss()
                            }
                        }
                    } label: {
                        Label("Débrider et télécharger ce fichier", systemImage: "bolt.circle.fill")
                    }
                    .disabled(directUnlockURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button {
                        let urlToStream = directUnlockURL
                        dismiss()
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 150_000_000)
                            viewModel.watchStandaloneVideoURL(urlToStream)
                        }
                    } label: {
                        Label("Regarder en streaming dans l'app", systemImage: "play.circle.fill")
                    }
                    .disabled(directUnlockURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("Débrider un lien direct")
                } footer: {
                    Text(viewModel.hasActiveDebridKey
                         ? "Utilisera \(viewModel.debridConfig.activeProvider.displayName) pour débloquer et enregistrer le fichier dans OUT."
                         : "Configurez un débrideur pour débloquer les hébergeurs.")
                }

                if !viewModel.savedSources.isEmpty {
                    ForEach(viewModel.savedFolderNames, id: \.self) { folderName in
                        let items = viewModel.savedSources(inFolder: folderName)
                        Section {
                            ForEach(items) { saved in
                                Button {
                                    Task {
                                        await viewModel.openSavedSource(saved)
                                        if viewModel.errorMessage == nil {
                                            dismiss()
                                        }
                                    }
                                } label: {
                                    HStack {
                                        Image(systemName: saved.kind.symbolName)
                                            .foregroundStyle(.purple)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(saved.title)
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text("\(saved.fileCount) fichier(s)\(saved.totalBytes > 0 ? " · \(OUTFormatters.formatSize(saved.totalBytes))" : "")")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "arrow.up.forward.app")
                                            .font(.caption)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        viewModel.deleteSavedSource(saved.id)
                                    } label: {
                                        Label("Supprimer", systemImage: "trash")
                                    }
                                }
                            }
                        } header: {
                            HStack {
                                Label(folderName, systemImage: "folder.fill")
                                Spacer()
                                Button(role: .destructive) {
                                    viewModel.deleteSavedFolder(named: folderName)
                                } label: {
                                    Text("Supprimer dossier")
                                        .font(.caption2)
                                        .textCase(.none)
                                }
                            }
                        }
                    }
                }

                if !viewModel.recentManifests.isEmpty {
                    Section("Sources récentes") {
                        ForEach(viewModel.recentManifests) { recent in
                            Button {
                                viewModel.selectRecentManifest(recent)
                                dismiss()
                            } label: {
                                HStack {
                                    Image(systemName: recent.kind.symbolName)
                                        .foregroundStyle(.indigo)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(recent.title)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(recent.files.count) fichier(s) · \(OUTFormatters.formatSize(recent.totalBytes))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    viewModel.deleteRecentManifest(recent.id)
                                } label: {
                                    Label("Supprimer", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Ajouter une source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let picked = urls.first {
                    Task {
                        await viewModel.importFile(at: picked)
                        if viewModel.errorMessage == nil {
                            dismiss()
                        }
                    }
                }
            }
            .onAppear {
                localFiles = viewModel.availableLocalFilesForImport()
            }
        }
    }
}

// MARK: - Feuille Réglages API Catalogue Style Apple (TMDB, RAWG, OMDb, API Perso)

struct MediaCatalogAPISettingsSheet: View {
    @ObservedObject var viewModel: TorrentViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var tmdbKey: String = ""
    @State private var steamGridDBKey: String = ""
    @State private var rawgKey: String = ""
    @State private var omdbKey: String = ""
    @State private var customURL: String = ""
    @State private var customKey: String = ""
    @State private var tmdbLanguage: String = "fr-FR"
    @State private var usePublicFallback: Bool = true
    @State private var onlyOfficialLogos: Bool = true

    @State private var isTesting = false
    @State private var testFeedback: String?
    @State private var testIsSuccess = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Enrichissement auto gratuit (Apple TV / Logos officiels)", isOn: $usePublicFallback)
                    Toggle("Uniquement vrais logos & jaquettes (sans gameplay)", isOn: $onlyOfficialLogos)
                } footer: {
                    Text("Filtre automatiquement les captures d'écran et images in-game pour n'afficher que les vrais logos de jeux (SteamGridDB, Wikidata, Steam, Nintendo) et affiches officielles.")
                }

                Section {
                    SecureField("Clé API v3 ou Jeton Bearer v4 TMDB", text: $tmdbKey)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    Picker("Langue TMDB", selection: $tmdbLanguage) {
                        Text("Français (fr-FR)").tag("fr-FR")
                        Text("English (en-US)").tag("en-US")
                    }

                    Button {
                        Task { await runTestTMDB() }
                    } label: {
                        Label("Tester la clé TMDB", systemImage: "film.fill")
                    }
                    .disabled(tmdbKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isTesting)
                } header: {
                    Text("Films & Séries · TMDB")
                } footer: {
                    Text("Créez une clé gratuite sur themoviedb.org pour les affiches HD, fonds floutés, synopsis et notes.")
                }

                Section {
                    SecureField("Clé API SteamGridDB", text: $steamGridDBKey)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    Button {
                        Task { await runTestSteamGridDB() }
                    } label: {
                        Label("Tester SteamGridDB", systemImage: "sparkles.rectangle.stack.fill")
                    }
                    .disabled(steamGridDBKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isTesting)
                } header: {
                    Text("Logos & Jaquettes Jeux · SteamGridDB")
                } footer: {
                    Text("Source n°1 recommandée pour les vrais logos PNG et jaquettes officielles sans captures d'écran (steamgriddb.com).")
                }

                Section {
                    SecureField("Clé API RAWG (rawg.io)", text: $rawgKey)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    Button {
                        Task { await runTestRAWG() }
                    } label: {
                        Label("Tester la clé RAWG", systemImage: "gamecontroller.fill")
                    }
                    .disabled(rawgKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isTesting)
                } header: {
                    Text("Métadonnées Jeux · RAWG")
                } footer: {
                    Text("Complète le synopsis, les notes et genres des jeux vidéo (les captures gameplay RAWG restent masquées si l'option Logos officiels est active).")
                }

                Section {
                    SecureField("Clé API OMDb (optionnel)", text: $omdbKey)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("Complément Films · OMDb")
                }

                Section {
                    TextField("https://mon-api.exemple/search?q={query}", text: $customURL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    SecureField("Jeton Bearer / Clé optionnelle", text: $customKey)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("API Catalogue Personnalisée")
                } footer: {
                    Text("Supporte les variables {query}, {category}, {year}, {key}. Réponse JSON attendue avec title/name, poster/image, overview.")
                }

                if let feedback = testFeedback {
                    Section("Résultat du test") {
                        Label(feedback, systemImage: testIsSuccess ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(testIsSuccess ? Color.green : Color.orange)
                    }
                }
            }
            .navigationTitle("API Catalogue Médias")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        saveAndApply()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                tmdbKey = viewModel.tmdbAPIKey
                steamGridDBKey = viewModel.steamGridDBAPIKey
                rawgKey = viewModel.rawgAPIKey
                omdbKey = viewModel.omdbAPIKey
                customKey = viewModel.customMediaAPIKey
                customURL = viewModel.mediaAPIConfig.customCatalogURL
                tmdbLanguage = viewModel.mediaAPIConfig.tmdbLanguage
                usePublicFallback = viewModel.mediaAPIConfig.useFreePublicFallback
                onlyOfficialLogos = viewModel.mediaAPIConfig.onlyOfficialGameLogosAndCovers
            }
        }
    }

    private func saveAndApply() {
        viewModel.saveMediaAPIKeys(
            tmdb: tmdbKey,
            rawg: rawgKey,
            steamGridDB: steamGridDBKey,
            omdb: omdbKey,
            customKey: customKey
        )
        viewModel.mediaAPIConfig = MediaMetadataAPIConfig(
            tmdbLanguage: tmdbLanguage,
            customCatalogURL: customURL.trimmingCharacters(in: .whitespacesAndNewlines),
            useFreePublicFallback: usePublicFallback,
            onlyOfficialGameLogosAndCovers: onlyOfficialLogos
        )
        Task {
            await viewModel.refreshAllCatalogMetadata(clearExistingCache: true)
        }
    }

    private func runTestTMDB() async {
        isTesting = true
        defer { isTesting = false }
        do {
            testFeedback = try await MediaMetadataService.shared.testTMDB(apiKey: tmdbKey)
            testIsSuccess = true
            AppHaptics.success()
        } catch {
            testFeedback = error.localizedDescription
            testIsSuccess = false
            AppHaptics.warning()
        }
    }

    private func runTestSteamGridDB() async {
        isTesting = true
        defer { isTesting = false }
        do {
            testFeedback = try await MediaMetadataService.shared.testSteamGridDB(apiKey: steamGridDBKey)
            testIsSuccess = true
            AppHaptics.success()
        } catch {
            testFeedback = error.localizedDescription
            testIsSuccess = false
            AppHaptics.warning()
        }
    }

    private func runTestRAWG() async {
        isTesting = true
        defer { isTesting = false }
        do {
            testFeedback = try await MediaMetadataService.shared.testRAWG(apiKey: rawgKey)
            testIsSuccess = true
            AppHaptics.success()
        } catch {
            testFeedback = error.localizedDescription
            testIsSuccess = false
            AppHaptics.warning()
        }
    }
}

// MARK: - Feuille Réglages Débrideur (Real-Debrid, AllDebrid, TorBox, Premiumize, Perso)

struct DebridSettingsSheet: View {
    @ObservedObject var viewModel: TorrentViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedProvider: DebridProvider = .realDebrid
    @State private var preferDirectP2P: Bool = false
    @State private var apiKeyInput: String = ""
    @State private var customBaseURL: String = ""
    @State private var revealKey: Bool = false
    @State private var isTesting: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Télécharger en P2P direct (sans débrideur)", isOn: $preferDirectP2P)
                } footer: {
                    Text("Télécharge directement les liens magnet et .torrent via Trackers/DHT sans aucun service payant. Désactivez pour utiliser votre débrideur ci-dessous.")
                }

                Section("Fournisseur Débrideur") {
                    Picker("Service", selection: $selectedProvider) {
                        ForEach(DebridProvider.allCases) { provider in
                            Label(provider.displayName, systemImage: provider.symbolName)
                                .tag(provider)
                        }
                    }
                    .onChange(of: selectedProvider) { newProvider in
                        apiKeyInput = TorrentKeychainStore.load(slot: .forDebrid(newProvider))
                        viewModel.debridAccountStatus = nil
                    }

                    Text(selectedProvider.helpNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    HStack {
                        if revealKey {
                            TextField(selectedProvider.tokenPlaceholder, text: $apiKeyInput)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        } else {
                            SecureField(selectedProvider.tokenPlaceholder, text: $apiKeyInput)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        }

                        Button {
                            revealKey.toggle()
                        } label: {
                            Image(systemName: revealKey ? "eye.slash.fill" : "eye.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }

                    HStack {
                        Button {
                            if let clip = UIPasteboard.general.string {
                                apiKeyInput = clip.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                            AppHaptics.light()
                        } label: {
                            Label("Coller la clé", systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(.bordered)

                        Spacer()

                        Button {
                            apiKeyInput = ""
                            viewModel.saveDebridKey("", for: selectedProvider)
                            viewModel.debridAccountStatus = nil
                        } label: {
                            Text("Effacer")
                        }
                        .foregroundStyle(.red)
                    }

                    if selectedProvider == .custom {
                        TextField("URL API (ex: https://mon-debrideur.fr/api)", text: $customBaseURL)
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                } header: {
                    Text("Clé API (stockée dans le Trousseau iOS)")
                }

                Section {
                    Button {
                        Task { await applyAndTest() }
                    } label: {
                        HStack {
                            if isTesting {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "checkmark.shield.fill")
                            }
                            Text("Tester et activer \(selectedProvider.displayName)")
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isTesting)
                }

                if let status = viewModel.debridAccountStatus, status.provider == selectedProvider {
                    Section("Compte vérifié") {
                        HStack(spacing: 12) {
                            Image(systemName: status.isPremium ? "crown.fill" : "person.crop.circle.fill")
                                .font(.title2)
                                .foregroundStyle(status.isPremium ? Color.green : Color.orange)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(status.username)
                                    .font(.headline)
                                Text(status.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let exp = status.expirationText, !exp.isEmpty {
                                    Text("Expiration : \(exp)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Réglages Débrideur")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        persistSelection()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                selectedProvider = viewModel.debridConfig.activeProvider
                preferDirectP2P = viewModel.debridConfig.preferDirectP2P
                customBaseURL = viewModel.debridConfig.customBaseURL
                apiKeyInput = TorrentKeychainStore.load(slot: .forDebrid(selectedProvider))
            }
        }
    }

    private func persistSelection() {
        viewModel.debridConfig = DebridConfiguration(
            activeProvider: selectedProvider,
            customBaseURL: customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            preferDirectP2P: preferDirectP2P
        )
        viewModel.saveDebridKey(apiKeyInput, for: selectedProvider)
        Task {
            await viewModel.refreshDebridCloudTorrents()
        }
    }

    private func applyAndTest() async {
        isTesting = true
        defer { isTesting = false }
        persistSelection()
        _ = await viewModel.testActiveDebridAccount()
    }
}

// MARK: - Enregistrer un catalogue ou un dossier dans la bibliothèque OUT

struct SaveToFolderSheet: View {
    let defaultTitle: String
    let defaultFolder: String
    let existingFolders: [String]
    let onSave: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var folderName: String = ""
    @State private var itemTitle: String = ""

    private let suggestedFolders = ["Jeux 3DS", "Jeux Switch", "Films", "Séries", "Général"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Dossier de destination") {
                    TextField("Nom du dossier (ex: Jeux 3DS)", text: $folderName)
                        .autocorrectionDisabled()

                    let mergedFolders = Array(Set(existingFolders + suggestedFolders)).sorted {
                        $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(mergedFolders, id: \.self) { folder in
                                let isSelected = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
                                    .caseInsensitiveCompare(folder) == .orderedSame
                                Button {
                                    folderName = folder
                                    AppHaptics.selection()
                                } label: {
                                    Label(folder, systemImage: "folder.fill")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            isSelected ? Color.accentColor : Color(.tertiarySystemGroupedBackground),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("Nom de l'élément enregistré") {
                    TextField("Titre", text: $itemTitle)
                }
            }
            .navigationTitle("Enregistrer dans un dossier")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        onSave(folderName, itemTitle)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                folderName = defaultFolder
                itemTitle = defaultTitle
            }
        }
    }
}

struct RenameSavedSourceSheet: View {
    let source: SavedTorrentSource
    let existingFolders: [String]
    let onSave: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String = ""
    @State private var folder: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Titre") {
                    TextField("Nom", text: $title)
                }
                Section("Dossier") {
                    TextField("Nom du dossier", text: $folder)
                    if !existingFolders.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(existingFolders, id: \.self) { existing in
                                    Button(existing) {
                                        folder = existing
                                    }
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("Modifier")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Valider") {
                        onSave(title, folder)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                title = source.title
                folder = source.folderName
            }
        }
    }
}
