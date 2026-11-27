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
    var totalFolderSizeText: String {
        OUTFormatters.formatSize(service.totalBytesInFolder)
    }

    func refresh() {
        service.refresh()
    }

    func openItem(_ item: LocalFileItem) {
        if item.isDirectory {
            service.enterDirectory(item)
        } else {
            previewItem = PreviewFileItem(url: item.url)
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
            var importedCount = 0
            for url in urls {
                if (try? service.importExternalFile(from: url)) != nil {
                    importedCount += 1
                }
            }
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

    func importPhoto(_ item: PhotosPickerItem) {
        Task {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    errorMessage = "Lecture du média impossible."
                    return
                }
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let filename = "media_\(Int(Date().timeIntervalSince1970)).\(ext)"
                let saved = try service.saveImportedData(data, filename: filename)
                statusNotice = "Enregistré : \(saved.lastPathComponent)"
                AppHaptics.success()
            } catch {
                errorMessage = "Import photo impossible : \(error.localizedDescription)"
            }
        }
    }
}
