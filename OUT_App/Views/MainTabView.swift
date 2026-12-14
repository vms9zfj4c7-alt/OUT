import SwiftUI

/// Navigation principale par onglets de l'application OUT (mémorise le dernier onglet ouvert).
struct MainTabView: View {
    @ObservedObject var ftpViewModel: FTPViewModel
    @ObservedObject var localFilesViewModel: LocalFilesViewModel
    @ObservedObject var localNetworkManager: LocalNetworkManager
    @ObservedObject var widgetCenterStore: OUTWidgetCenterStore
    @ObservedObject var calendarViewModel: CalendarViewModel
    @ObservedObject var cantineViewModel: CantineViewModel
    @ObservedObject var torrentViewModel: TorrentViewModel
    @ObservedObject var salonViewModel: SalonViewModel
    @AppStorage("out_selected_tab_v2") private var selectedTabRaw: Int = OUTTab.tools.rawValue
    @FocusState private var isSearchFocused: Bool
    @State private var openSalonRequested = false

    private var selectedTabBinding: Binding<OUTTab> {
        Binding(
            get: { OUTTab(rawValue: selectedTabRaw) ?? .tools },
            set: { selectedTabRaw = $0.rawValue }
        )
    }

    var body: some View {
        TabView(selection: selectedTabBinding) {
            OutilsHomeView(
                ftpViewModel: ftpViewModel,
                localFilesViewModel: localFilesViewModel,
                localNetworkManager: localNetworkManager,
                widgetCenterStore: widgetCenterStore,
                calendarViewModel: calendarViewModel,
                cantineViewModel: cantineViewModel,
                torrentViewModel: torrentViewModel,
                salonViewModel: salonViewModel,
                openSalonRequested: $openSalonRequested,
                onOpenTab: switchTab(to:)
            )
            .modifier(
                OUTBottomDockModifier(
                    tab: .tools,
                    ftpViewModel: ftpViewModel,
                    localFilesViewModel: localFilesViewModel,
                    isSearchFocused: $isSearchFocused,
                    onOpenTab: switchTab(to:)
                )
            )
            .tabItem {
                Label("Accueil", systemImage: "house.fill")
            }
            .tag(OUTTab.tools)

            NavigationStack {
                CalendarToolView(viewModel: calendarViewModel, isRootTab: true)
            }
            .modifier(
                OUTBottomDockModifier(
                    tab: .calendar,
                    ftpViewModel: ftpViewModel,
                    localFilesViewModel: localFilesViewModel,
                    isSearchFocused: $isSearchFocused,
                    onOpenTab: switchTab(to:)
                )
            )
            .tabItem {
                Label("Agenda", systemImage: "calendar")
            }
            .tag(OUTTab.calendar)

            NavigationStack {
                TorrentToolView(viewModel: torrentViewModel)
            }
            .modifier(
                OUTBottomDockModifier(
                    tab: .media,
                    ftpViewModel: ftpViewModel,
                    localFilesViewModel: localFilesViewModel,
                    isSearchFocused: $isSearchFocused,
                    onOpenTab: switchTab(to:)
                )
            )
            .tabItem {
                Label("Médias", systemImage: "play.rectangle.on.rectangle.fill")
            }
            .tag(OUTTab.media)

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
                    isSearchFocused: $isSearchFocused,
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
                    isSearchFocused: $isSearchFocused,
                    onOpenTab: switchTab(to:)
                )
            )
            .tabItem {
                Label("Fichiers", systemImage: "folder.fill")
            }
            .tag(OUTTab.files)
        }
        .onChange(of: selectedTabRaw) { _ in
            isSearchFocused = false
        }
        .onOpenURL { url in
            let scheme = url.scheme?.lowercased()
            if scheme == "magnet" {
                switchTab(to: .media)
                Task { await torrentViewModel.loadFromUserInput(url.absoluteString) }
                return
            }
            if url.isFileURL && ["torrent", "txt", "json", "m3u", "dat"].contains(url.pathExtension.lowercased()) {
                switchTab(to: .media)
                Task { await torrentViewModel.importFile(at: url) }
                return
            }
            guard scheme == "out" else { return }
            switch url.host?.lowercased() {
            case "ftp":
                switchTab(to: .ftp)
            case "files":
                switchTab(to: .files)
            case "tools":
                switchTab(to: .tools)
            case "calendar":
                switchTab(to: .calendar)
            case "torrent":
                switchTab(to: .media)
            case "salon":
                switchTab(to: .tools)
                openSalonRequested = true
                if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                   let code = comps.queryItems?.first(where: { $0.name == "code" })?.value {
                    Task { await salonViewModel.joinRoom(rawCode: code) }
                }
            default:
                break
            }
        }
        .onAppear {
            localNetworkManager.requestPermissionIfNeeded()
        }
    }

    private func switchTab(to target: OUTTab) {
        guard selectedTab != target else { return }
        AppHaptics.selection()
        isSearchFocused = false
        withAnimation(AppleMotion.fluidSpring) {
            selectedTabRaw = target.rawValue
        }
    }

    private var selectedTab: OUTTab {
        OUTTab(rawValue: selectedTabRaw) ?? .tools
    }
}

/// Superpose de manière fluide le dock flottant (recherche, transferts, toasts, actions de sélection) au-dessus de la TabBar ou du clavier.
private struct OUTBottomDockModifier: ViewModifier {
    let tab: OUTTab
    @ObservedObject var ftpViewModel: FTPViewModel
    @ObservedObject var localFilesViewModel: LocalFilesViewModel
    @FocusState.Binding var isSearchFocused: Bool
    let onOpenTab: (OUTTab) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let localNotice = (tab == .files) ? localFilesViewModel.statusNotice : nil
        let ftpNotice = (localNotice == nil) ? ftpViewModel.statusNotice : nil
        let showSelectionBar = (tab == .ftp && ftpViewModel.isSelectionMode)
        let showFTPSearch = (tab == .ftp && ftpViewModel.isConnected && !ftpViewModel.isSelectionMode && ftpViewModel.isSearchPresented)
        let showLocalSearch = (tab == .files && localFilesViewModel.isSearchPresented)
        let showSearchBar = showFTPSearch || showLocalSearch
        let suppressSecondaryForKeyboard = showSearchBar && isSearchFocused
        let hasNotice = !suppressSecondaryForKeyboard && (localNotice != nil || ftpNotice != nil)
        let showTransferCard = !suppressSecondaryForKeyboard && ftpViewModel.hasActiveTransfer
        let hasAny = (showSearchBar || showTransferCard || hasNotice || showSelectionBar)

        content
            .overlay(alignment: .bottom) {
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
                            onTapBody: tab == .ftp ? nil : { onOpenTab(.ftp) },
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
                .ignoresSafeArea(showSearchBar ? [] : .keyboard, edges: .bottom)
            }
            .onChange(of: ftpViewModel.searchFocusTrigger) { _ in
                guard tab == .ftp, ftpViewModel.isSearchPresented else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    isSearchFocused = true
                }
            }
            .onChange(of: localFilesViewModel.searchFocusTrigger) { _ in
                guard tab == .files, localFilesViewModel.isSearchPresented else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    isSearchFocused = true
                }
            }
            .onChange(of: ftpViewModel.isSearchPresented) { isPresented in
                if tab == .ftp && !isPresented {
                    isSearchFocused = false
                }
            }
            .onChange(of: localFilesViewModel.isSearchPresented) { isPresented in
                if tab == .files && !isPresented {
                    isSearchFocused = false
                }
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
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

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
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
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
