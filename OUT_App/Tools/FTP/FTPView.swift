import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Explorateur et client FTP complet : connexion rapide, recherche, multi-envoi et récupération.
struct FTPView: View {
    @ObservedObject var viewModel: FTPViewModel
    @ObservedObject var localNetworkManager: LocalNetworkManager
    @ObservedObject var localFilesService: LocalFilesService

    @State private var showFileImporter = false
    @State private var showPhotosPicker = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showLocalUploadSheet = false
    @State private var showLogsSheet = false
    @State private var showAdvancedOptions = false
    @State private var revealPassword = false
    @State private var showNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var itemToRename: FTPItem?
    @State private var renameText = ""
    @State private var detailItem: FTPItem?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            ZStack {
                if viewModel.isConnected {
                    connectedExplorerContent
                        .transition(.opacity)
                } else {
                    disconnectedConnectForm
                        .transition(.opacity)
                }
            }
            .animation(
                AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion),
                value: viewModel.isConnected
            )
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle(viewModel.explorerNavigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(viewModel.explorerNavigationTitle)
                        .font(.headline.weight(.semibold))
                        .lineLimit(1)
                        .animation(
                            AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion),
                            value: viewModel.explorerNavigationTitle
                        )
                }

                ToolbarItem(placement: .topBarLeading) {
                    ZStack(alignment: .leading) {
                        Button {
                            AppHaptics.selection()
                            viewModel.toggleSelectAllDisplayed()
                        } label: {
                            let allSelected = !viewModel.displayedItems.isEmpty && viewModel.selectedItemIDs.count == viewModel.displayedItems.count
                            Text(allSelected ? "Désélect." : "Tout sélect.")
                                .font(.subheadline.weight(.medium))
                        }
                        .opacity(viewModel.isSelectionMode ? 1 : 0)
                        .scaleEffect(viewModel.isSelectionMode ? 1 : 0.85)
                        .allowsHitTesting(viewModel.isSelectionMode)

                        Button {
                            AppHaptics.light()
                            viewModel.goUp()
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.body.weight(.semibold))
                        }
                        .accessibilityLabel("Dossier parent")
                        .opacity(!viewModel.isSelectionMode && viewModel.canGoUp ? 1 : 0)
                        .scaleEffect(!viewModel.isSelectionMode && viewModel.canGoUp ? 1 : 0.75)
                        .allowsHitTesting(!viewModel.isSelectionMode && viewModel.canGoUp)
                    }
                    .animation(
                        AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion),
                        value: "\(viewModel.isSelectionMode)|\(viewModel.canGoUp)"
                    )
                }

                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        if viewModel.isConnected {
                            if viewModel.isRefreshingInBackground || viewModel.isSearchingRecursive || viewModel.isDeletingRemote {
                                ProgressView()
                                    .controlSize(.small)
                                    .transition(.opacity)
                            }
                            if viewModel.isSelectionMode {
                                Button("Terminé") {
                                    AppHaptics.light()
                                    viewModel.exitSelectionMode()
                                }
                                .font(.subheadline.weight(.semibold))
                                .transition(.opacity.combined(with: .scale(scale: 0.88)))
                            } else {
                                Button {
                                    AppHaptics.selection()
                                    if viewModel.isSearchPresented && viewModel.searchText.isEmpty {
                                        viewModel.closeSearch()
                                    } else {
                                        viewModel.openSearch()
                                    }
                                } label: {
                                    Image(systemName: "magnifyingglass")
                                        .foregroundStyle(viewModel.isSearchPresented ? Color.accentColor : .primary)
                                }
                                .accessibilityLabel("Rechercher")

                                Menu {
                                    Button {
                                        DispatchQueue.main.async {
                                            showFileImporter = true
                                        }
                                    } label: {
                                        Label("Depuis Fichiers iPhone", systemImage: "doc.badge.plus")
                                    }
                                    Button {
                                        DispatchQueue.main.async {
                                            showPhotosPicker = true
                                        }
                                    } label: {
                                        Label("Depuis Photothèque", systemImage: "photo.on.rectangle.angled")
                                    }
                                    Button {
                                        DispatchQueue.main.async {
                                            showLocalUploadSheet = true
                                        }
                                    } label: {
                                        Label("Depuis Coffre OUT", systemImage: "folder")
                                    }
                                } label: {
                                    Image(systemName: "arrow.up.doc")
                                }

                                Menu {
                                    if !viewModel.displayedItems.isEmpty {
                                        Button {
                                            AppHaptics.selection()
                                            viewModel.enterSelectionMode()
                                        } label: {
                                            Label("Sélectionner", systemImage: "checkmark.circle")
                                        }
                                    }
                                    Button {
                                        DispatchQueue.main.async {
                                            showNewFolderAlert = true
                                        }
                                    } label: {
                                        Label("Nouveau dossier", systemImage: "folder.badge.plus")
                                    }
                                    Button {
                                        viewModel.refreshCurrentDirectory()
                                    } label: {
                                        Label("Actualiser", systemImage: "arrow.clockwise")
                                    }
                                    Button {
                                        viewModel.copyCurrentPathToClipboard()
                                    } label: {
                                        Label("Copier le chemin (\(viewModel.currentPath))", systemImage: "doc.on.doc")
                                    }
                                    Picker("Trier par", selection: $viewModel.sortOption) {
                                        ForEach(FTPSortOption.allCases) { opt in
                                            Text(opt.title).tag(opt)
                                        }
                                    }
                                    Button {
                                        DispatchQueue.main.async {
                                            showLogsSheet = true
                                        }
                                    } label: {
                                        Label("Journal FTP", systemImage: "terminal")
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        AppHaptics.soft()
                                        viewModel.disconnect()
                                    } label: {
                                        Label("Déconnecter", systemImage: "xmark.circle")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                }
                            }
                        } else {
                            Button {
                                AppHaptics.selection()
                                showLogsSheet = true
                            } label: {
                                Image(systemName: "terminal")
                            }
                            .transition(.opacity.combined(with: .scale(scale: 0.88)))
                        }
                    }
                    .animation(
                        AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion),
                        value: "\(viewModel.isConnected)|\(viewModel.isSelectionMode)|\(viewModel.isRefreshingInBackground)|\(viewModel.isSearchingRecursive)|\(viewModel.isDeletingRemote)"
                    )
                }
            }
            .onAppear {
                viewModel.refreshNetworkStatus()
            }
            .background(ftpPresentationsLayer)
        }
    }

    @ViewBuilder
    private var ftpPresentationsLayer: some View {
        ZStack {
            Color.clear
                .sheet(isPresented: $showFileImporter) {
                    OUTDocumentPickerSheet { urls in
                        viewModel.uploadExternalPickedURLs(urls)
                    }
                }

            Color.clear
                .photosPicker(
                    isPresented: $showPhotosPicker,
                    selection: $selectedPhotoItems,
                    maxSelectionCount: 20,
                    matching: .any(of: [.images, .videos])
                )
                .onChange(of: selectedPhotoItems) { newItems in
                    guard !newItems.isEmpty else { return }
                    let picked = newItems
                    selectedPhotoItems = []
                    viewModel.uploadPhotoPickerItems(picked)
                }

            Color.clear
                .sheet(isPresented: $showLocalUploadSheet) {
                    LocalUploadPickerSheet(localFilesService: localFilesService) { localItem in
                        showLocalUploadSheet = false
                        viewModel.uploadLocalFileItem(localItem)
                    }
                }

            Color.clear
                .sheet(isPresented: $showLogsSheet) {
                    FTPLogsSheet(viewModel: viewModel)
                }

            Color.clear
                .sheet(item: $viewModel.previewItem) { item in
                    QuickLookPreviewSheet(item: item)
                }

            Color.clear
                .sheet(item: $detailItem) { item in
                    FTPItemDetailsSheet(
                        initialItem: item,
                        filesInFolder: viewModel.previewableFilesInFolder,
                        isCachedLocally: { viewModel.isCachedLocally($0) },
                        onPreview: { selected in
                            detailItem = nil
                            viewModel.downloadItem(selected, openPreviewAfter: true)
                        },
                        onDownload: { selected in
                            detailItem = nil
                            viewModel.downloadItem(selected)
                        },
                        onRename: { selected in
                            detailItem = nil
                            renameText = selected.name
                            DispatchQueue.main.async {
                                itemToRename = selected
                            }
                        },
                        onDelete: { selected in
                            detailItem = nil
                            viewModel.deleteItem(selected)
                        }
                    )
                }

            Color.clear
                .alert("Nouveau dossier distant", isPresented: $showNewFolderAlert) {
                    TextField("Nom du dossier", text: $newFolderName)
                    Button("Annuler", role: .cancel) { newFolderName = "" }
                    Button("Créer") {
                        let target = newFolderName
                        newFolderName = ""
                        viewModel.createFolder(named: target)
                    }
                }

            Color.clear
                .alert(
                    "Renommer",
                    isPresented: Binding(
                        get: { itemToRename != nil },
                        set: { if !$0 { itemToRename = nil } }
                    )
                ) {
                    TextField("Nouveau nom", text: $renameText)
                    Button("Annuler", role: .cancel) { itemToRename = nil }
                    Button("Valider") {
                        if let target = itemToRename {
                            viewModel.renameItem(target, to: renameText)
                        }
                        itemToRename = nil
                    }
                }

            Color.clear
                .alert(
                    "Confirmer la suppression",
                    isPresented: Binding(
                        get: { !viewModel.pendingDeletionItems.isEmpty },
                        set: { if !$0 { viewModel.pendingDeletionItems = [] } }
                    )
                ) {
                    Button("Annuler", role: .cancel) { viewModel.pendingDeletionItems = [] }
                    Button("Supprimer", role: .destructive) {
                        let targets = viewModel.pendingDeletionItems
                        viewModel.pendingDeletionItems = []
                        viewModel.deleteItems(targets)
                    }
                } message: {
                    Text(deleteConfirmationMessage)
                }

            Color.clear
                .alert(
                    "FTP",
                    isPresented: Binding(
                        get: { viewModel.errorMessage != nil },
                        set: { if !$0 { viewModel.errorMessage = nil } }
                    )
                ) {
                    if viewModel.lastErrorIsLocalNetworkDenied {
                        Button("Ouvrir Réglages") {
                            viewModel.errorMessage = nil
                            viewModel.openIPhoneSettings()
                        }
                    }
                    Button("Voir les logs") {
                        viewModel.errorMessage = nil
                        showLogsSheet = true
                    }
                    Button("OK", role: .cancel) { viewModel.errorMessage = nil }
                } message: {
                    Text(viewModel.errorMessage ?? "")
                }
        }
        .allowsHitTesting(false)
    }

    private var deleteConfirmationMessage: String {
        let targets = viewModel.pendingDeletionItems
        if targets.count == 1, let single = targets.first {
            if single.isDirectory {
                return "Supprimer définitivement le dossier « \(single.name) » et tout son contenu sur le serveur FTP ?"
            }
            return "Supprimer définitivement « \(single.name) » sur le serveur FTP ?"
        }
        return "Supprimer définitivement \(targets.count) éléments sur le serveur FTP ?"
    }

    // MARK: - Vue non connectée (Apple Grouped Form propre et épuré)

    private var disconnectedConnectForm: some View {
        Form {
            Section("Réseau local") {
                HStack(spacing: 10) {
                    LivePulseBeacon(
                        color: localNetworkManager.authState == .denied
                            ? .red
                            : (viewModel.networkSnapshot.wifiIPv4 == nil ? .orange : .green),
                        isPulsing: localNetworkManager.authState == .checking,
                        dotSize: 8
                    )
                    Text(viewModel.networkSnapshot.statusSummary)
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    NavigationLink("Tester") {
                        NetworkProbeView(
                            initialHost: viewModel.host,
                            initialPort: viewModel.portText
                        )
                    }
                    .font(.caption.weight(.semibold))
                }

                if localNetworkManager.authState == .denied {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text("Permission Réseau local désactivée sur l'iPhone.")
                            .font(.caption)
                            .foregroundStyle(.red)
                        Spacer()
                        Button("Réglages") {
                            AppHaptics.selection()
                            viewModel.openIPhoneSettings()
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .controlSize(.mini)
                    }
                } else if localNetworkManager.authState != .granted {
                    HStack(spacing: 10) {
                        Image(systemName: "wifi.circle.fill")
                            .foregroundStyle(Color.accentColor)
                        Text("Autoriser l'accès au réseau local Wi-Fi")
                            .font(.caption.weight(.medium))
                        Spacer()
                        Button(localNetworkManager.authState == .checking ? "Demande..." : "Autoriser") {
                            AppHaptics.medium()
                            viewModel.requestWiFiPermission()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(localNetworkManager.authState == .checking)
                    }
                }
            }

            Section("Serveur FTP") {
                HStack(spacing: 10) {
                    Text("IP / Hôte")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    TextField("192.168.1.21", text: $viewModel.host)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Text("Port")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 12)
                        TextField("21", text: $viewModel.portText)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numberPad)
                    }
                    HStack(spacing: 6) {
                        Spacer()
                        portPresetChip(21)
                        portPresetChip(1337)
                        portPresetChip(2121)
                    }
                }

                HStack(spacing: 10) {
                    Text("Identifiant")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    TextField("anonymous", text: $viewModel.username)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                HStack(spacing: 10) {
                    Text("Mot de passe")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Group {
                        if revealPassword {
                            TextField("Optionnel", text: $viewModel.password)
                        } else {
                            SecureField("Optionnel", text: $viewModel.password)
                        }
                    }
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                    Button {
                        revealPassword.toggle()
                    } label: {
                        Image(systemName: revealPassword ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }

                DisclosureGroup("Options avancées", isExpanded: $showAdvancedOptions) {
                    HStack {
                        Text("Dossier")
                            .foregroundStyle(.secondary)
                        TextField("/", text: $viewModel.initialPath)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    HStack {
                        Text("Favori")
                            .foregroundStyle(.secondary)
                        TextField("Nom du serveur", text: $viewModel.profileName)
                            .multilineTextAlignment(.trailing)
                    }
                    Toggle("Mode passif IP hôte (NAT)", isOn: $viewModel.forceControlHostForPassive)
                    Button("Enregistrer sans connecter") {
                        AppHaptics.selection()
                        viewModel.saveCurrentProfileBookmark()
                    }
                }
            }

            Section {
                Button {
                    AppHaptics.medium()
                    viewModel.connectManual()
                } label: {
                    HStack(spacing: 8) {
                        Spacer()
                        if viewModel.connectionState.isBusy {
                            ProgressView()
                        }
                        Text(viewModel.connectionState.isBusy ? "Connexion..." : "Se connecter")
                            .font(.body.weight(.semibold))
                        Spacer()
                    }
                }
                .disabled(viewModel.connectionState.isBusy)
            }

            if !viewModel.savedProfiles.isEmpty {
                Section("Serveurs favoris") {
                    ForEach(viewModel.savedProfiles) { profile in
                        Button {
                            AppHaptics.medium()
                            viewModel.connect(with: profile)
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color.accentColor.opacity(0.14))
                                        .frame(width: 40, height: 40)
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Color.accentColor.opacity(0.24), lineWidth: 0.75)
                                        .frame(width: 40, height: 40)
                                    Image(systemName: "server.rack")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(profile.displayTitle)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        if profile.forceControlHostForPassive {
                                            Text("NAT")
                                                .font(.caption2.weight(.bold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.orange.opacity(0.16))
                                                .foregroundStyle(.orange)
                                                .clipShape(Capsule())
                                        }
                                    }
                                    Text(profile.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            Button("Supprimer", role: .destructive) {
                                viewModel.deleteSavedProfile(profile)
                            }
                        }
                        .contextMenu {
                            Button("Connecter") { viewModel.connect(with: profile) }
                            Button("Charger dans le formulaire") { viewModel.applyProfileToForm(profile) }
                            Button("Supprimer", role: .destructive) { viewModel.deleteSavedProfile(profile) }
                        }
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            let bottomClearance: CGFloat = (viewModel.hasActiveTransfer ? 84 : 0) + (viewModel.statusNotice != nil ? 58 : 0)
            if bottomClearance > 0 {
                Color.clear
                    .frame(height: bottomClearance)
                    .allowsHitTesting(false)
            }
        }
    }

    private func portPresetChip(_ port: Int) -> some View {
        let selected = viewModel.portText == String(port)
        return Button("\(port)") {
            AppHaptics.selection()
            viewModel.portText = String(port)
        }
        .buttonStyle(.borderless)
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(selected ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill))
        .foregroundStyle(selected ? Color.accentColor : .secondary)
        .clipShape(Capsule())
    }

    // MARK: - Vue connectée (Explorateur Apple Fichiers)

    private var connectedExplorerContent: some View {
        ZStack {
            ScrollViewReader { scrollProxy in
                List {
                Section {
                    if viewModel.displayedItems.isEmpty && (viewModel.isLoadingDirectory || viewModel.isSearchingRecursive) {
                        HStack(spacing: 10) {
                            Spacer()
                            ProgressView()
                            Text(viewModel.isSearchingRecursive ? "Recherche dans les sous-dossiers..." : "Chargement du dossier...")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.vertical, 36)
                        .listRowBackground(Color.clear)
                    } else if viewModel.displayedItems.isEmpty {
                        let isSearching = !viewModel.searchText.isEmpty
                        OUTEmptyStateView(
                            symbol: isSearching ? "magnifyingglass" : "folder",
                            symbolColor: isSearching ? .secondary : .accentColor,
                            title: isSearching ? "Aucun résultat" : "Dossier vide",
                            subtitle: isSearching
                                ? "Aucun fichier ne correspond à « \(viewModel.searchText) »."
                                : "Ce dossier ne contient aucun fichier pour le moment.",
                            actionTitle: isSearching && viewModel.searchScope == .currentFolder
                                ? "Chercher dans les sous-dossiers"
                                : (!isSearching ? "Envoyer un fichier" : nil),
                            actionSymbol: isSearching ? "magnifyingglass" : "arrow.up.doc",
                            onAction: isSearching && viewModel.searchScope == .currentFolder
                                ? { viewModel.searchScope = .recursive }
                                : (!isSearching ? { showFileImporter = true } : nil)
                        )
                        .listRowBackground(Color.clear)
                    } else {
                        ForEach(viewModel.displayedItems) { item in
                            FTPItemRowView(
                                item: item,
                                showFullPath: viewModel.searchScope == .recursive && !viewModel.searchText.isEmpty,
                                isCachedLocally: viewModel.isCachedLocally(item),
                                isSelectionMode: viewModel.isSelectionMode,
                                isSelected: viewModel.selectedItemIDs.contains(item.id),
                                onTapPrimary: {
                                    AppHaptics.selection()
                                    if viewModel.isSelectionMode {
                                        viewModel.toggleSelection(for: item)
                                    } else if item.isDirectory {
                                        viewModel.openItem(item)
                                    } else {
                                        detailItem = item
                                    }
                                },
                                onDownload: {
                                    AppHaptics.medium()
                                    viewModel.downloadItem(item)
                                }
                            )
                            .swipeActions(edge: .leading, allowsFullSwipe: !viewModel.isSelectionMode && !item.isDirectory) {
                                if !viewModel.isSelectionMode && !item.isDirectory {
                                    Button {
                                        AppHaptics.medium()
                                        viewModel.downloadItem(item, openPreviewAfter: true)
                                    } label: {
                                        Label("Ouvrir", systemImage: "eye.fill")
                                    }
                                    .tint(.teal)
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                if !viewModel.isSelectionMode {
                                    Button("Supprimer", role: .destructive) {
                                        viewModel.pendingDeletionItems = [item]
                                    }
                                    Button("Renommer") {
                                        renameText = item.name
                                        itemToRename = item
                                    }
                                    .tint(.orange)
                                }
                            }
                            .listRowInsets(EdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 14))
                            .contextMenu {
                                if !viewModel.isSelectionMode {
                                    if item.isDirectory {
                                        Button {
                                            viewModel.openItem(item)
                                        } label: {
                                            Label("Ouvrir le dossier", systemImage: "folder")
                                        }
                                        Button {
                                            viewModel.copyItemPathToClipboard(item)
                                        } label: {
                                            Label("Copier le chemin", systemImage: "doc.on.doc")
                                        }
                                    } else {
                                        Button {
                                            viewModel.downloadItem(item, openPreviewAfter: true)
                                        } label: {
                                            Label("Télécharger et aperçu", systemImage: "eye")
                                        }
                                        Button {
                                            viewModel.downloadItem(item)
                                        } label: {
                                            Label("Télécharger dans OUT", systemImage: "arrow.down.circle")
                                        }
                                        Button {
                                            detailItem = item
                                        } label: {
                                            Label("Informations", systemImage: "info.circle")
                                        }
                                    }
                                    Button {
                                        renameText = item.name
                                        itemToRename = item
                                    } label: {
                                        Label("Renommer", systemImage: "pencil")
                                    }
                                    Button(role: .destructive) {
                                        viewModel.pendingDeletionItems = [item]
                                    } label: {
                                        Label("Supprimer sur le serveur", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    HStack(spacing: 8) {
                        Text(viewModel.explorerHostLabel)
                        Spacer()
                        if !viewModel.folderSummaryText.isEmpty {
                            Text(viewModel.folderSummaryText)
                        }
                    }
                    .textCase(nil)
                    .font(.caption.weight(.medium))
                    .id("out_ftp_list_top")
                } footer: {
                    if viewModel.searchScope == .recursive && !viewModel.searchText.isEmpty && !viewModel.displayedItems.isEmpty {
                        Text("Résultats incluant les sous-dossiers")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .refreshable {
                viewModel.refreshCurrentDirectory()
            }
            .onChange(of: viewModel.currentPath) { _ in
                DispatchQueue.main.async {
                    if let firstID = viewModel.displayedItems.first?.id {
                        scrollProxy.scrollTo(firstID, anchor: .top)
                    } else {
                        scrollProxy.scrollTo("out_ftp_list_top", anchor: .top)
                    }
                }
            }
            }
            .background(Color(.systemGroupedBackground))
            .id(viewModel.currentPath)
            .transition(
                reduceMotion
                    ? .opacity
                    : .push(from: viewModel.navigationDirection == .forward ? .trailing : .leading)
            )
        }
        .clipped()
        .animation(
            AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion),
            value: viewModel.currentPath
        )
        .safeAreaInset(edge: .top, spacing: 0) {
            OUTBreadcrumbBar(
                items: viewModel.pathBreadcrumbs.map {
                    OUTBreadcrumbItem(id: $0.path, title: $0.name, isRoot: $0.path == "/")
                }
            ) { selected in
                viewModel.navigate(to: selected.id)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            let bottomClearance: CGFloat =
                (viewModel.hasActiveTransfer ? 84 : 0)
                + (viewModel.statusNotice != nil ? 58 : 0)
                + (viewModel.isSelectionMode ? 62 : 0)
                + (viewModel.isSearchPresented ? 112 : 0)
            if bottomClearance > 0 {
                Color.clear
                    .frame(height: bottomClearance)
                    .allowsHitTesting(false)
            }
        }
    }
}

struct FTPTransferFloatingCard: View {
    @ObservedObject var transferState: FTPTransferState
    var onTapBody: (() -> Void)? = nil
    let onCancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let task = transferState.task {
            let tint: Color = (task.direction == .upload) ? .blue : .teal
            let iconName = (task.direction == .upload) ? "arrow.up" : "arrow.down"

            VStack(spacing: 8) {
                HStack(spacing: 11) {
                    HStack(spacing: 11) {
                        ZStack {
                            if let prog = task.progress {
                                Circle()
                                    .fill(tint.opacity(0.14))
                                    .frame(width: 34, height: 34)
                                Circle()
                                    .stroke(tint.opacity(0.20), lineWidth: 2.5)
                                    .frame(width: 34, height: 34)
                                Circle()
                                    .trim(from: 0, to: CGFloat(prog))
                                    .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                    .frame(width: 34, height: 34)
                                    .rotationEffect(.degrees(-90))
                                    .animation(reduceMotion ? nil : .linear(duration: 0.16), value: prog)
                                Image(systemName: iconName)
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(tint)
                            } else {
                                Circle()
                                    .fill(tint.opacity(0.14))
                                    .frame(width: 34, height: 34)
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(tint)
                            }
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                if let q = task.queueSummary {
                                    Text(q)
                                        .font(.system(size: 10, weight: .bold))
                                        .monospacedDigit()
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(tint.opacity(0.16))
                                        .foregroundStyle(tint)
                                        .clipShape(Capsule())
                                }

                                Text(task.filename)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }

                            Text(task.compactMetricsText)
                                .font(.caption2.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                        }

                        Spacer(minLength: 4)

                        if let pct = task.progressPercent {
                            Text("\(pct)%")
                                .font(.caption.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(tint)
                                .frame(minWidth: 34, alignment: .trailing)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let onTapBody {
                            AppHaptics.selection()
                            onTapBody()
                        }
                    }

                    Button {
                        AppHaptics.soft()
                        onCancel()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(Circle())
                            .frame(width: 34, height: 34)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Annuler le transfert")
                }

                if let prog = task.progress {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.10))
                            Capsule()
                                .fill(tint)
                                .frame(width: max(4, geo.size.width * CGFloat(prog)))
                                .animation(reduceMotion ? nil : .linear(duration: 0.16), value: prog)
                        }
                    }
                    .frame(height: 3.5)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .outGlassFloatingSurface(cornerRadius: 20, tint: tint)
        }
    }
}

private struct FTPItemRowView: View {
    let item: FTPItem
    let showFullPath: Bool
    let isCachedLocally: Bool
    var isSelectionMode: Bool = false
    var isSelected: Bool = false
    let onTapPrimary: () -> Void
    let onDownload: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onTapPrimary) {
                HStack(spacing: 12) {
                    if isSelectionMode {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    }

                    OUTFileThumbnail(
                        fileExtension: item.fileExtension,
                        isDirectory: item.isDirectory,
                        size: 36,
                        cornerRadius: 9
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        HStack(spacing: 5) {
                            if !item.isDirectory && !item.fileExtension.isEmpty {
                                Text(item.fileExtension.uppercased())
                                    .font(.system(size: 10, weight: .bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color(.tertiarySystemFill))
                                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                            Text(item.formattedSize)
                            if let d = item.formattedDate {
                                Text("•")
                                Text(d)
                            }
                            if isCachedLocally {
                                Text("•")
                                Label("En cache", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.teal)
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                        if showFullPath {
                            Text(item.fullPath)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !isSelectionMode {
                if item.isDirectory {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                } else {
                    Button(action: onDownload) {
                        Image(systemName: "arrow.down.circle")
                            .font(.title3)
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct LocalUploadPickerSheet: View {
    @ObservedObject var localFilesService: LocalFilesService
    let onSelectFile: (LocalFileItem) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                let uploadables = localFilesService.items.filter { !$0.isDirectory }
                if uploadables.isEmpty {
                    OUTEmptyStateView(
                        symbol: "folder",
                        title: "Aucun fichier dans le Coffre Local",
                        subtitle: "Importez un fichier dans l'onglet Fichiers ou choisissez « Depuis Fichiers iPhone »."
                    )
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(uploadables) { item in
                        Button {
                            onSelectFile(item)
                        } label: {
                            HStack(spacing: 12) {
                                OUTFileThumbnail(
                                    fileExtension: item.fileExtension,
                                    isDirectory: false,
                                    size: 36,
                                    cornerRadius: 9
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(item.formattedSize)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "arrow.up.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Envoyer depuis OUT")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
        }
    }
}

private struct FTPItemDetailsSheet: View {
    let filesInFolder: [FTPItem]
    let isCachedLocally: (FTPItem) -> Bool
    let onPreview: (FTPItem) -> Void
    let onDownload: (FTPItem) -> Void
    let onRename: (FTPItem) -> Void
    let onDelete: (FTPItem) -> Void

    @State private var currentItem: FTPItem
    @State private var showDeleteConfirm = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        initialItem: FTPItem,
        filesInFolder: [FTPItem],
        isCachedLocally: @escaping (FTPItem) -> Bool,
        onPreview: @escaping (FTPItem) -> Void,
        onDownload: @escaping (FTPItem) -> Void,
        onRename: @escaping (FTPItem) -> Void,
        onDelete: @escaping (FTPItem) -> Void
    ) {
        self.filesInFolder = filesInFolder
        self.isCachedLocally = isCachedLocally
        self.onPreview = onPreview
        self.onDownload = onDownload
        self.onRename = onRename
        self.onDelete = onDelete
        _currentItem = State(initialValue: initialItem)
    }

    private var currentIndex: Int? {
        filesInFolder.firstIndex(where: { $0.id == currentItem.id })
    }

    private var canSelectPrevious: Bool {
        guard let idx = currentIndex else { return false }
        return idx > 0
    }

    private var canSelectNext: Bool {
        guard let idx = currentIndex else { return false }
        return idx + 1 < filesInFolder.count
    }

    private var positionLabel: String? {
        guard let idx = currentIndex, filesInFolder.count > 1 else { return nil }
        return "\(idx + 1) / \(filesInFolder.count)"
    }

    private func step(by offset: Int) {
        guard let idx = currentIndex else { return }
        let nextIdx = idx + offset
        guard filesInFolder.indices.contains(nextIdx) else { return }
        AppHaptics.selection()
        withAnimation(AppleMotion.adaptive(AppleMotion.pressSpring, reduceMotion: reduceMotion)) {
            currentItem = filesInFolder[nextIdx]
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        OUTFileThumbnail(
                            fileExtension: currentItem.fileExtension,
                            isDirectory: currentItem.isDirectory,
                            size: 52,
                            cornerRadius: 12
                        )
                        VStack(alignment: .leading, spacing: 4) {
                            Text(currentItem.name)
                                .font(.headline.weight(.semibold))
                                .lineLimit(2)
                            HStack(spacing: 6) {
                                Text(currentItem.formattedSize)
                                if let d = currentItem.formattedDate {
                                    Text("•")
                                    Text(d)
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                if !currentItem.isDirectory {
                    Section {
                        Button {
                            AppHaptics.medium()
                            onPreview(currentItem)
                        } label: {
                            Label(
                                isCachedLocally(currentItem) ? "Ouvrir l'aperçu (en cache)" : "Télécharger et aperçu",
                                systemImage: "eye.fill"
                            )
                            .font(.body.weight(.semibold))
                        }

                        Button {
                            AppHaptics.medium()
                            onDownload(currentItem)
                        } label: {
                            Label("Enregistrer dans Fichiers OUT", systemImage: "arrow.down.circle.fill")
                        }
                    }
                }

                Section("Informations") {
                    LabeledContent("Chemin", value: currentItem.fullPath)
                    if let perm = currentItem.permissions {
                        LabeledContent("Droits", value: perm)
                    }
                    if let positionLabel {
                        LabeledContent("Position", value: positionLabel)
                    }
                }

                Section {
                    Button {
                        onRename(currentItem)
                    } label: {
                        Label("Renommer sur le serveur", systemImage: "pencil")
                    }

                    Button(role: .destructive) {
                        AppHaptics.warning()
                        showDeleteConfirm = true
                    } label: {
                        Label("Supprimer sur le serveur FTP", systemImage: "trash")
                    }
                }
            }
            .alert("Confirmer la suppression", isPresented: $showDeleteConfirm) {
                Button("Annuler", role: .cancel) {}
                Button("Supprimer", role: .destructive) {
                    onDelete(currentItem)
                }
            } message: {
                Text("Supprimer définitivement « \(currentItem.name) » sur le serveur FTP ?")
            }
            .navigationTitle("Fichier")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 6) {
                        Button {
                            step(by: -1)
                        } label: {
                            Image(systemName: "chevron.up")
                        }
                        .disabled(!canSelectPrevious)

                        Button {
                            step(by: 1)
                        } label: {
                            Image(systemName: "chevron.down")
                        }
                        .disabled(!canSelectNext)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
        }
    }
}

private struct FTPLogsSheet: View {
    @ObservedObject var viewModel: FTPViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if viewModel.logs.isEmpty {
                    Text("Aucune activité FTP enregistrée.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.logs.reversed()) { entry in
                        HStack(alignment: .top, spacing: 8) {
                            Text(entry.direction.rawValue)
                                .font(.caption2.weight(.black))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(badgeColor(entry.direction).opacity(0.15))
                                .foregroundStyle(badgeColor(entry.direction))
                                .clipShape(Capsule())
                            Text(entry.message)
                                .font(.caption.monospaced())
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("Journal FTP")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Effacer", role: .destructive) {
                        viewModel.clearLogs()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
        }
    }

    private func badgeColor(_ dir: FTPLogEntry.Direction) -> Color {
        switch dir {
        case .cmd: return .blue
        case .rsp: return .green
        case .info: return .secondary
        case .err: return .red
        }
    }
}
