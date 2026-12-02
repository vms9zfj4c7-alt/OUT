import SwiftUI

/// Écran d'accueil de OUT : accès direct aux outils et diagnostic Wi-Fi en temps réel.
struct OutilsHomeView: View {
    @ObservedObject var ftpViewModel: FTPViewModel
    @ObservedObject var localFilesViewModel: LocalFilesViewModel
    @ObservedObject var localNetworkManager: LocalNetworkManager
    @ObservedObject var widgetCenterStore: OUTWidgetCenterStore
    @ObservedObject var calendarViewModel: CalendarViewModel
    @ObservedObject var cantineViewModel: CantineViewModel
    @ObservedObject var torrentViewModel: TorrentViewModel
    @ObservedObject var salonViewModel: SalonViewModel
    @Binding var openCalendarRequested: Bool
    @Binding var openTorrentRequested: Bool
    @Binding var openSalonRequested: Bool
    let onOpenTab: (OUTTab) -> Void

    @State private var isShowingWidgetCustomizer = false
    @State private var isShowingCalendarTool = false
    @State private var isShowingCantineTool = false
    @State private var isShowingTorrentTool = false
    @State private var isShowingSalonTool = false
    @State private var showFeatureNotes: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            List {
                if ftpViewModel.isConnected || localNetworkManager.authState != .granted {
                    Section {
                        HStack(spacing: 12) {
                            LivePulseBeacon(
                                color: ftpViewModel.isConnected
                                    ? .green
                                    : (localNetworkManager.authState == .denied ? .red : .orange),
                                isPulsing: ftpViewModel.connectionState.isBusy || localNetworkManager.authState == .checking,
                                dotSize: 9
                            )

                            VStack(alignment: .leading, spacing: 2) {
                                Text(ftpViewModel.isConnected ? "FTP : \(ftpViewModel.connectionState.statusText)" : localNetworkManager.snapshot.statusSummary)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text(networkSubtitleText)
                                    .font(.caption)
                                    .foregroundStyle(localNetworkManager.authState == .denied ? .red : .secondary)
                                    .lineLimit(2)
                            }
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                            if ftpViewModel.isConnected {
                                Button("Ouvrir") {
                                    AppHaptics.selection()
                                    onOpenTab(.ftp)
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .fixedSize()
                            } else if localNetworkManager.authState == .denied {
                                Button("Réglages") {
                                    AppHaptics.selection()
                                    localNetworkManager.openAppSettings()
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.borderedProminent)
                                .tint(.red)
                                .controlSize(.small)
                                .fixedSize()
                            } else {
                                Button("Autoriser") {
                                    AppHaptics.selection()
                                    localNetworkManager.requestPermissionIfNeeded(force: true)
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .fixedSize()
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("Outils") {
                    ForEach(ToolRegistry.allTools) { tool in
                        if let targetTab = tool.targetTab {
                            Button {
                                AppHaptics.medium()
                                onOpenTab(targetTab)
                            } label: {
                                ToolRowContent(
                                    tool: tool,
                                    statusText: statusBadge(for: tool.id)
                                )
                            }
                            .buttonStyle(.plain)
                        } else {
                            NavigationLink {
                                destinationView(for: tool.id)
                            } label: {
                                ToolRowContent(
                                    tool: tool,
                                    statusText: statusBadge(for: tool.id)
                                )
                            }
                        }
                    }
                }

                Section {
                    OUTActivityWidgetsSection(
                        widgetStore: widgetCenterStore,
                        ftpViewModel: ftpViewModel,
                        transferState: ftpViewModel.transferState,
                        localFilesService: localFilesViewModel.service,
                        localNetworkManager: localNetworkManager,
                        calendarViewModel: calendarViewModel,
                        cantineViewModel: cantineViewModel,
                        torrentViewModel: torrentViewModel,
                        onOpenFTP: { onOpenTab(.ftp) },
                        onOpenLocalFiles: { onOpenTab(.files) },
                        onOpenCalendar: { isShowingCalendarTool = true },
                        onOpenCantine: { isShowingCantineTool = true },
                        onOpenTorrent: { isShowingTorrentTool = true },
                        onOpenCustomizer: { isShowingWidgetCustomizer = true }
                    )
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .sheet(isPresented: $isShowingWidgetCustomizer) {
                        OUTWidgetCustomizerView(widgetStore: widgetCenterStore)
                    }
                } header: {
                    HStack {
                        Text("Aperçu en direct")
                        Spacer()
                        Button("Éditeur") {
                            AppHaptics.selection()
                            isShowingWidgetCustomizer = true
                        }
                        .font(.caption.weight(.medium))
                        .textCase(nil)
                        .buttonStyle(.borderless)
                        .tint(widgetCenterStore.customization.effectivePrimaryColor)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("OUT")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                let bottomClearance: CGFloat = (ftpViewModel.hasActiveTransfer ? 84 : 0) + (ftpViewModel.statusNotice != nil ? 58 : 0)
                if bottomClearance > 0 {
                    Color.clear
                        .frame(height: bottomClearance)
                        .allowsHitTesting(false)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            AppHaptics.selection()
                            isShowingWidgetCustomizer = true
                        } label: {
                            Label("Personnaliser les widgets", systemImage: "slider.horizontal.3")
                        }
                        Button {
                            AppHaptics.light()
                            localNetworkManager.requestPermissionIfNeeded(force: true)
                            localFilesViewModel.refresh()
                            ftpViewModel.refreshLiveActivityStatus()
                        } label: {
                            Label("Actualiser l'état", systemImage: "arrow.clockwise")
                        }
                        if ftpViewModel.liveActivityDiagnostic.isHealthy {
                            Button {
                                AppHaptics.selection()
                                ftpViewModel.testLockScreenLiveActivity()
                            } label: {
                                Label("Tester l'écran verrouillé", systemImage: "iphone.gen3")
                            }
                        } else if ftpViewModel.liveActivityDiagnostic.level == .disabledInSettings {
                            Button {
                                AppHaptics.selection()
                                localNetworkManager.openAppSettings()
                            } label: {
                                Label("Activer Activités en direct", systemImage: "gear")
                            }
                        }
                        Divider()
                        Button {
                            AppHaptics.selection()
                            showFeatureNotes = true
                        } label: {
                            Label("Notes des fonctionnalités", systemImage: "note.text")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Menu OUT")
                }
            }
            .sheet(isPresented: $showFeatureNotes) {
                OUTFeatureNotesView()
            }
            .navigationDestination(isPresented: $isShowingCalendarTool) {
                CalendarToolView(viewModel: calendarViewModel)
            }
            .navigationDestination(isPresented: $isShowingCantineTool) {
                CantineToolView(viewModel: cantineViewModel)
            }
            .navigationDestination(isPresented: $isShowingTorrentTool) {
                TorrentToolView(viewModel: torrentViewModel)
            }
            .navigationDestination(isPresented: $isShowingSalonTool) {
                SalonToolView(viewModel: salonViewModel)
            }
            .onChange(of: openCalendarRequested) { requested in
                guard requested else { return }
                openCalendarRequested = false
                isShowingCalendarTool = true
            }
            .onChange(of: openTorrentRequested) { requested in
                guard requested else { return }
                openTorrentRequested = false
                isShowingTorrentTool = true
            }
            .onChange(of: openSalonRequested) { requested in
                guard requested else { return }
                openSalonRequested = false
                isShowingSalonTool = true
            }
            .onAppear {
                localNetworkManager.refreshSnapshot()
                ftpViewModel.refreshLiveActivityStatus()
                calendarViewModel.refreshOnAppear()
            }
        }
    }

    private var networkSubtitleText: String {
        if ftpViewModel.isConnected {
            return ftpViewModel.currentPath
        }
        switch localNetworkManager.authState {
        case .denied:
            return "Accès Réseau local bloqué : activez-le dans Réglages > OUT."
        case .granted:
            return "Accès Réseau local autorisé"
        case .checking:
            return "Vérification de la permission Wi-Fi..."
        case .unknown:
            return "Touchez Autoriser Wi-Fi pour activer le réseau local."
        }
    }

    @ViewBuilder
    private func destinationView(for id: OUTToolID) -> some View {
        switch id {
        case .calendar:
            CalendarToolView(viewModel: calendarViewModel)
        case .cantine:
            CantineToolView(viewModel: cantineViewModel)
        case .torrentCatalog:
            TorrentToolView(viewModel: torrentViewModel)
        case .salonShare:
            SalonToolView(viewModel: salonViewModel)
        case .networkProbe:
            NetworkProbeView(
                initialHost: ftpViewModel.host,
                initialPort: ftpViewModel.portText
            )
        default:
            EmptyView()
        }
    }

    private func statusBadge(for id: OUTToolID) -> String {
        switch id {
        case .ftpClient:
            return ftpViewModel.isConnected ? "Connecté" : "\(ftpViewModel.savedProfiles.count) favori(s)"
        case .localFiles:
            return "\(localFilesViewModel.service.items.count) fichier(s)"
        case .calendar:
            let todayCount = calendarViewModel.eventsForSelectedDate.count
            if todayCount > 0 {
                return "\(todayCount) aujourd'hui"
            }
            return calendarViewModel.services.isEmpty ? "Services" : "\(calendarViewModel.services.count) service(s)"
        case .cantine:
            if let todayPlat = cantineViewModel.todayMenu?.mainCourse {
                return todayPlat
            }
            if let school = cantineViewModel.selectedSchool {
                return school.city.isEmpty ? school.name : school.city
            }
            return cantineViewModel.hasConfiguredAPIKey ? "Prêt" : "Config IA"
        case .torrentCatalog:
            if torrentViewModel.activeDownloadCount > 0 {
                return "\(torrentViewModel.activeDownloadCount) DL"
            }
            if !torrentViewModel.catalogGroups.isEmpty {
                return "\(torrentViewModel.catalogGroups.count) média(s)"
            }
            return torrentViewModel.hasActiveDebridKey
                ? torrentViewModel.debridConfig.activeProvider.displayName
                : "Débrideur"
        case .salonShare:
            return salonViewModel.statusBadgeSummary()
        case .networkProbe:
            return localNetworkManager.snapshot.wifiIPv4 ?? "Hors Wi-Fi"
        }
    }
}

private struct ToolRowContent: View {
    let tool: OUTToolDescriptor
    let statusText: String

    var body: some View {
        HStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tool.accentColor.opacity(0.14))
                    .frame(width: 40, height: 40)
                Image(systemName: tool.symbolName)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(tool.accentColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(tool.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(tool.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Text(statusText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 120, alignment: .trailing)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}
