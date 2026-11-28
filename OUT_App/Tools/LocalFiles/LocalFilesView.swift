import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Coffre local OUT : recherche, aperçu QuickLook, partage et envoi FTP en un geste.
struct LocalFilesView: View {
    @ObservedObject var viewModel: LocalFilesViewModel
    @ObservedObject var ftpViewModel: FTPViewModel

    @State private var showFileImporter = false
    @State private var showPhotosPicker = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var itemToRename: LocalFileItem?
    @State private var renameText = ""
    @State private var itemToDelete: LocalFileItem?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            ZStack {
                ScrollViewReader { scrollProxy in
                    List {
                    Section {
                        if viewModel.filteredItems.isEmpty {
                            OUTEmptyStateView(
                                symbol: viewModel.searchText.isEmpty ? "folder" : "magnifyingglass",
                                symbolColor: viewModel.searchText.isEmpty ? .teal : .secondary,
                                title: viewModel.searchText.isEmpty ? "Aucun fichier local" : "Aucun résultat",
                                subtitle: viewModel.searchText.isEmpty
                                    ? "Les téléchargements FTP et imports iPhone apparaissent ici et dans l'app Fichiers."
                                    : "Aucun élément ne correspond à « \(viewModel.searchText) ».",
                                actionTitle: viewModel.searchText.isEmpty ? "Importer un fichier" : nil,
                                actionSymbol: viewModel.searchText.isEmpty ? "doc.badge.plus" : nil,
                                onAction: viewModel.searchText.isEmpty ? { showFileImporter = true } : nil
                            )
                            .listRowBackground(Color.clear)
                        } else {
                            ForEach(viewModel.filteredItems) { item in
                                LocalFileRowView(
                                    item: item,
                                    canUploadFTP: ftpViewModel.isConnected && !item.isDirectory,
                                    onTap: {
                                        AppHaptics.selection()
                                        viewModel.openItem(item)
                                    },
                                    onUploadFTP: {
                                        AppHaptics.medium()
                                        ftpViewModel.uploadLocalFileItem(item)
                                    }
                                )
                                .listRowInsets(EdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 14))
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
                                    Button {
                                        viewModel.openItem(item)
                                    } label: {
                                        Label(item.isDirectory ? "Ouvrir" : "Aperçu", systemImage: item.isDirectory ? "folder" : "eye")
                                    }
                                    if ftpViewModel.isConnected && !item.isDirectory {
                                        Button {
                                            ftpViewModel.uploadLocalFileItem(item)
                                        } label: {
                                            Label("Envoyer vers FTP", systemImage: "arrow.up.circle")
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
                    } header: {
                        HStack(spacing: 8) {
                            Text(viewModel.isAtRoot ? "Documents OUT" : viewModel.relativePathDisplay)
                            Spacer()
                            if !viewModel.filteredItems.isEmpty {
                                Text("\(viewModel.filteredItems.count) • \(viewModel.totalFolderSizeText)")
                            }
                        }
                        .textCase(nil)
                        .font(.caption.weight(.medium))
                        .id("out_local_list_top")
                    }
                }
                .listStyle(.insetGrouped)
                .scrollDismissesKeyboard(.interactively)
                .refreshable {
                    viewModel.refresh()
                }
                .onChange(of: viewModel.currentFolderPath) { _ in
                    DispatchQueue.main.async {
                        if let firstID = viewModel.filteredItems.first?.id {
                            scrollProxy.scrollTo(firstID, anchor: .top)
                        } else {
                            scrollProxy.scrollTo("out_local_list_top", anchor: .top)
                        }
                    }
                }
                }
                .background(Color(.systemGroupedBackground))
                .id(viewModel.currentFolderPath)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .push(from: viewModel.navigationDirection == .forward ? .trailing : .leading)
                )
            }
            .clipped()
            .animation(
                AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion),
                value: viewModel.currentFolderPath
            )
            .safeAreaInset(edge: .top, spacing: 0) {
                OUTBreadcrumbBar(
                    items: viewModel.pathBreadcrumbs.map {
                        OUTBreadcrumbItem(
                            id: $0.url.path,
                            title: $0.name,
                            isRoot: $0.url == viewModel.service.rootDirectory
                        )
                    }
                ) { selected in
                    viewModel.navigate(to: URL(fileURLWithPath: selected.id))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                let bottomClearance: CGFloat =
                    (ftpViewModel.hasActiveTransfer ? 84 : 0)
                    + ((viewModel.statusNotice ?? ftpViewModel.statusNotice) != nil ? 58 : 0)
                    + (viewModel.isSearchPresented ? 72 : 0)
                if bottomClearance > 0 {
                    Color.clear
                        .frame(height: bottomClearance)
                        .allowsHitTesting(false)
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Fichiers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(viewModel.isAtRoot ? "Fichiers" : URL(fileURLWithPath: viewModel.currentFolderPath).lastPathComponent)
                        .font(.headline.weight(.semibold))
                        .lineLimit(1)
                        .animation(
                            AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion),
                            value: viewModel.currentFolderPath
                        )
                }

                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        AppHaptics.light()
                        viewModel.goUp()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.body.weight(.semibold))
                    }
                    .accessibilityLabel("Dossier parent")
                    .opacity(viewModel.isAtRoot ? 0 : 1)
                    .scaleEffect(viewModel.isAtRoot ? 0.75 : 1)
                    .allowsHitTesting(!viewModel.isAtRoot)
                    .animation(
                        AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion),
                        value: viewModel.isAtRoot
                    )
                }

                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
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
                                Label("Importer depuis Fichiers", systemImage: "doc.badge.plus")
                            }
                            Button {
                                DispatchQueue.main.async {
                                    showPhotosPicker = true
                                }
                            } label: {
                                Label("Importer depuis Photothèque", systemImage: "photo.on.rectangle.angled")
                            }
                            Button {
                                DispatchQueue.main.async {
                                    showNewFolderAlert = true
                                }
                            } label: {
                                Label("Nouveau dossier", systemImage: "folder.badge.plus")
                            }
                        } label: {
                            Image(systemName: "plus")
                        }

                        Menu {
                            Picker("Trier par", selection: $viewModel.sortOption) {
                                ForEach(FTPSortOption.allCases) { opt in
                                    Text(opt.title).tag(opt)
                                }
                            }
                            Button {
                                viewModel.refresh()
                            } label: {
                                Label("Actualiser", systemImage: "arrow.clockwise")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
            .onAppear {
                viewModel.refresh()
            }
            .background(localFilesPresentationsLayer)
        }
    }

    @ViewBuilder
    private var localFilesPresentationsLayer: some View {
        ZStack {
            Color.clear
                .sheet(isPresented: $showFileImporter) {
                    OUTDocumentPickerSheet { urls in
                        viewModel.importPickedURLs(urls)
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
                    viewModel.importPhotos(picked)
                }

            Color.clear
                .sheet(item: $viewModel.previewItem) { item in
                    QuickLookPreviewSheet(item: item)
                }

            Color.clear
                .alert("Nouveau dossier local", isPresented: $showNewFolderAlert) {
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
                    "Supprimer",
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
                    Text(itemToDelete.map { "Supprimer « \($0.name) » de votre iPhone ?" } ?? "")
                }

            Color.clear
                .alert(
                    "Fichiers",
                    isPresented: Binding(
                        get: { viewModel.errorMessage != nil },
                        set: { if !$0 { viewModel.errorMessage = nil } }
                    )
                ) {
                    Button("OK", role: .cancel) { viewModel.errorMessage = nil }
                } message: {
                    Text(viewModel.errorMessage ?? "")
                }
        }
        .allowsHitTesting(false)
    }
}

private struct LocalFileRowView: View {
    let item: LocalFileItem
    let canUploadFTP: Bool
    let onTap: () -> Void
    let onUploadFTP: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onTap) {
                HStack(spacing: 12) {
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
                            if !item.formattedSize.isEmpty {
                                Text(item.formattedSize)
                            }
                            if let d = item.formattedDate {
                                if !item.formattedSize.isEmpty {
                                    Text("•")
                                }
                                Text(d)
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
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
                HStack(spacing: 12) {
                    if canUploadFTP {
                        Button(action: onUploadFTP) {
                            Image(systemName: "arrow.up.circle")
                                .font(.title3)
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.borderless)
                    }
                    ShareLink(item: item.url) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
