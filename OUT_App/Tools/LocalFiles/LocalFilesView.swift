import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Coffre de fichiers locaux OUT : recherche, aperçu QuickLook, partage et envoi rapide vers FTP.
struct LocalFilesView: View {
    @ObservedObject var viewModel: LocalFilesViewModel
    @ObservedObject var ftpViewModel: FTPViewModel

    @State private var showFileImporter = false
    @State private var showPhotosPicker = false
    @State private var selectedPhotoItem: PhotosPickerItem?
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
                        Text(notice)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                        Spacer()
                        Button("OK") { viewModel.statusNotice = nil }
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.teal)
                }

                // Barre d'actions locales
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
                    .disabled(viewModel.isAtRoot)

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
                    } label: {
                        Text("Importer")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.teal)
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
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground))

                Divider()

                List {
                    Section {
                        if viewModel.filteredItems.isEmpty {
                            VStack(spacing: 8) {
                                Text(viewModel.searchText.isEmpty ? "Coffre Local vide" : "Aucun fichier trouvé")
                                    .font(.subheadline.weight(.semibold))
                                    .multilineTextAlignment(.center)
                                Text("Les fichiers récupérés depuis FTP ou importés depuis l'iPhone apparaissent ici et dans l'app Fichiers d'Apple.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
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
                                .contextMenu {
                                    Button(item.isDirectory ? "Ouvrir" : "Aperçu") {
                                        viewModel.openItem(item)
                                    }
                                    if ftpViewModel.isConnected && !item.isDirectory {
                                        Button("Envoyer vers FTP") {
                                            ftpViewModel.uploadLocalFileItem(item)
                                        }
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
                    } header: {
                        Text("Dossier : \(viewModel.relativePathDisplay)")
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
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Actualiser") {
                        AppHaptics.light()
                        viewModel.refresh()
                    }
                    .font(.subheadline.weight(.medium))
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
                selection: $selectedPhotoItem,
                matching: .any(of: [.images, .videos])
            )
            .onChange(of: selectedPhotoItem) { newItem in
                guard let newItem else { return }
                selectedPhotoItem = nil
                viewModel.importPhoto(newItem)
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
        let badge = OUTFileTypeClassifier.badge(fileExtension: item.fileExtension, isDirectory: item.isDirectory)

        HStack(spacing: 12) {
            Button(action: onTap) {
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

            if !item.isDirectory {
                if canUploadFTP {
                    Button("FTP", action: onUploadFTP)
                        .font(.caption2.weight(.bold))
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                ShareLink(item: item.url) {
                    Text("Partager")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }
}
