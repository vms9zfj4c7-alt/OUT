import SwiftUI

/// Navigation principale par onglets de l'application OUT.
struct MainTabView: View {
    @ObservedObject var ftpViewModel: FTPViewModel
    @ObservedObject var localFilesViewModel: LocalFilesViewModel
    @State private var selectedTab: OUTTab = .tools

    var body: some View {
        TabView(selection: $selectedTab) {
            OutilsHomeView(
                ftpViewModel: ftpViewModel,
                localFilesViewModel: localFilesViewModel,
                onOpenTab: { target in
                    withAnimation(AppleMotion.fluidSpring) {
                        selectedTab = target
                    }
                }
            )
            .tabItem {
                Label("Outils", systemImage: "square.grid.2x2.fill")
            }
            .tag(OUTTab.tools)

            FTPView(
                viewModel: ftpViewModel,
                localFilesService: localFilesViewModel.service,
                onOpenLocalFiles: {
                    withAnimation(AppleMotion.fluidSpring) {
                        selectedTab = .files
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
    }
}
