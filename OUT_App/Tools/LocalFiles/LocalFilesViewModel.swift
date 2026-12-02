import Foundation
import Combine
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// ViewModel gérant l'explorateur de fichiers locaux OUT (recherche, aperçu, import, partage).
@MainActor
final class LocalFilesViewModel: ObservableObject {
    @Published var searchText: String = ""
    @Published var isSearchPresented: Bool = false
    @Published private(set) var searchFocusTrigger: Int = 0
    @Published var sortOption: FTPSortOption = .name
    @Published private(set) var filteredItems: [LocalFileItem] = []
    @Published private(set) var currentFolderPath: String
    @Published private(set) var navigationDirection: OUTNavigationDirection = .forward
    @Published var previewItem: PreviewFileItem?
    @Published var activeVideoPlayerItem: OUTVideoPlayerLaunchItem?
    @Published var statusNotice: String?
    @Published var errorMessage: String?

    let service: LocalFilesService
    var onVaultActivity: ((String, String, OUTActivityEventItem.Status) -> Void)?
    private var cancellables: Set<AnyCancellable> = []

    init(service: LocalFilesService) {
        self.service = service
        self.currentFolderPath = service.currentDirectory.standardizedFileURL.path

        Publishers.CombineLatest3(service.$items, $searchText, $sortOption)
            .map { items, rawQuery, sort in
                let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                let matching = query.isEmpty ? items : items.filter {
                    $0.name.localizedCaseInsensitiveContains(query)
                        || $0.fileExtension.localizedCaseInsensitiveContains(query)
                }
                return matching.sorted { lhs, rhs in
                    if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                    switch sort {
                    case .name:
                        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                    case .size:
                        let ls = lhs.size ?? -1
                        let rs = rhs.size ?? -1
                        if ls != rs { return ls > rs }
                        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                    case .date:
                        let ld = lhs.modifiedDate ?? .distantPast
                        let rd = rhs.modifiedDate ?? .distantPast
                        if ld != rd { return ld > rd }
                        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                    }
                }
            }
            .assign(to: &$filteredItems)

        service.$lastErrorMessage
            .compactMap { $0 }
            .assign(to: &$errorMessage)
    }

    var isAtRoot: Bool { service.isAtRoot }
    var relativePathDisplay: String { service.relativePathDisplay }
    var pathBreadcrumbs: [(name: String, url: URL)] { service.pathBreadcrumbs }
    var totalFolderSizeText: String {
        OUTFormatters.formatSize(service.totalBytesInFolder)
    }

    func openSearch() {
        if !isSearchPresented {
            isSearchPresented = true
        }
        searchFocusTrigger &+= 1
    }

    func closeSearch() {
        searchText = ""
        isSearchPresented = false
    }

    func refresh() {
        service.refresh()
        currentFolderPath = service.currentDirectory.standardizedFileURL.path
    }

    func navigate(to url: URL) {
        let oldDepth = service.currentDirectory.standardizedFileURL.pathComponents.count
        let newDepth = url.standardizedFileURL.pathComponents.count
        navigationDirection = (newDepth < oldDepth) ? .backward : .forward
        closeSearch()
        service.navigate(to: url)
        currentFolderPath = service.currentDirectory.standardizedFileURL.path
    }

    func openItem(_ item: LocalFileItem) {
        if item.isDirectory {
            navigationDirection = .forward
            closeSearch()
            service.enterDirectory(item)
            currentFolderPath = service.currentDirectory.standardizedFileURL.path
        } else if OUTVideoFormatSupport.isVideoExtension(item.fileExtension) {
            activeVideoPlayerItem = OUTVideoPlayerLaunchItem(
                title: item.name,
                fileName: item.name,
                fileSizeBytes: item.size ?? 0,
                source: .direct(url: item.url, isLocalFile: true, sourceLabel: "Coffre local OUT")
            )
        } else {
            previewWithQuickLook(item)
        }
    }

