import SwiftUI

/// Navigation principale par onglets de l'application OUT avec transition fluide entre pages et dock flottant partagé.
struct MainTabView: View {
    @ObservedObject var ftpViewModel: FTPViewModel
    @ObservedObject var localFilesViewModel: LocalFilesViewModel
    @ObservedObject var localNetworkManager: LocalNetworkManager
    @AppStorage("out_selected_tab_v1") private var selectedTabRaw: Int = OUTTab.ftp.rawValue
    @FocusState private var isSearchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selectedTab: OUTTab {
        OUTTab(rawValue: selectedTabRaw) ?? .ftp
    }

    private var dockAnimation: Animation {
        AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion)
    }

    var body: some View {
        let activeTab = selectedTab
        let showFTPSearch = (activeTab == .ftp && ftpViewModel.isConnected && !ftpViewModel.isSelectionMode && ftpViewModel.isSearchPresented)
        let showLocalSearch = (activeTab == .files && localFilesViewModel.isSearchPresented)
        let showSearchBar = showFTPSearch || showLocalSearch

        VStack(spacing: 0) {
            ZStack {
                OutilsHomeView(
                    ftpViewModel: ftpViewModel,
                    localFilesViewModel: localFilesViewModel,
                    localNetworkManager: localNetworkManager,
                    onOpenTab: switchTab(to:)
                )
                .opacity(activeTab == .tools ? 1 : 0)
                .scaleEffect(reduceMotion ? 1 : (activeTab == .tools ? 1 : 0.985))
                .zIndex(activeTab == .tools ? 1 : 0)
                .allowsHitTesting(activeTab == .tools)
                .accessibilityHidden(activeTab != .tools)

                FTPView(
                    viewModel: ftpViewModel,
                    localNetworkManager: localNetworkManager,
                    localFilesService: localFilesViewModel.service
                )
                .opacity(activeTab == .ftp ? 1 : 0)
                .scaleEffect(reduceMotion ? 1 : (activeTab == .ftp ? 1 : 0.985))
                .zIndex(activeTab == .ftp ? 1 : 0)
                .allowsHitTesting(activeTab == .ftp)
                .accessibilityHidden(activeTab != .ftp)

                LocalFilesView(
                    viewModel: localFilesViewModel,
                    ftpViewModel: ftpViewModel
                )
                .opacity(activeTab == .files ? 1 : 0)
                .scaleEffect(reduceMotion ? 1 : (activeTab == .files ? 1 : 0.985))
                .zIndex(activeTab == .files ? 1 : 0)
                .allowsHitTesting(activeTab == .files)
                .accessibilityHidden(activeTab != .files)
            }
            .animation(dockAnimation, value: selectedTabRaw)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                OUTSharedBottomDock(
                    activeTab: activeTab,
                    ftpViewModel: ftpViewModel,
                    localFilesViewModel: localFilesViewModel,
                    isSearchFocused: $isSearchFocused,
                    onOpenTab: switchTab(to:)
                )
            }

            if !(showSearchBar && isSearchFocused) {
                OUTSmoothTabBar(
                    selectedTab: activeTab,
                    onSelect: switchTab(to:)
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(dockAnimation, value: showSearchBar && isSearchFocused)
        .onChange(of: selectedTabRaw) { _ in
            isSearchFocused = false
        }
        .onAppear {
            localNetworkManager.requestPermissionIfNeeded()
        }
    }

    private func switchTab(to target: OUTTab) {
        guard selectedTab != target else { return }
        AppHaptics.selection()
        isSearchFocused = false
        withAnimation(dockAnimation) {
            selectedTabRaw = target.rawValue
        }
    }
}

/// Barre d'onglets translucide style Apple iOS permettant un fondu fluide entre les pages.
private struct OUTSmoothTabBar: View {
    let selectedTab: OUTTab
    let onSelect: (OUTTab) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.45)

            HStack(spacing: 0) {
                tabButton(
                    tab: .tools,
                    title: "Outils",
                    symbol: "square.grid.2x2.fill"
                )
                tabButton(
                    tab: .ftp,
                    title: "FTP",
                    symbol: "arrow.up.arrow.down.circle.fill"
                )
                tabButton(
                    tab: .files,
                    title: "Fichiers",
                    symbol: "folder.fill"
                )
            }
            .padding(.top, 7)
            .padding(.bottom, 4)
        }
        .background(.ultraThinMaterial, ignoresSafeAreaEdges: .bottom)
    }

    private func tabButton(tab: OUTTab, title: String, symbol: String) -> some View {
        let isSelected = (selectedTab == tab)
        return Button {
            onSelect(tab)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: isSelected ? .semibold : .regular))
                    .scaleEffect(isSelected ? 1.06 : 1.0)
                Text(title)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
            }
            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .animation(AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion), value: isSelected)
        }
        .buttonStyle(.plain)
    }
}

