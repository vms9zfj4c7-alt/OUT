import QuickLook
import SwiftUI
import UIKit

/// Élément de prévisualisation QuickLook multi-fichiers pour naviguer d'un fichier à l'autre par balayage.
struct PreviewFileItem: Identifiable, Equatable {
    let id = UUID()
    let urls: [URL]
    let initialIndex: Int

    var primaryURL: URL? {
        urls.indices.contains(initialIndex) ? urls[initialIndex] : urls.first
    }

    init(url: URL) {
        self.urls = [url]
        self.initialIndex = 0
    }

    init(urls: [URL], initialIndex: Int) {
        self.urls = urls
        self.initialIndex = urls.isEmpty ? 0 : min(max(0, initialIndex), urls.count - 1)
    }
}

/// Aperçu natif iOS (PDF, images, vidéo, texte, archives) via QLPreviewController avec navigation fichier par fichier.
struct QuickLookPreviewSheet: UIViewControllerRepresentable {
    let item: PreviewFileItem
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(urls: item.urls, initialIndex: item.initialIndex, onDismiss: { dismiss() })
    }

    func makeUIViewController(context: Context) -> UINavigationController {
        let preview = QLPreviewController()
        preview.dataSource = context.coordinator
        if item.urls.indices.contains(item.initialIndex) {
            preview.currentPreviewItemIndex = item.initialIndex
        }
        preview.navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Fermer",
            style: .done,
            target: context.coordinator,
            action: #selector(Coordinator.closeTapped)
        )
        return UINavigationController(rootViewController: preview)
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {
        let changed = context.coordinator.urls != item.urls || context.coordinator.currentIndex != item.initialIndex
        guard changed else { return }
        context.coordinator.urls = item.urls
        context.coordinator.currentIndex = item.initialIndex
        if let preview = uiViewController.viewControllers.first as? QLPreviewController {
            preview.reloadData()
            if item.urls.indices.contains(item.initialIndex) {
                preview.currentPreviewItemIndex = item.initialIndex
            }
        }
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var urls: [URL]
        var currentIndex: Int
        private let onDismiss: () -> Void

        init(urls: [URL], initialIndex: Int, onDismiss: @escaping () -> Void) {
            self.urls = urls
            self.currentIndex = initialIndex
            self.onDismiss = onDismiss
        }

        @objc func closeTapped() {
            onDismiss()
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            urls.count
        }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            urls[index] as NSURL
        }
    }
}
