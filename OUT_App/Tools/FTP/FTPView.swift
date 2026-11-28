import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Explorateur et client FTP complet : connexion rapide, recherche, multi-envoi et récupération.
struct FTPView: View {
    @ObservedObject var viewModel: FTPViewModel
    @ObservedObject var localNetworkManager: LocalNetworkManager
    @ObservedObject var localFilesService: LocalFilesService
    let onOpenLocalFiles: () -> Void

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
    @State private var itemToDelete: FTPItem?
    @State private var detailItem: FTPItem?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let notice = viewModel.statusNotice {
                    statusNoticeBanner(notice)
                }

                FTPTransferProgressBanner(transferState: viewModel.transferState) {
                    viewModel.cancelActiveTransfer()
                }

                if viewModel.isConnected {
                    connectedExplorerContent
                } else {
                    disconnectedConnectForm
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle(viewModel.isConnected ? viewModel.connectionState.statusText : "FTP")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if viewModel.canGoUp {
                        Button {
                            AppHaptics.light()
                            viewModel.goUp()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "chevron.left")
                                Text("Retour")
                            }
                            .font(.subheadline.weight(.medium))
                        }
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        if viewModel.isConnected {
                            Menu {
                                Button {
                                    showFileImporter = true
                                } label: {
                                    Label("Depuis Fichiers iPhone", systemImage: "doc.badge.plus")
                                }
                                Button {
                                    showPhotosPicker = true
                                } label: {
                                    Label("Depuis Photothèque", systemImage: "photo.on.rectangle.angled")
                                }
                                Button {
                                    showLocalUploadSheet = true
                                } label: {
                                    Label("Depuis Coffre OUT", systemImage: "folder")
                                }
                            } label: {
                                Image(systemName: "arrow.up.doc")
                            }

                            Menu {
                                Button {
                                    showNewFolderAlert = true
                                } label: {
                                    Label("Nouveau dossier", systemImage: "folder.badge.plus")
                                }
                                Button {
                                    viewModel.refreshCurrentDirectory()
                                } label: {
                                    Label("Actualiser", systemImage: "arrow.clockwise")
                                }
                                Picker("Trier par", selection: $viewModel.sortOption) {
                                    ForEach(FTPSortOption.allCases) { opt in
                                        Text(opt.title).tag(opt)
                                    }
                                }
                                Button {
                                    showLogsSheet = true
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
                        } else {
                            Button {
                                AppHaptics.selection()
                                showLogsSheet = true
                            } label: {
                                Image(systemName: "terminal")
                            }
                        }
                    }
                }
            }
            .onAppear {
                viewModel.refreshNetworkStatus()
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                viewModel.uploadExternalPickedFiles(result)
            }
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
            .sheet(isPresented: $showLocalUploadSheet) {
                LocalUploadPickerSheet(localFilesService: localFilesService) { localItem in
                    showLocalUploadSheet = false
                    viewModel.uploadLocalFileItem(localItem)
                }
            }
            .sheet(isPresented: $showLogsSheet) {
                FTPLogsSheet(viewModel: viewModel)
            }
            .sheet(item: $viewModel.previewItem) { item in
                QuickLookPreviewSheet(url: item.url)
            }
            .sheet(item: $detailItem) { item in
                FTPItemDetailsSheet(item: item) {
                    detailItem = nil
                    viewModel.downloadItem(item)
                }
            }
            .alert("Nouveau dossier distant", isPresented: $showNewFolderAlert) {
                TextField("Nom du dossier", text: $newFolderName)
                Button("Annuler", role: .cancel) { newFolderName = "" }
                Button("Créer") {
                    let target = newFolderName
                    newFolderName = ""
                    viewModel.createFolder(named: target)
                }
            }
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
            .alert(
                "Confirmer la suppression",
                isPresented: Binding(
                    get: { itemToDelete != nil },
                    set: { if !$0 { itemToDelete = nil } }
                )
            ) {
                Button("Annuler", role: .cancel) { itemToDelete = nil }
                Button("Supprimer", role: .destructive) {
                    if let target = itemToDelete {
                        viewModel.deleteItem(target)
                    }
                    itemToDelete = nil
                }
            } message: {
                Text(itemToDelete.map { "Supprimer « \($0.name) » sur le serveur FTP ?" } ?? "")
            }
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
    }

    // MARK: - Vue non connectée (Apple Grouped Form propre et épuré)

    private var disconnectedConnectForm: some View {
        Form {
            Section {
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
                    NavigationLink("Tester port") {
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
                        .buttonStyle(.borderedProminent)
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
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                        .disabled(localNetworkManager.authState == .checking)
                    }
                }
            }

            Section {
                HStack(spacing: 10) {
                    Text("IP / Hôte")
                        .foregroundStyle(.secondary)
                        .frame(width: 82, alignment: .leading)
                    TextField("192.168.1.21", text: $viewModel.host)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                HStack(spacing: 10) {
                    Text("Port")
                        .foregroundStyle(.secondary)
                        .frame(width: 82, alignment: .leading)
                    TextField("21", text: $viewModel.portText)
                        .keyboardType(.numberPad)
                    Spacer()
                    HStack(spacing: 6) {
                        portPresetChip(21)
                        portPresetChip(1337)
                    }
                }

                HStack(spacing: 10) {
                    Text("Identifiant")
                        .foregroundStyle(.secondary)
                        .frame(width: 82, alignment: .leading)
                    TextField("anonymous", text: $viewModel.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                HStack(spacing: 10) {
                    Text("Mot de passe")
                        .foregroundStyle(.secondary)
                        .frame(width: 82, alignment: .leading)
                    Group {
                        if revealPassword {
                            TextField("Optionnel", text: $viewModel.password)
                        } else {
                            SecureField("Optionnel", text: $viewModel.password)
                        }
                    }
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

                Button {
                    AppHaptics.medium()
                    viewModel.connectManual()
                } label: {
                    HStack {
                        Spacer()
                        if viewModel.connectionState.isBusy {
                            ProgressView()
                                .padding(.trailing, 6)
                        }
                        Text(viewModel.connectionState.isBusy ? "Connexion..." : "Se connecter")
                            .fontWeight(.bold)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
                .disabled(viewModel.connectionState.isBusy)
            } header: {
                Text("Nouveau serveur")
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
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(Color.accentColor.opacity(0.14))
                                        .frame(width: 38, height: 38)
                                    Image(systemName: "server.rack")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.displayTitle)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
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
                        }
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
        VStack(spacing: 0) {
            // Fil d'Ariane compact
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(Array(viewModel.pathBreadcrumbs.enumerated()), id: \.offset) { idx, crumb in
                        if idx > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        Button(crumb.name) {
                            AppHaptics.selection()
                            viewModel.navigate(to: crumb.path)
                        }
                        .font(.caption.weight(idx == viewModel.pathBreadcrumbs.count - 1 ? .bold : .medium))
                        .foregroundStyle(idx == viewModel.pathBreadcrumbs.count - 1 ? Color.accentColor : .secondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .background(Color(.secondarySystemGroupedBackground))

            Divider()

            if viewModel.isLoadingDirectory || viewModel.isSearchingRecursive {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(viewModel.isSearchingRecursive ? "Recherche dans les sous-dossiers..." : "Chargement...")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 10)
            }

            List {
                if viewModel.displayedItems.isEmpty && !viewModel.isLoadingDirectory && !viewModel.isSearchingRecursive {
                    VStack(spacing: 10) {
                        Image(systemName: viewModel.searchText.isEmpty ? "folder" : "magnifyingglass")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text(viewModel.searchText.isEmpty ? "Dossier vide" : "Aucun résultat pour « \(viewModel.searchText) »")
                            .font(.subheadline.weight(.semibold))
                            .multilineTextAlignment(.center)
                        if !viewModel.searchText.isEmpty && viewModel.searchScope == .currentFolder {
                            Button("Chercher dans tous les sous-dossiers") {
                                AppHaptics.selection()
                                viewModel.searchScope = .recursive
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 34)
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(viewModel.displayedItems) { item in
                        FTPItemRowView(
                            item: item,
                            showFullPath: viewModel.searchScope == .recursive && !viewModel.searchText.isEmpty,
                            onTapPrimary: {
                                AppHaptics.selection()
                                if item.isDirectory {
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
                        .swipeActions(edge: .leading, allowsFullSwipe: !item.isDirectory) {
                            if !item.isDirectory {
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
                            Button("Supprimer", role: .destructive) {
                                itemToDelete = item
                            }
                            Button("Renommer") {
                                renameText = item.name
                                itemToRename = item
                            }
                            .tint(.orange)
                        }
                        .contextMenu {
                            if item.isDirectory {
                                Button {
                                    viewModel.openItem(item)
                                } label: {
                                    Label("Ouvrir le dossier", systemImage: "folder")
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
                                itemToDelete = item
                            } label: {
                                Label("Supprimer", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable {
                viewModel.refreshCurrentDirectory()
            }
            .searchable(text: $viewModel.searchText, prompt: "Rechercher sur le serveur FTP...")
            .searchScopes($viewModel.searchScope) {
                ForEach(FTPSearchScope.allCases) { scope in
                    Text(scope.title).tag(scope)
                }
            }
        }
    }

    // MARK: - Bandeaux retour & progression

    private func statusNoticeBanner(_ notice: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.white)
            Text(notice)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let downloaded = viewModel.lastDownloadedFile, notice.hasPrefix("Récupéré") {
                Button("Aperçu") {
                    viewModel.previewItem = downloaded
                }
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.22))
                .foregroundStyle(.white)
                .clipShape(Capsule())

                Button("Fichiers") {
                    viewModel.statusNotice = nil
                    onOpenLocalFiles()
                }
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.22))
                .foregroundStyle(.white)
                .clipShape(Capsule())
            }
            Button {
                viewModel.statusNotice = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white.opacity(0.9))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.teal)
    }

}

private struct FTPTransferProgressBanner: View {
    @ObservedObject var transferState: FTPTransferState
    let onCancel: () -> Void

    var body: some View {
        if let task = transferState.task {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    if let q = task.queueSummary {
                        Text(q)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.16))
                            .foregroundStyle(Color.accentColor)
                            .clipShape(Capsule())
                    }
                    Text("\(task.direction.label) : \(task.filename)")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                    Text(task.statusLine)
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button(action: onCancel) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.red)
                    }
                }

                if let prog = task.progress {
                    ProgressView(value: prog)
                } else {
                    ProgressView()
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color(.secondarySystemBackground))
        }
    }
}

private struct FTPItemRowView: View {
    let item: FTPItem
    let showFullPath: Bool
    let onTapPrimary: () -> Void
    let onDownload: () -> Void

    var body: some View {
        let visual = OUTFileTypeClassifier.visual(fileExtension: item.fileExtension, isDirectory: item.isDirectory)

        HStack(spacing: 12) {
            Button(action: onTapPrimary) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(visual.color.opacity(0.14))
                            .frame(width: 38, height: 38)
                        Image(systemName: visual.symbol)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(visual.color)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        HStack(spacing: 5) {
                            Text(item.formattedSize)
                            if let d = item.formattedDate {
                                Text("•")
                                Text(d)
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
                        }
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if item.isDirectory {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            } else {
                Button(action: onDownload) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.borderless)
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
                    Text("Aucun fichier dans le Coffre Local actuel. Importez un fichier dans l'onglet Fichiers ou choisissez « Depuis Fichiers iPhone ».")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 16)
                } else {
                    ForEach(uploadables) { item in
                        Button {
                            onSelectFile(item)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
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
    let item: FTPItem
    let onDownload: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Informations") {
                    LabeledContent("Nom", value: item.name)
                    LabeledContent("Chemin", value: item.fullPath)
                    LabeledContent("Taille", value: item.formattedSize)
                    if let d = item.formattedDate {
                        LabeledContent("Modifié", value: d)
                    }
                    if let perm = item.permissions {
                        LabeledContent("Droits", value: perm)
                    }
                }

                if !item.isDirectory {
                    Section {
                        Button {
                            onDownload()
                        } label: {
                            Label("Télécharger vers Fichiers OUT", systemImage: "arrow.down.circle.fill")
                        }
                    }
                }
            }
            .navigationTitle("Détails")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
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
