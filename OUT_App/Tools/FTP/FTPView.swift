import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Interface complète de l'outil Client FTP : connexion IP, exploration, recherche, envoi et récupération.
struct FTPView: View {
    @ObservedObject var viewModel: FTPViewModel
    @ObservedObject var localFilesService: LocalFilesService
    let onOpenLocalFiles: () -> Void

    @State private var showFileImporter = false
    @State private var showPhotosPicker = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showLocalUploadSheet = false
    @State private var showLogsSheet = false
    @State private var showNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var itemToRename: FTPItem?
    @State private var renameText = ""
    @State private var itemToDelete: FTPItem?
    @State private var detailItem: FTPItem?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if viewModel.isConnected || viewModel.connectionState.isBusy {
                    connectedBanner
                }

                if let notice = viewModel.statusNotice {
                    statusNoticeBanner(notice)
                }

                if let transfer = viewModel.activeTransfer {
                    transferProgressBar(transfer)
                }

                if viewModel.isConnected {
                    connectedExplorerContent
                } else {
                    disconnectedConnectContent
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("FTP")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 10) {
                        if viewModel.isConnected {
                            Button("Actualiser") {
                                AppHaptics.light()
                                viewModel.refreshCurrentDirectory()
                            }
                            .font(.subheadline.weight(.medium))
                        }

                        Button("Logs") {
                            AppHaptics.selection()
                            showLogsSheet = true
                        }
                        .font(.subheadline.weight(.medium))
                    }
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: false
            ) { result in
                viewModel.uploadExternalPickedFiles(result)
            }
            .photosPicker(
                isPresented: $showPhotosPicker,
                selection: $selectedPhotoItem,
                matching: .any(of: [.images, .videos])
            )
            .onChange(of: selectedPhotoItem) { newItem in
                guard let newItem else { return }
                selectedPhotoItem = nil
                viewModel.uploadPhotoPickerItem(newItem)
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
                FTPItemDetailsSheet(item: item, onDownload: {
                    detailItem = nil
                    viewModel.downloadItem(item)
                })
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

    // MARK: - Vue non connectée (Connexion IP + Serveurs enregistrés)

    private var disconnectedConnectContent: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 12) {
                    Text("Connexion Serveur FTP")
                        .font(.headline.weight(.bold))
                        .multilineTextAlignment(.center)

                    HStack(spacing: 10) {
                        labeledField("Adresse IP / Hôte", placeholder: "192.168.1.50", text: $viewModel.host)
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        labeledField("Port", placeholder: "21", text: $viewModel.portText)
                            .keyboardType(.numberPad)
                            .frame(width: 78)
                    }

                    HStack(spacing: 10) {
                        labeledField("Identifiant", placeholder: "anonymous", text: $viewModel.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Mot de passe")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            SecureField("Optionnel", text: $viewModel.password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(.horizontal, 10)
                                .padding(.vertical, 9)
                                .background(Color(.tertiarySystemFill))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }

                    HStack(spacing: 10) {
                        labeledField("Dossier initial", placeholder: "/", text: $viewModel.initialPath)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        labeledField("Nom (favori)", placeholder: "Mon PC / NAS", text: $viewModel.profileName)
                    }

                    Toggle("Utiliser l'IP hôte en mode passif (NAT)", isOn: $viewModel.forceControlHostForPassive)
                        .font(.caption.weight(.medium))
                        .padding(.top, 2)

                    HStack(spacing: 10) {
                        Button {
                            AppHaptics.selection()
                            viewModel.saveCurrentProfileBookmark()
                        } label: {
                            Text("Enregistrer")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(Color(.tertiarySystemFill))
                                .foregroundStyle(.primary)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(TactileScaleButtonStyle())

                        Button {
                            AppHaptics.medium()
                            viewModel.connectManual()
                        } label: {
                            HStack(spacing: 6) {
                                if viewModel.connectionState.isBusy {
                                    ProgressView().tint(.white)
                                }
                                Text(viewModel.connectionState.isBusy ? "Connexion..." : "Se connecter")
                                    .font(.subheadline.weight(.bold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Color.accentColor)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(TactileScaleButtonStyle())
                        .disabled(viewModel.connectionState.isBusy)
                    }
                }
                .padding(16)
                .appleGroupedCard(cornerRadius: 18)

                if !viewModel.savedProfiles.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("SERVEURS ENREGISTRÉS")
                            .font(.caption.weight(.bold))
                            .tracking(0.6)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)

                        VStack(spacing: 0) {
                            ForEach(Array(viewModel.savedProfiles.enumerated()), id: \.element.id) { index, profile in
                                HStack(spacing: 12) {
                                    Button {
                                        AppHaptics.selection()
                                        viewModel.applyProfileToForm(profile)
                                    } label: {
                                        HStack(spacing: 12) {
                                            ZStack {
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .fill(Color.accentColor.opacity(0.14))
                                                    .frame(width: 42, height: 42)
                                                Text("FTP")
                                                    .font(.caption.weight(.black))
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
                                            Spacer(minLength: 4)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Button("Connecter") {
                                        AppHaptics.medium()
                                        viewModel.connect(with: profile)
                                    }
                                    .font(.caption.weight(.semibold))
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .contextMenu {
                                    Button("Remplir le formulaire") {
                                        viewModel.applyProfileToForm(profile)
                                    }
                                    Button("Supprimer", role: .destructive) {
                                        viewModel.deleteSavedProfile(profile)
                                    }
                                }

                                if index < viewModel.savedProfiles.count - 1 {
                                    Divider().padding(.leading, 64).opacity(0.5)
                                }
                            }
                        }
                        .appleGroupedCard(cornerRadius: 18)
                    }
                }
            }
            .frame(maxWidth: 680)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - Vue connectée (Explorateur + Recherche + Transferts)

    private var connectedExplorerContent: some View {
        VStack(spacing: 0) {
            // Barre d'outils actions & fil d'Ariane
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        AppHaptics.light()
                        viewModel.goUp()
                    } label: {
                        Text("Parent")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .disabled(!viewModel.canGoUp)

                    Button {
                        AppHaptics.selection()
                        showNewFolderAlert = true
                    } label: {
                        Text("+ Dossier")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    Menu {
                        Button("Depuis Fichiers iPhone") { showFileImporter = true }
                        Button("Depuis Photothèque") { showPhotosPicker = true }
                        Button("Depuis Coffre Local OUT") { showLocalUploadSheet = true }
                    } label: {
                        Text("Envoyer")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.accentColor)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    Spacer(minLength: 4)

                    Menu {
                        Picker("Trier par", selection: $viewModel.sortOption) {
                            ForEach(FTPSortOption.allCases) { opt in
                                Text(opt.title).tag(opt)
                            }
                        }
                    } label: {
                        Text("Tri : \(viewModel.sortOption.title)")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }

                // Fil d'Ariane horizontal
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(viewModel.pathBreadcrumbs.enumerated()), id: \.offset) { idx, crumb in
                            if idx > 0 {
                                Text("/")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.secondary)
                            }
                            Button(crumb.name) {
                                AppHaptics.selection()
                                viewModel.navigate(to: crumb.path)
                            }
                            .font(.caption.weight(idx == viewModel.pathBreadcrumbs.count - 1 ? .bold : .medium))
                            .foregroundStyle(idx == viewModel.pathBreadcrumbs.count - 1 ? Color.accentColor : .secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemGroupedBackground))

            Divider()

            if viewModel.isLoadingDirectory || viewModel.isSearchingRecursive {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(viewModel.isSearchingRecursive ? "Recherche dans les sous-dossiers..." : "Chargement du répertoire...")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 12)
            }

            List {
                if viewModel.displayedItems.isEmpty && !viewModel.isLoadingDirectory && !viewModel.isSearchingRecursive {
                    VStack(spacing: 8) {
                        Text(viewModel.searchText.isEmpty ? "Ce dossier est vide" : "Aucun résultat pour « \(viewModel.searchText) »")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)
                        if !viewModel.searchText.isEmpty && viewModel.searchScope == .currentFolder {
                            Button("Rechercher dans tous les sous-dossiers") {
                                AppHaptics.selection()
                                viewModel.searchScope = .recursive
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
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
                        .contextMenu {
                            if item.isDirectory {
                                Button("Ouvrir le dossier") { viewModel.openItem(item) }
                            } else {
                                Button("Télécharger dans OUT") { viewModel.downloadItem(item) }
                                Button("Détails") { detailItem = item }
                            }
                            Button("Renommer") {
                                renameText = item.name
                                itemToRename = item
                            }
                            Button("Supprimer", role: .destructive) {
                                itemToDelete = item
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable {
                viewModel.refreshCurrentDirectory()
            }
            .searchable(text: $viewModel.searchText, prompt: "Rechercher un fichier ou dossier...")
            .searchScopes($viewModel.searchScope) {
                ForEach(FTPSearchScope.allCases) { scope in
                    Text(scope.title).tag(scope)
                }
            }
        }
    }

    // MARK: - Bandeaux supérieurs

    private var connectedBanner: some View {
        HStack(spacing: 10) {
            LivePulseBeacon(
                color: viewModel.isConnected ? .green : .orange,
                isPulsing: viewModel.connectionState.isBusy,
                dotSize: 9
            )
            VStack(alignment: .leading, spacing: 1) {
                Text(viewModel.connectionState.statusText)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                if viewModel.isConnected {
                    Text(viewModel.currentPath)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Button("Déconnecter", role: .destructive) {
                AppHaptics.soft()
                viewModel.disconnect()
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground))
    }

    private func statusNoticeBanner(_ notice: String) -> some View {
        HStack(spacing: 8) {
            Text(notice)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
            Spacer(minLength: 4)
            if notice.hasPrefix("Récupéré") {
                if let downloaded = viewModel.lastDownloadedFile {
                    Button("Aperçu") {
                        viewModel.previewItem = downloaded
                    }
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.22))
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
                }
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
            Button("OK") {
                viewModel.statusNotice = nil
            }
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white.opacity(0.9))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.teal)
    }

    private func transferProgressBar(_ task: FTPTransferTask) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text("\(task.direction.label) : \(task.filename)")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text(task.statusLine)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button("Annuler", role: .destructive) {
                    viewModel.cancelActiveTransfer()
                }
                .font(.caption2.weight(.bold))
            }

            if let prog = task.progress {
                ProgressView(value: prog)
            } else {
                ProgressView()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.tertiarySystemGroupedBackground))
    }

    private func labeledField(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}

private struct FTPItemRowView: View {
    let item: FTPItem
    let showFullPath: Bool
    let onTapPrimary: () -> Void
    let onDownload: () -> Void

    var body: some View {
        let badge = OUTFileTypeClassifier.badge(fileExtension: item.fileExtension, isDirectory: item.isDirectory)

        HStack(spacing: 12) {
            Button(action: onTapPrimary) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(badge.color.opacity(0.15))
                            .frame(width: 40, height: 40)
                        Text(badge.code)
                            .font(.caption2.weight(.black))
                            .foregroundStyle(badge.color)
                    }

                    VStack(alignment: .leading, spacing: 3) {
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
                Button("Ouvrir", action: onTapPrimary)
                    .font(.caption2.weight(.bold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else {
                Button("Récupérer", action: onDownload)
                    .font(.caption2.weight(.bold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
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
                    Text("Aucun fichier dans le Coffre Local actuel. Importez un fichier dans l'onglet Fichiers ou utilisez « Depuis Fichiers iPhone ».")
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
                                Text("Envoyer")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Choisir un fichier local")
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
                        Button("Télécharger vers Coffre Local") {
                            onDownload()
                        }
                    }
                }
            }
            .navigationTitle("Détails fichier")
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
                    Text("Aucune commande FTP enregistrée.")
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
