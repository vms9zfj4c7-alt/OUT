import SwiftUI

/// Point d'entrée principal de l'application OUT (Outils de transfert & fichiers iOS 16+).
@main
struct OUTApp: App {
    @StateObject private var localNetworkManager: LocalNetworkManager
    @StateObject private var ftpViewModel: FTPViewModel
    @StateObject private var localFilesViewModel: LocalFilesViewModel
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var widgetCenterStore: OUTWidgetCenterStore
    @StateObject private var calendarViewModel: CalendarViewModel
    @StateObject private var cantineViewModel: CantineViewModel
    @StateObject private var torrentViewModel: TorrentViewModel
    @StateObject private var salonViewModel: SalonViewModel

    init() {
        let netManager = LocalNetworkManager()
        let localService = LocalFilesService()
        let store = OUTWidgetCenterStore()
        _widgetCenterStore = StateObject(wrappedValue: store)
        _calendarViewModel = StateObject(wrappedValue: CalendarViewModel(widgetCenterStore: store))
        _cantineViewModel = StateObject(wrappedValue: CantineViewModel(widgetCenterStore: store))
        _torrentViewModel = StateObject(
            wrappedValue: TorrentViewModel(
                localFilesService: localService,
                widgetCenterStore: store
            )
        )
        _salonViewModel = StateObject(
            wrappedValue: SalonViewModel(localFilesService: localService)
        )
        _localNetworkManager = StateObject(wrappedValue: netManager)
        _ftpViewModel = StateObject(
            wrappedValue: FTPViewModel(
                localFilesService: localService,
                localNetworkManager: netManager,
                widgetCenterStore: store
            )
        )
        let localVM = LocalFilesViewModel(service: localService)
        localVM.onVaultActivity = { [weak store] title, subtitle, status in
            store?.recordActivity(
                title: title,
                subtitle: subtitle,
                category: .vault,
                status: status
            )
        }
        _localFilesViewModel = StateObject(wrappedValue: localVM)
    }

    var body: some Scene {
        WindowGroup {
            MainTabView(
                ftpViewModel: ftpViewModel,
                localFilesViewModel: localFilesViewModel,
                localNetworkManager: localNetworkManager,
                widgetCenterStore: widgetCenterStore,
                calendarViewModel: calendarViewModel,
                cantineViewModel: cantineViewModel,
                torrentViewModel: torrentViewModel,
                salonViewModel: salonViewModel
            )
            .onChange(of: scenePhase) { newPhase in
                ftpViewModel.handleScenePhase(newPhase)
                if newPhase == .active {
                    calendarViewModel.refreshOnAppear()
                }
            }
        }
    }
}