    func previewWithQuickLook(_ item: LocalFileItem) {
        guard !item.isDirectory else { return }
        let fileURLs = filteredItems.filter { !$0.isDirectory }.map(\.url)
        if let idx = fileURLs.firstIndex(of: item.url) {
            previewItem = PreviewFileItem(urls: fileURLs, initialIndex: idx)
        } else {
            previewItem = PreviewFileItem(url: item.url)
        }
    }

    func goUp() {
        navigationDirection = .backward
        closeSearch()
        service.goUp()
        currentFolderPath = service.currentDirectory.standardizedFileURL.path
    }

    func createFolder(named name: String) {
        service.createFolder(named: name)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            onVaultActivity?("Dossier créé : \(trimmed)", "Coffre local OUT", .completed)
        }
    }

    func renameItem(_ item: LocalFileItem, to newName: String) {
        service.rename(item: item, to: newName)
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            onVaultActivity?("Renommé : \(trimmed)", "Ancien : \(item.name)", .info)
        }
    }

    func deleteItem(_ item: LocalFileItem) {
        service.delete(item: item)
        onVaultActivity?("Supprimé : \(item.name)", "Coffre local OUT", .info)
    }

    func importPickedURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let targetDir = service.currentDirectory
        let rootDir = service.rootDirectory
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                var count = 0
                var lastDest: URL?
                for url in urls {
                    let dest = LocalFilesService.uniqueDestinationURL(in: targetDir, filename: url.lastPathComponent)
                    do {
                        try FileManager.default.moveItem(at: url, to: dest)
                        count += 1
                        lastDest = dest
                    } catch {
                        if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                            try? FileManager.default.removeItem(at: url)
                            count += 1
                            lastDest = dest
                        }
                    }
                }
                return (count, lastDest)
            }.value

            if let lastDest = result.1 {
                OUTLocalFileStore.recordSavedFile(url: lastDest, isDownload: false, rootDir: rootDir)
            }
            let importedCount = result.0
            service.refresh()
            if importedCount > 0 {
                let notice = importedCount == 1
                    ? "1 fichier importé dans Coffre Local."
                    : "\(importedCount) fichiers importés dans Coffre Local."
                statusNotice = notice
                onVaultActivity?(
                    result.1.map { "Importé : \($0.lastPathComponent)" } ?? notice,
                    "Coffre local OUT",
                    .completed
                )
                AppHaptics.success()
            } else {
                errorMessage = "Aucun fichier n'a pu être copié."
                onVaultActivity?("Échec d'importation locale", "Coffre local OUT", .failed)
            }
        }
    }

    func importPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        let targetDir = service.currentDirectory
        let rootDir = service.rootDirectory
        Task {
            var importedCount = 0
            var lastName = ""
            var lastDest: URL?

            for (index, item) in items.enumerated() {
                guard let resolved = await PickedMediaFile.resolve(item: item, index: index) else {
                    continue
                }
                let dest = LocalFilesService.uniqueDestinationURL(in: targetDir, filename: resolved.filename)
                do {
                    try FileManager.default.moveItem(at: resolved.url, to: dest)
                    importedCount += 1
                    lastName = dest.lastPathComponent
                    lastDest = dest
                } catch {
                    try? FileManager.default.removeItem(at: resolved.url)
                }
            }

            if let lastDest {
                OUTLocalFileStore.recordSavedFile(url: lastDest, isDownload: false, rootDir: rootDir)
            }
            service.refresh()
            if importedCount > 0 {
                let notice = importedCount == 1
                    ? "Enregistré : \(lastName)"
                    : "\(importedCount) médias importés dans Coffre Local."
                statusNotice = notice
                onVaultActivity?(
                    notice,
                    "Photothèque vers OUT",
                    .completed
                )
                AppHaptics.success()
            } else {
                errorMessage = "Import média impossible."
                onVaultActivity?("Import média impossible", "Photothèque vers OUT", .failed)
            }
        }
    }
}
