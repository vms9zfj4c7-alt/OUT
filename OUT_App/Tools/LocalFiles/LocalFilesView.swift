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

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let notice = viewModel.statusNotice {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.white)
                        Text(notice)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                        Spacer()
                        Button {
                            viewModel.statusNotice = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.teal)
                }

                List {
                    Section {
                        if viewModel.filteredItems.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: viewModel.searchText.isEmpty ? "folder" : "magnifyingglass")
                                    .font(.title2)
                                    .foregroundStyle(.secondary)
                                Text(viewModel.searchText.isEmpty ? "Aucun fichier local" : "Aucun résultat")
                                    .font(.subheadline.weight(.semibold))
                                    .multilineTextAlignment(.center)
                                Text("Les téléchargements FTP et imports iPhone apparaissent ici et dans l'app Fichiers.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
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
                        Text(viewModel.isAtRoot ? "Documents OUT" : viewModel.relativePathDisplay)
                    } footer: {
                        if !viewModel.filteredItems.isEmpty {
                            Text("\(viewModel.filteredItems.count) élément(s) • \(viewModel.totalFolderSizeText)")
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .refreshable {
                    viewModel.refresh()
                }
                .searchable(text: $viewModel.searchText, prompt: "Rechercher un fichier local...")
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Fichiers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !viewModel.isAtRoot {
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
                        Menu {
                            Button {
                                showFileImporter = true
                            } label: {
                                Label("Importer depuis Fichiers", systemImage: "doc.badge.plus")
                            }
                            Button {
                                showPhotosPicker = true
                            } label: {
                                Label("Importer depuis Photothèque", systemImage: "photo.on.rectangle.angled")
                            }
                            Button {
                                showNewFolderAlert = true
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
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                viewModel.importPickedFiles(result)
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
                for item in picked {
                    viewModel.importPhoto(item)
                }
            }
            .sheet(item: $viewModel.previewItem) { item in
                QuickLookPreviewSheet(url: item.url)
            }
            .alert("Nouveau dossier local", isPresented: $showNewFolderAlert) {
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
    }
}

private struct LocalFileRowView: View {
    let item: LocalFileItem
    let canUploadFTP: Bool
    let onTap: () -> Void
    let onUploadFTP: () -> Void

    var body: some View {
        let visual = OUTFileTypeClassifier.visual(fileExtension: item.fileExtension, isDirectory: item.isDirectory)

        HStack(spacing: 12) {
            Button(action: onTap) {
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
                            Image(systemName: "arrow.up.circle.fill")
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
