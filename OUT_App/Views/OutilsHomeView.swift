import SwiftUI

/// Écran d'accueil de OUT : accès direct aux outils et diagnostic Wi-Fi en temps réel.
struct OutilsHomeView: View {
    @ObservedObject var ftpViewModel: FTPViewModel
    @ObservedObject var localFilesViewModel: LocalFilesViewModel
    @ObservedObject var localNetworkManager: LocalNetworkManager
    @ObservedObject var widgetCenterStore: OUTWidgetCenterStore
    @ObservedObject var calendarViewModel: CalendarViewModel
    @ObservedObject var cantineViewModel: CantineViewModel
    @Binding var openCalendarRequested: Bool
    let onOpenTab: (OUTTab) -> Void

    @State private var isShowingWidgetCustomizer = false
    @State private var isShowingCalendarTool = false
    @State private var showFeatureNotes: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        LivePulseBeacon(
                            color: ftpViewModel.isConnected
                                ? .green
                                : (localNetworkManager.authState == .denied ? .red : (localNetworkManager.snapshot.wifiIPv4 != nil ? .teal : .orange)),
                            isPulsing: ftpViewModel.connectionState.isBusy || localNetworkManager.authState == .checking,
                            dotSize: 9
                        )

                        VStack(alignment: .leading, spacing: 3) {
                            Text(ftpViewModel.isConnected ? "FTP : \(ftpViewModel.connectionState.statusText)" : localNetworkManager.snapshot.statusSummary)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(networkSubtitleText)
                                .font(.caption)
                                .foregroundStyle(localNetworkManager.authState == .denied ? .red : .secondary)
                                .lineLimit(2)
                        }

                        Spacer(minLength: 4)

                        if ftpViewModel.isConnected {
                            Button("Ouvrir") {
                                AppHaptics.selection()
                                onOpenTab(.ftp)
                            }
                            .font(.caption.weight(.bold))
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        } else if localNetworkManager.authState == .denied {
                            Button("Réglages") {
                                AppHaptics.selection()
                                localNetworkManager.openAppSettings()
                            }
                            .font(.caption.weight(.bold))
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .controlSize(.small)
                        } else if localNetworkManager.authState != .granted {
                            Button("Autoriser Wi-Fi") {
                                AppHaptics.selection()
                                localNetworkManager.requestPermissionIfNeeded(force: true)
                            }
                            .font(.caption.weight(.bold))
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 6)
                    .animation(
                        AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion),
                        value: "\(ftpViewModel.isConnected)|\(localNetworkManager.authState)"
                    )

                    liveActivityStatusRow
                } header: {
                    Text("État réseau & écran verrouillé")
                }

                Section {
                    OUTActivityWidgetsSection(
                        widgetStore: widgetCenterStore,
                        ftpViewModel: ftpViewModel,
                        transferState: ftpViewModel.transferState,
                        localFilesService: localFilesViewModel.service,
                        localNetworkManager: localNetworkManager,
                        calendarViewModel: calendarViewModel,
                        onOpenFTP: { onOpenTab(.ftp) },
                        onOpenLocalFiles: { onOpenTab(.files) },
                        onOpenCalendar: { isShowingCalendarTool = true },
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
                        Text("Widgets d'activité")
                        Spacer()
                        Button {
                            AppHaptics.selection()
                            isShowingWidgetCustomizer = true
                        } label: {
                            Label("Personnaliser", systemImage: "slider.horizontal.3")
                                .font(.caption.weight(.semibold))
                                .textCase(nil)
                        }
                        .buttonStyle(.borderless)
                        .tint(widgetCenterStore.customization.accentTheme.primaryColor)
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
                    Button {
                        AppHaptics.selection()
                        showFeatureNotes = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "note.text")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text("Notes des fonctionnalités")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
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
                    HStack(spacing: 14) {
                        Button {
                            AppHaptics.selection()
                            showFeatureNotes = true
                        } label: {
                            Image(systemName: "note.text")
                        }
                        Button {
                            AppHaptics.light()
                            localNetworkManager.requestPermissionIfNeeded(force: true)
                            localFilesViewModel.refresh()
                            ftpViewModel.refreshLiveActivityStatus()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
            }
            .sheet(isPresented: $showFeatureNotes) {
                OUTFeatureNotesView()
            }
            .navigationDestination(isPresented: $isShowingCalendarTool) {
                CalendarToolView(viewModel: calendarViewModel)
            }
            .onChange(of: openCalendarRequested) { requested in
                guard requested else { return }
                openCalendarRequested = false
                isShowingCalendarTool = true
            }
            .onAppear {
                localNetworkManager.refreshSnapshot()
                ftpViewModel.refreshLiveActivityStatus()
                calendarViewModel.refreshOnAppear()
            }
        }
    }

    @ViewBuilder
    private var liveActivityStatusRow: some View {
        let diag = ftpViewModel.liveActivityDiagnostic
        let dotColor: Color = {
            switch diag.level {
            case .active: return .green
            case .ready: return .teal
            case .disabledInSettings: return .orange
            case .extensionMissing, .failed: return .red
            case .unsupportedOS: return .secondary
            }
        }()

        HStack(spacing: 12) {
            LivePulseBeacon(
                color: dotColor,
                isPulsing: diag.level == .active,
                dotSize: 9
            )

            VStack(alignment: .leading, spacing: 3) {
                Text("Écran verrouillé : \(diag.statusTitle)")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(diag.detailMessage)
                    .font(.caption)
                    .foregroundStyle(diag.isHealthy ? Color.secondary : (diag.level == .disabledInSettings ? Color.orange : Color.red))
                    .lineLimit(3)
            }

            Spacer(minLength: 4)

            if diag.level == .disabledInSettings {
                Button("Réglages") {
                    AppHaptics.selection()
                    localNetworkManager.openAppSettings()
                }
                .font(.caption.weight(.bold))
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
            } else if diag.isHealthy {
                Button(diag.level == .active ? "Actif" : "Tester") {
                    AppHaptics.selection()
                    ftpViewModel.testLockScreenLiveActivity()
                }
                .font(.caption.weight(.bold))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(diag.level == .active)
            }
        }
        .padding(.vertical, 6)
        .animation(
            AppleMotion.adaptive(AppleMotion.fluidSpring, reduceMotion: reduceMotion),
            value: diag
        )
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
        case .networkProbe:
            return localNetworkManager.snapshot.wifiIPv4 ?? "Hors Wi-Fi"
        }
    }
}

private struct ToolRowContent: View {
    let tool: OUTToolDescriptor
    let statusText: String

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tool.accentColor.opacity(0.15))
                    .frame(width: 44, height: 44)
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tool.accentColor.opacity(0.24), lineWidth: 0.75)
                    .frame(width: 44, height: 44)
                Image(systemName: tool.symbolName)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(tool.accentColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(tool.title)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    Text(statusText)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(.tertiarySystemFill))
                        .foregroundStyle(.secondary)
                        .clipShape(Capsule())
                }

                Text(tool.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}
