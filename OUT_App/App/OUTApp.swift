import SwiftUI

/// Point d'entrée principal de l'application OUT (Outils de transfert & fichiers iOS 16+).
@main
struct OUTApp: App {
    @StateObject private var localNetworkManager: LocalNetworkManager
    @StateObject private var ftpViewModel: FTPViewModel
    @StateObject private var localFilesViewModel: LocalFilesViewModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let netManager = LocalNetworkManager()
        let localService = LocalFilesService()
        _localNetworkManager = StateObject(wrappedValue: netManager)
        _ftpViewModel = StateObject(
            wrappedValue: FTPViewModel(
                localFilesService: localService,
                localNetworkManager: netManager
            )
        )
        _localFilesViewModel = StateObject(wrappedValue: LocalFilesViewModel(service: localService))
    }

    var body: some Scene {
        WindowGroup {
            MainTabView(
                ftpViewModel: ftpViewModel,
                localFilesViewModel: localFilesViewModel,
                localNetworkManager: localNetworkManager
            )
            .onChange(of: scenePhase) { newPhase in
                ftpViewModel.handleScenePhase(newPhase)
            }
        }
    }
}
