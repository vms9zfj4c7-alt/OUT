import CoreTransferable
import Foundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Sélecteur de fichiers natif UIKit (asCopy: true) garantissant le déclenchement fiable du bouton « Ouvrir » sur iOS.
struct OUTDocumentPickerSheet: UIViewControllerRepresentable {
    var contentTypes: [UTType] = [.data, .content, .package]
    var allowsMultipleSelection: Bool = true
    let onPick: ([URL]) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onDismiss: { dismiss() })
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {
        context.coordinator.onPick = onPick
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var onPick: ([URL]) -> Void
        private let onDismiss: () -> Void

        init(onPick: @escaping ([URL]) -> Void, onDismiss: @escaping () -> Void) {
            self.onPick = onPick
            self.onDismiss = onDismiss
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onDismiss()
            guard !urls.isEmpty else { return }
            let callback = onPick
            DispatchQueue.main.async {
                callback(urls)
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onDismiss()
        }
    }
}

/// Représentation fichier sur disque pour PhotosPicker : évite de charger vidéos et photos RAW entièrement en RAM.
struct PickedMediaFile: Transferable, Sendable {
    let url: URL
    let suggestedName: String?

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            try copyToTemporaryURL(from: received.file, defaultExtension: "mov")
        }
        FileRepresentation(importedContentType: .image) { received in
            try copyToTemporaryURL(from: received.file, defaultExtension: "jpg")
        }
        DataRepresentation(importedContentType: .data) { data in
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("out_media_\(UUID().uuidString).bin")
            try data.write(to: dest, options: .atomic)
            return PickedMediaFile(url: dest, suggestedName: nil)
        }
    }

    private static func copyToTemporaryURL(from source: URL, defaultExtension: String) throws -> PickedMediaFile {
        let ext = source.pathExtension.isEmpty ? defaultExtension : source.pathExtension
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("out_media_\(UUID().uuidString).\(ext)")
        try FileManager.default.copyItem(at: source, to: dest)
        let candidateName = source.lastPathComponent
        let hasUsableName = !candidateName.isEmpty && !(candidateName as NSString).pathExtension.isEmpty
        return PickedMediaFile(url: dest, suggestedName: hasUsableName ? candidateName : nil)
    }

    /// Résout un élément PhotosPickerItem vers un fichier temporaire sur disque sans saturer la mémoire.
    static func resolve(item: PhotosPickerItem, index: Int) async -> (url: URL, filename: String)? {
        let fallbackExt = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
        let timestamp = Int(Date().timeIntervalSince1970)

        if let file = try? await item.loadTransferable(type: PickedMediaFile.self) {
            let ext = file.url.pathExtension
            let name: String
            if let suggested = file.suggestedName {
                name = suggested
            } else {
                let effectiveExt = (ext.isEmpty || ext == "bin") ? fallbackExt : ext
                name = "media_\(timestamp)_\(index + 1).\(effectiveExt)"
            }
            return (url: file.url, filename: name)
        }

        if let data = try? await item.loadTransferable(type: Data.self) {
            let filename = "media_\(timestamp)_\(index + 1).\(fallbackExt)"
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("out_media_\(UUID().uuidString).\(fallbackExt)")
            if (try? data.write(to: tempURL, options: .atomic)) != nil {
                return (url: tempURL, filename: filename)
            }
        }

        return nil
    }
}
