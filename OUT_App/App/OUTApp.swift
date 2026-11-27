import SwiftUI

/// Point d'entrée principal de l'application OUT (Outils de transfert & fichiers iOS 16+).
@main
struct OUTApp: App {
    @StateObject private var ftpViewModel: FTPViewModel
    @StateObject private var localFilesViewModel: LocalFilesViewModel

    init() {
        let localService = LocalFilesService()
        _ftpViewModel = StateObject(wrappedValue: FTPViewModel(localFilesService: localService))
        _localFilesViewModel = StateObject(wrappedValue: LocalFilesViewModel(service: localService))
    }

    var body: some Scene {
        WindowGroup {
            MainTabView(
                ftpViewModel: ftpViewModel,
                localFilesViewModel: localFilesViewModel
            )
        }
    }
}