/// Dock flottant partagé au-dessus de la barre d'onglets (évite toute coupure lors des changements d'onglet).
private struct OUTSharedBottomDock: View {
    let activeTab: OUTTab
    @ObservedObject var ftpViewModel: FTPViewModel
    @ObservedObject var localFilesViewModel: LocalFilesViewModel
    @FocusState.Binding var isSearchFocused: Bool
    let onOpenTab: (OUTTab) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let localNotice = (activeTab == .files) ? localFilesViewModel.statusNotice : nil
        let ftpNotice = (localNotice == nil) ? ftpViewModel.statusNotice : nil
        let showSelectionBar = (activeTab == .ftp && ftpViewModel.isSelectionMode)
        let showFTPSearch = (activeTab == .ftp && ftpViewModel.isConnected && !ftpViewModel.isSelectionMode && ftpViewModel.isSearchPresented)
        let showLocalSearch = (activeTab == .files && localFilesViewModel.isSearchPresented)
        let showSearchBar = showFTPSearch || showLocalSearch
        let suppressSecondaryForKeyboard = showSearchBar && isSearchFocused
        let hasNotice = !suppressSecondaryForKeyboard && (localNotice != nil || ftpNotice != nil)
        let showTransferCard = !suppressSecondaryForKeyboard && ftpViewModel.hasActiveTransfer
        let hasAny = (showSearchBar || showTransferCard || hasNotice || showSelectionBar)

        VStack(spacing: 8) {
            if !suppressSecondaryForKeyboard {
                if let localNotice {
                    OUTNoticeToast(message: localNotice) {
                        localFilesViewModel.statusNotice = nil
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let ftpNotice {
                    ftpToastView(message: ftpNotice)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            if showTransferCard {
                FTPTransferFloatingCard(
                    transferState: ftpViewModel.transferState,
                    onTapBody: activeTab == .ftp ? nil : { onOpenTab(.ftp) },
                    onCancel: { ftpViewModel.cancelActiveTransfer() }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if showSelectionBar {
                floatingSelectionActionPill
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if showFTPSearch {
                OUTFloatingSearchPill(
                    text: $ftpViewModel.searchText,
                    prompt: "Rechercher sur FTP...",
                    isFocused: $isSearchFocused,
                    onClose: {
                        isSearchFocused = false
                        ftpViewModel.closeSearch()
                    }
                ) {
                    Picker("Portée de recherche", selection: $ftpViewModel.searchScope) {
                        ForEach(FTPSearchScope.allCases) { scope in
                            Text(scope.title).tag(scope)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if showLocalSearch {
                OUTFloatingSearchPill(
                    text: $localFilesViewModel.searchText,
                    prompt: "Rechercher un fichier...",
                    isFocused: $isSearchFocused,
                    onClose: {
                        isSearchFocused = false
                        localFilesViewModel.closeSearch()
                    }
                ) {
                    EmptyView()
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, hasAny ? 8 : 0)
        .animation(
            AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion),
            value: "\(showTransferCard)|\(hasNotice)|\(showSelectionBar)|\(showSearchBar)"
        )
        .onChange(of: ftpViewModel.searchFocusTrigger) { _ in
            guard activeTab == .ftp, ftpViewModel.isSearchPresented else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                isSearchFocused = true
            }
        }
        .onChange(of: localFilesViewModel.searchFocusTrigger) { _ in
            guard activeTab == .files, localFilesViewModel.isSearchPresented else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                isSearchFocused = true
            }
        }
        .onChange(of: ftpViewModel.isSearchPresented) { isPresented in
            if activeTab == .ftp && !isPresented {
                isSearchFocused = false
            }
        }
        .onChange(of: localFilesViewModel.isSearchPresented) { isPresented in
            if activeTab == .files && !isPresented {
                isSearchFocused = false
            }
        }
    }

    private func ftpToastView(message: String) -> some View {
        var actions: [OUTNoticeAction] = []
        if let downloaded = ftpViewModel.lastDownloadedFile, message.hasPrefix("Récupéré") {
            actions.append(OUTNoticeAction(title: "Aperçu") {
                if activeTab != .ftp {
                    onOpenTab(.ftp)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        ftpViewModel.previewItem = downloaded
                    }
                } else {
                    ftpViewModel.previewItem = downloaded
                }
            })
            if activeTab != .files {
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

/// Barre de recherche flottante verre dépoli (positionnée au-dessus du clavier lors de la saisie).
private struct OUTFloatingSearchPill<ScopeContent: View>: View {
    @Binding var text: String
    let prompt: String
    @FocusState.Binding var isFocused: Bool
    let onClose: () -> Void
    @ViewBuilder let scopeContent: () -> ScopeContent

    var body: some View {
        VStack(spacing: 8) {
            scopeContent()

            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.accentColor)

                    TextField(prompt, text: $text)
                        .font(.subheadline)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .focused($isFocused)
                        .onSubmit {
                            isFocused = false
                        }

                    if !text.isEmpty {
                        Button {
                            AppHaptics.selection()
                            text = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Effacer le texte")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(Color(.tertiarySystemFill))
                )

                Button {
                    AppHaptics.light()
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 34)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Fermer la recherche")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .outGlassFloatingSurface(cornerRadius: 22, tint: Color.accentColor)
    }
}
