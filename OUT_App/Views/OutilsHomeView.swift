import SwiftUI

/// Écran d'accueil de OUT : résumé du jour, accès logique par catégories et état en direct.
struct OutilsHomeView: View {
    @ObservedObject var ftpViewModel: FTPViewModel
    @ObservedObject var localFilesViewModel: LocalFilesViewModel
    @ObservedObject var localNetworkManager: LocalNetworkManager
    @ObservedObject var widgetCenterStore: OUTWidgetCenterStore
    @ObservedObject var calendarViewModel: CalendarViewModel
    @ObservedObject var cantineViewModel: CantineViewModel
    @ObservedObject var torrentViewModel: TorrentViewModel
    @ObservedObject var salonViewModel: SalonViewModel
    @Binding var openSalonRequested: Bool
    let onOpenTab: (OUTTab) -> Void

    @AppStorage("out_home_widgets_expanded_v1") private var showWidgetsSection = false
    @State private var isShowingWidgetCustomizer = false
    @State private var isShowingCantineTool = false
    @State private var isShowingSalonTool = false
    @State private var showFeatureNotes: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasActiveStatusItems: Bool {
        salonViewModel.activeRoom != nil
            || torrentViewModel.activeDownloadCount > 0
            || ftpViewModel.isConnected
            || localNetworkManager.authState != .granted
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Aujourd'hui") {
                    todaySummaryCards
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }

                if hasActiveStatusItems {
                    Section("En cours") {
                        activeStatusRows
                    }
                }

                ForEach(OUTToolCategory.allCases) { category in
                    Section(category.rawValue) {
                        ForEach(ToolRegistry.tools(in: category)) { tool in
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
                }

                if showWidgetsSection {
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
                            onOpenCalendar: { onOpenTab(.calendar) },
                            onOpenCantine: { isShowingCantineTool = true },
                            onOpenTorrent: { onOpenTab(.media) },
                            onOpenCustomizer: { isShowingWidgetCustomizer = true }
                        )
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    } header: {
                        HStack {
                            Text("Aperçu en direct")
                            Spacer()
                            Button("Masquer") {
                                AppHaptics.selection()
                                withAnimation(AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion)) {
                                    showWidgetsSection = false
                                }
                            }
                            .font(.caption.weight(.medium))
                            .textCase(nil)
                            .buttonStyle(.borderless)
                            .tint(widgetCenterStore.customization.effectivePrimaryColor)
                        }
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
                            withAnimation(AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion)) {
                                showWidgetsSection.toggle()
                            }
                        } label: {
                            Label(
                                showWidgetsSection ? "Masquer les widgets" : "Afficher les widgets",
                                systemImage: showWidgetsSection ? "rectangle.compress.vertical" : "rectangle.grid.1x2"
                            )
                        }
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
            .sheet(isPresented: $isShowingWidgetCustomizer) {
                OUTWidgetCustomizerView(widgetStore: widgetCenterStore)
            }
            .sheet(isPresented: $showFeatureNotes) {
                OUTFeatureNotesView()
            }
            .navigationDestination(isPresented: $isShowingCantineTool) {
                CantineToolView(viewModel: cantineViewModel)
            }
            .navigationDestination(isPresented: $isShowingSalonTool) {
                SalonToolView(viewModel: salonViewModel)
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

    private var todaySummaryCards: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                AppHaptics.selection()
                onOpenTab(.calendar)
            } label: {
                let nextEvent = calendarViewModel.nextEventsForWidget.first
                let title = nextEvent?.title ?? (calendarViewModel.services.isEmpty ? "Connecter Pronote" : calendarViewModel.selectedDayInsight.liveStatusHeadline)
                let detail: String = {
                    if let ev = nextEvent {
                        if let loc = ev.location, !loc.isEmpty {
                            return "\(ev.formattedTimeRange) · \(loc)"
                        }
                        return ev.formattedTimeRange
                    }
                    if calendarViewModel.services.isEmpty && !calendarViewModel.phoneAuthStatus.canReadEvents {
                        return "Toucher pour configurer"
                    }
                    return calendarViewModel.selectedDayInsight.firstActiveCourseText ?? "Aucun cours prévu"
                }()

                homeSummaryCard(
                    symbol: "calendar",
                    label: "Agenda",
                    tint: .red,
                    headline: title,
                    footnote: detail
                )
            }
            .buttonStyle(.plain)

            Button {
                AppHaptics.selection()
                isShowingCantineTool = true
            } label: {
                let todayPlat = cantineViewModel.todayMenu?.mainCourse
                let headline = todayPlat ?? (cantineViewModel.hasSchoolSelected ? cantineViewModel.effectiveSchoolDisplayName : "Voir les menus")
                let footnote: String = {
                    if let starter = cantineViewModel.todayMenu?.starter, !starter.isEmpty {
                        return starter
                    }
                    if let dessert = cantineViewModel.todayMenu?.dessert, !dessert.isEmpty {
                        return dessert
                    }
                    if cantineViewModel.hasSchoolSelected {
                        return todayPlat == nil ? "Actualiser pour charger" : cantineViewModel.effectiveSchoolDisplayName
                    }
                    return "Choisir un lycée"
                }()

                homeSummaryCard(
                    symbol: "fork.knife",
                    label: "Cantine",
                    tint: .orange,
                    headline: headline,
                    footnote: footnote
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func homeSummaryCard(
        symbol: String,
        label: String,
        tint: Color,
        headline: String,
        footnote: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(tint)
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                Spacer(minLength: 2)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }

            Text(headline)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            Spacer(minLength: 2)

            Text(footnote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(13)
        .frame(maxWidth: .infinity, minHeight: 108, alignment: .topLeading)
        .appleGroupedCard(cornerRadius: 16)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var activeStatusRows: some View {
        if let room = salonViewModel.activeRoom {
            Button {
                AppHaptics.selection()
                isShowingSalonTool = true
            } label: {
                HStack(spacing: 12) {
                    LivePulseBeacon(color: .mint, isPulsing: true, dotSize: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(room.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(salonViewModel.isHost ? "Salon actif (hôte)" : "Salon connecté")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Text(room.code)
                        .font(.system(.caption, design: .monospaced).weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.mint.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .foregroundStyle(.mint)
                        .fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }

        if torrentViewModel.activeDownloadCount > 0 {
            Button {
                AppHaptics.selection()
                onOpenTab(.media)
            } label: {
                HStack(spacing: 12) {
                    LivePulseBeacon(color: .purple, isPulsing: true, dotSize: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Téléchargements médias")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("\(torrentViewModel.activeDownloadCount) fichier(s) en cours")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }

        if ftpViewModel.isConnected {
            Button {
                AppHaptics.selection()
                onOpenTab(.ftp)
            } label: {
                HStack(spacing: 12) {
                    LivePulseBeacon(color: .green, isPulsing: ftpViewModel.connectionState.isBusy, dotSize: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("FTP : \(ftpViewModel.connectionState.statusText)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(ftpViewModel.currentPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text("Ouvrir")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.blue)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }

        if localNetworkManager.authState != .granted {
            HStack(spacing: 12) {
                LivePulseBeacon(
                    color: localNetworkManager.authState == .denied ? .red : .orange,
                    isPulsing: localNetworkManager.authState == .checking,
                    dotSize: 9
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(localNetworkManager.snapshot.statusSummary)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(networkSubtitleText)
                        .font(.caption)
                        .foregroundStyle(localNetworkManager.authState == .denied ? .red : .secondary)
                        .lineLimit(2)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                if localNetworkManager.authState == .denied {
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
            .padding(.vertical, 2)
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
