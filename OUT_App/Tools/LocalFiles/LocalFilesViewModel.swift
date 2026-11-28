import Foundation
import Combine
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// ViewModel gérant l'explorateur de fichiers locaux OUT (recherche, aperçu, import, partage).
@MainActor
final class LocalFilesViewModel: ObservableObject {
    @Published var searchText: String = ""
    @Published var sortOption: FTPSortOption = .name
    @Published private(set) var filteredItems: [LocalFileItem] = []
    @Published var previewItem: PreviewFileItem?
    @Published var statusNotice: String?
    @Published var errorMessage: String?

    let service: LocalFilesService
    private var cancellables: Set<AnyCancellable> = []

    init(service: LocalFilesService) {
        self.service = service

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

    func refresh() {
        service.refresh()
    }

    func navigate(to url: URL) {
        service.navigate(to: url)
    }

    func openItem(_ item: LocalFileItem) {
        if item.isDirectory {
            service.enterDirectory(item)
        } else {
            let fileURLs = filteredItems.filter { !$0.isDirectory }.map(\.url)
            if let idx = fileURLs.firstIndex(of: item.url) {
                previewItem = PreviewFileItem(urls: fileURLs, initialIndex: idx)
            } else {
                previewItem = PreviewFileItem(url: item.url)
            }
        }
    }

    func goUp() {
        service.goUp()
    }

    func createFolder(named name: String) {
        service.createFolder(named: name)
    }

    func renameItem(_ item: LocalFileItem, to newName: String) {
        service.rename(item: item, to: newName)
    }

    func deleteItem(_ item: LocalFileItem) {
        service.delete(item: item)
    }

    func importPickedFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            errorMessage = "Import impossible : \(error.localizedDescription)"
        case .success(let urls):
            guard !urls.isEmpty else { return }
            let targetDir = service.currentDirectory
            Task {
                let importedCount = await Task.detached(priority: .userInitiated) {
                    var count = 0
                    for url in urls {
                        let accessed = url.startAccessingSecurityScopedResource()
                        defer {
                            if accessed { url.stopAccessingSecurityScopedResource() }
                        }
                        let dest = LocalFilesService.uniqueDestinationURL(in: targetDir, filename: url.lastPathComponent)
                        if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                            count += 1
                        }
                    }
                    return count
                }.value

                service.refresh()
                if importedCount > 0 {
                    statusNotice = importedCount == 1
                        ? "1 fichier importé dans Coffre Local."
                        : "\(importedCount) fichiers importés dans Coffre Local."
                    AppHaptics.success()
                } else {
                    errorMessage = "Aucun fichier n'a pu être copié."
                }
            }
        }
    }

    func importPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        let targetDir = service.currentDirectory
        Task {
            var importedCount = 0
            var lastName = ""

            for (index, item) in items.enumerated() {
                guard let resolved = await PickedMediaFile.resolve(item: item, index: index) else {
                    continue
                }
                let dest = LocalFilesService.uniqueDestinationURL(in: targetDir, filename: resolved.filename)
                do {
                    try FileManager.default.moveItem(at: resolved.url, to: dest)
                    importedCount += 1
                    lastName = dest.lastPathComponent
                } catch {
                    try? FileManager.default.removeItem(at: resolved.url)
                }
            }

            service.refresh()
            if importedCount > 0 {
                statusNotice = importedCount == 1
                    ? "Enregistré : \(lastName)"
                    : "\(importedCount) médias importés dans Coffre Local."
                AppHaptics.success()
            } else {
                errorMessage = "Import média impossible."
            }
        }
    }
}
