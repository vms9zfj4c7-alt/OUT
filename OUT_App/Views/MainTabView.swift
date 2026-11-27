import SwiftUI

/// Navigation principale par onglets de l'application OUT (mémorise le dernier onglet ouvert).
struct MainTabView: View {
    @ObservedObject var ftpViewModel: FTPViewModel
    @ObservedObject var localFilesViewModel: LocalFilesViewModel
    @ObservedObject var localNetworkManager: LocalNetworkManager
    @AppStorage("out_selected_tab_v1") private var selectedTabRaw: Int = OUTTab.ftp.rawValue

    private var selectedTabBinding: Binding<OUTTab> {
        Binding(
            get: { OUTTab(rawValue: selectedTabRaw) ?? .ftp },
            set: { selectedTabRaw = $0.rawValue }
        )
    }

    var body: some View {
        TabView(selection: selectedTabBinding) {
            OutilsHomeView(
                ftpViewModel: ftpViewModel,
                localFilesViewModel: localFilesViewModel,
                localNetworkManager: localNetworkManager,
                onOpenTab: { target in
                    withAnimation(AppleMotion.fluidSpring) {
                        selectedTabRaw = target.rawValue
                    }
                }
            )
            .tabItem {
                Label("Outils", systemImage: "square.grid.2x2.fill")
            }
            .tag(OUTTab.tools)

            FTPView(
                viewModel: ftpViewModel,
                localNetworkManager: localNetworkManager,
                localFilesService: localFilesViewModel.service,
                onOpenLocalFiles: {
                    withAnimation(AppleMotion.fluidSpring) {
                        selectedTabRaw = OUTTab.files.rawValue
                    }
                }
            )
            .tabItem {
                Label("FTP", systemImage: "arrow.up.arrow.down.circle.fill")
            }
            .tag(OUTTab.ftp)

            LocalFilesView(
                viewModel: localFilesViewModel,
                ftpViewModel: ftpViewModel
            )
            .tabItem {
                Label("Fichiers", systemImage: "folder.fill")
            }
            .tag(OUTTab.files)
        }
        .onAppear {
            localNetworkManager.requestPermissionIfNeeded()
        }
    }
}
