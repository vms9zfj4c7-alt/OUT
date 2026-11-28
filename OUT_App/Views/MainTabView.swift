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
                onOpenTab: switchTab(to:)
            )
            .modifier(
                OUTBottomDockModifier(
                    tab: .tools,
                    ftpViewModel: ftpViewModel,
                    localFilesViewModel: localFilesViewModel,
                    onOpenTab: switchTab(to:)
                )
            )
            .tabItem {
                Label("Outils", systemImage: "square.grid.2x2.fill")
            }
            .tag(OUTTab.tools)

            FTPView(
                viewModel: ftpViewModel,
                localNetworkManager: localNetworkManager,
                localFilesService: localFilesViewModel.service
            )
            .modifier(
                OUTBottomDockModifier(
                    tab: .ftp,
                    ftpViewModel: ftpViewModel,
                    localFilesViewModel: localFilesViewModel,
                    onOpenTab: switchTab(to:)
                )
            )
            .tabItem {
                Label("FTP", systemImage: "arrow.up.arrow.down.circle.fill")
            }
            .tag(OUTTab.ftp)

            LocalFilesView(
                viewModel: localFilesViewModel,
                ftpViewModel: ftpViewModel
            )
            .modifier(
                OUTBottomDockModifier(
                    tab: .files,
                    ftpViewModel: ftpViewModel,
                    localFilesViewModel: localFilesViewModel,
                    onOpenTab: switchTab(to:)
                )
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

    private func switchTab(to target: OUTTab) {
        withAnimation(AppleMotion.fluidSpring) {
            selectedTabRaw = target.rawValue
        }
    }
}

/// Superpose de manière fluide le dock flottant (transferts, toasts, actions de sélection) au-dessus de la TabBar.
private struct OUTBottomDockModifier: ViewModifier {
    let tab: OUTTab
    @ObservedObject var ftpViewModel: FTPViewModel
    @ObservedObject var localFilesViewModel: LocalFilesViewModel
    let onOpenTab: (OUTTab) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let localNotice = (tab == .files) ? localFilesViewModel.statusNotice : nil
        let ftpNotice = (localNotice == nil) ? ftpViewModel.statusNotice : nil
        let showSelectionBar = (tab == .ftp && ftpViewModel.isSelectionMode)
        let hasNotice = (localNotice != nil || ftpNotice != nil)
        let hasAny = (ftpViewModel.hasActiveTransfer || hasNotice || showSelectionBar)

        content
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    if let localNotice {
                        OUTNoticeToast(message: localNotice) {
                            localFilesViewModel.statusNotice = nil
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if let ftpNotice {
                        ftpToastView(message: ftpNotice)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if ftpViewModel.hasActiveTransfer {
                        FTPTransferFloatingCard(
                            transferState: ftpViewModel.transferState,
                            onTapBody: tab == .ftp ? nil : { onOpenTab(.ftp) },
                            onCancel: { ftpViewModel.cancelActiveTransfer() }
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if showSelectionBar {
                        floatingSelectionActionPill
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, hasAny ? 8 : 0)
                .animation(
                    AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion),
                    value: "\(ftpViewModel.hasActiveTransfer)|\(hasNotice)|\(showSelectionBar)"
                )
                .ignoresSafeArea(.keyboard, edges: .bottom)
            }
    }

    private func ftpToastView(message: String) -> some View {
        var actions: [OUTNoticeAction] = []
        if let downloaded = ftpViewModel.lastDownloadedFile, message.hasPrefix("Récupéré") {
            actions.append(OUTNoticeAction(title: "Aperçu") {
                if tab != .ftp {
                    onOpenTab(.ftp)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        ftpViewModel.previewItem = downloaded
                    }
                } else {
                    ftpViewModel.previewItem = downloaded
                }
            })
            if tab != .files {
                actions.append(OUTNoticeAction(title: "Fichiers") {
                    ftpViewModel.statusNotice = nil
                    onOpenTab(.files)
                })
            }
        }
        return OUTNoticeToast(message: message, actions: actions) {
            ftpViewModel.statusNotice = nil
        }
    }

    private var floatingSelectionActionPill: some View {
        HStack(spacing: 12) {
            Text(
                ftpViewModel.selectedItemIDs.isEmpty
                    ? "Sélectionnez des fichiers"
                    : "\(ftpViewModel.selectedItemIDs.count) sélectionné(s)"
            )
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.primary)
            .lineLimit(1)

            Spacer(minLength: 6)

            Button(role: .destructive) {
                AppHaptics.warning()
                ftpViewModel.pendingDeletionItems = ftpViewModel.selectedItems
            } label: {
                Label("Supprimer", systemImage: "trash")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        Capsule()
                            .fill((ftpViewModel.selectedItemIDs.isEmpty || ftpViewModel.isDeletingRemote) ? Color(.tertiarySystemFill) : Color.red)
                    )
                    .foregroundStyle((ftpViewModel.selectedItemIDs.isEmpty || ftpViewModel.isDeletingRemote) ? Color.secondary : Color.white)
            }
            .buttonStyle(.plain)
            .disabled(ftpViewModel.selectedItemIDs.isEmpty || ftpViewModel.isDeletingRemote)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .outGlassFloatingSurface(cornerRadius: 18)
    }
}
