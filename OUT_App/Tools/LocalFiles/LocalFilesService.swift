import Foundation
import Combine

/// Fichier ou dossier enregistré localement dans le coffre Documents/OUT.
struct LocalFileItem: Identifiable, Equatable, Hashable {
    var id: URL { url }
    let name: String
    let url: URL
    let isDirectory: Bool
    let size: Int64?
    let modifiedDate: Date?

    var fileExtension: String {
        guard !isDirectory else { return "" }
        return url.pathExtension.lowercased()
    }

    var formattedSize: String {
        if isDirectory { return "Dossier" }
        guard let size else { return "" }
        return OUTFormatters.formatSize(size)
    }

    var formattedDate: String? {
        guard let modifiedDate else { return nil }
        return OUTFormatters.formatDate(modifiedDate)
    }
}

/// Service de gestion des fichiers locaux partagés (Documents/OUT, accessible dans l'app Fichiers iOS).
@MainActor
final class LocalFilesService: ObservableObject {
    @Published private(set) var items: [LocalFileItem] = []
    @Published private(set) var currentDirectory: URL
    @Published var lastErrorMessage: String?

    let rootDirectory: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        self.rootDirectory = docs
        self.currentDirectory = docs
        refresh()
    }

    var isAtRoot: Bool {
        currentDirectory.standardizedFileURL == rootDirectory.standardizedFileURL
    }

    var totalBytesInFolder: Int64 {
        items.reduce(0) { $0 + ($1.size ?? 0) }
    }

    var relativePathDisplay: String {
        let rootPath = rootDirectory.standardizedFileURL.path
        let curPath = currentDirectory.standardizedFileURL.path
        if curPath == rootPath { return "/" }
        let suffix = String(curPath.dropFirst(rootPath.count))
        return suffix.isEmpty ? "/" : suffix
    }

    var pathBreadcrumbs: [(name: String, url: URL)] {
        var crumbs: [(String, URL)] = [("Documents", rootDirectory)]
        let rootPath = rootDirectory.standardizedFileURL.path
        let curPath = currentDirectory.standardizedFileURL.path
        guard curPath != rootPath, curPath.hasPrefix(rootPath) else { return crumbs }
        let rel = String(curPath.dropFirst(rootPath.count))
        var running = rootDirectory
        for comp in rel.split(separator: "/", omittingEmptySubsequences: true) {
            running = running.appendingPathComponent(String(comp), isDirectory: true)
            crumbs.append((String(comp), running))
        }
        return crumbs
    }

    func refresh() {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        do {
            let urls = try FileManager.default.contentsOfDirectory(
                at: currentDirectory,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            )
            var loaded: [LocalFileItem] = []
            loaded.reserveCapacity(urls.count)
            for url in urls {
                let values = try? url.resourceValues(forKeys: Set(keys))
                let isDir = values?.isDirectory ?? false
                let sizeVal = isDir ? nil : values?.fileSize.map(Int64.init)
                loaded.append(
                    LocalFileItem(
                        name: url.lastPathComponent,
                        url: url,
                        isDirectory: isDir,
                        size: sizeVal,
                        modifiedDate: values?.contentModificationDate
                    )
                )
            }
            loaded.sort { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            items = loaded
        } catch {
            lastErrorMessage = "Lecture locale impossible : \(error.localizedDescription)"
            items = []
        }
    }

    func enterDirectory(_ item: LocalFileItem) {
        guard item.isDirectory else { return }
        navigate(to: item.url)
    }

    func navigate(to directoryURL: URL) {
        let targetPath = directoryURL.standardizedFileURL.path
        let rootPath = rootDirectory.standardizedFileURL.path
        if targetPath.hasPrefix(rootPath) {
            currentDirectory = directoryURL
        } else {
            currentDirectory = rootDirectory
        }
        refresh()
    }

    func goUp() {
        guard !isAtRoot else { return }
        let parent = currentDirectory.deletingLastPathComponent()
        if parent.standardizedFileURL.path.hasPrefix(rootDirectory.standardizedFileURL.path) {
            currentDirectory = parent
            refresh()
        } else {
            currentDirectory = rootDirectory
            refresh()
        }
    }

    func createFolder(named rawName: String) {
        let cleaned = Self.sanitizeFilename(rawName)
        guard !cleaned.isEmpty else { return }
        let folderURL = currentDirectory.appendingPathComponent(cleaned, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
            refresh()
        } catch {
            lastErrorMessage = "Création dossier impossible : \(error.localizedDescription)"
        }
    }

    func rename(item: LocalFileItem, to rawName: String) {
        let cleaned = Self.sanitizeFilename(rawName)
        guard !cleaned.isEmpty, cleaned != item.name else { return }
        let destURL = item.url.deletingLastPathComponent().appendingPathComponent(cleaned)
        do {
            try FileManager.default.moveItem(at: item.url, to: destURL)
            refresh()
        } catch {
            lastErrorMessage = "Renommage impossible : \(error.localizedDescription)"
        }
    }

    func delete(item: LocalFileItem) {
        do {
            try FileManager.default.removeItem(at: item.url)
            refresh()
        } catch {
            lastErrorMessage = "Suppression impossible : \(error.localizedDescription)"
        }
    }

    @discardableResult
    func importExternalFile(from sourceURL: URL) throws -> URL {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }
        let dest = Self.uniqueDestinationURL(in: currentDirectory, filename: sourceURL.lastPathComponent)
        try FileManager.default.copyItem(at: sourceURL, to: dest)
        OUTLocalFileStore.recordSavedFile(url: dest, isDownload: false, rootDir: rootDirectory)
        refresh()
        return dest
    }

    @discardableResult
    func saveDownloadedTempFile(tempURL: URL, preferredFilename: String) throws -> URL {
        let cleanName = Self.sanitizeFilename(preferredFilename)
        let finalName = cleanName.isEmpty ? "fichier_ftp" : cleanName
        let dest = Self.uniqueDestinationURL(in: rootDirectory, filename: finalName)
        try FileManager.default.moveItem(at: tempURL, to: dest)
        OUTLocalFileStore.recordSavedFile(url: dest, isDownload: true, rootDir: rootDirectory)
        refresh()
        return dest
    }

    @discardableResult
    func saveImportedData(_ data: Data, filename: String) throws -> URL {
        let cleanName = Self.sanitizeFilename(filename)
        let dest = Self.uniqueDestinationURL(in: currentDirectory, filename: cleanName.isEmpty ? "media.bin" : cleanName)
        try data.write(to: dest, options: .atomic)
        OUTLocalFileStore.recordSavedFile(url: dest, isDownload: false, rootDir: rootDirectory)
        refresh()
        return dest
    }

    nonisolated static func uniqueDestinationURL(in directory: URL, filename: String) -> URL {
        let cleaned = sanitizeFilename(filename)
        let safeName = cleaned.isEmpty ? "fichier" : cleaned
        let ns = safeName as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        var candidate = directory.appendingPathComponent(safeName)
        var counter = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let nextName = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            candidate = directory.appendingPathComponent(nextName)
            counter += 1
        }
        return candidate
    }

    nonisolated static func sanitizeFilename(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:")
        return name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: invalid)
            .joined(separator: "_")
    }
}
