import SwiftUI
import UIKit

/// Conteneur visuel commun aux widgets OUT respectant le thème, les couleurs personnalisées, le style de surface et la densité.
struct OUTWidgetCardContainer<Content: View>: View {
    let primaryColor: Color
    let secondaryColor: Color
    let surfaceStyle: OUTWidgetSurfaceStyle
    let density: OUTWidgetDensity
    @ViewBuilder let content: () -> Content

    init(
        customization: OUTWidgetCustomization,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.primaryColor = customization.effectivePrimaryColor
        self.secondaryColor = customization.effectiveSecondaryColor
        self.surfaceStyle = customization.surfaceStyle
        self.density = customization.density
        self.content = content
    }

    init(
        theme: OUTWidgetAccentTheme,
        surfaceStyle: OUTWidgetSurfaceStyle,
        density: OUTWidgetDensity,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.primaryColor = theme.primaryColor
        self.secondaryColor = theme.secondaryColor
        self.surfaceStyle = surfaceStyle
        self.density = density
        self.content = content
    }

    init(
        primaryColor: Color,
        secondaryColor: Color,
        surfaceStyle: OUTWidgetSurfaceStyle,
        density: OUTWidgetDensity,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.primaryColor = primaryColor
        self.secondaryColor = secondaryColor
        self.surfaceStyle = surfaceStyle
        self.density = density
        self.content = content
    }

    @Environment(\.colorScheme) private var colorScheme

    private var cardPadding: CGFloat {
        switch density {
        case .compact: return 12
        case .standard: return 14
        case .detailed: return 16
        }
    }

    @ViewBuilder
    private var backgroundFill: some View {
        switch surfaceStyle {
        case .frosted:
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    colorScheme == .dark
                        ? Color(uiColor: .secondarySystemGroupedBackground)
                        : Color(uiColor: .systemBackground)
                )
        case .tinted:
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            primaryColor.opacity(colorScheme == .dark ? 0.24 : 0.12),
                            secondaryColor.opacity(colorScheme == .dark ? 0.12 : 0.05)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        case .gradient:
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [primaryColor, secondaryColor],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        case .solid:
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.09, green: 0.10, blue: 0.13))
        case .oledBlack:
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.black)
        }
    }

    private var borderColor: Color {
        switch surfaceStyle {
        case .frosted:
            return Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07)
        case .tinted:
            return primaryColor.opacity(0.32)
        case .gradient:
            return Color.white.opacity(0.22)
        case .solid:
            return primaryColor.opacity(0.45)
        case .oledBlack:
            return Color.white.opacity(0.14)
        }
    }

    var body: some View {
        content()
            .padding(cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(backgroundFill)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .foregroundColor(surfaceStyle.isDarkAppearance ? .white : .primary)
    }
}

/// Section complète des widgets d'activité personnalisés dans le tableau de bord Outils.
struct OUTActivityWidgetsSection: View {
    @ObservedObject var widgetStore: OUTWidgetCenterStore
    @ObservedObject var ftpViewModel: FTPViewModel
    @ObservedObject var transferState: FTPTransferState
    @ObservedObject var localFilesService: LocalFilesService
    @ObservedObject var localNetworkManager: LocalNetworkManager
    @ObservedObject var calendarViewModel: CalendarViewModel
    @ObservedObject var cantineViewModel: CantineViewModel
    @ObservedObject var torrentViewModel: TorrentViewModel
    let onOpenFTP: () -> Void
    let onOpenLocalFiles: () -> Void
    let onOpenCalendar: () -> Void
    let onOpenCantine: () -> Void
    let onOpenTorrent: () -> Void
    let onOpenCustomizer: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var customization: OUTWidgetCustomization {
        widgetStore.customization
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if customization.visibleOrderedKinds.isEmpty {
                emptyWidgetsCard
            } else {
                ForEach(customization.visibleOrderedKinds) { kind in
                    widgetView(for: kind)
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }
            }
        }
        .animation(
            AppleMotion.adaptive(AppleMotion.gentleSpring, reduceMotion: reduceMotion),
            value: customization.visibleOrderedKinds
        )
    }

    @ViewBuilder
    private func widgetView(for kind: OUTActivityWidgetKind) -> some View {
        switch kind {
        case .coursesAndMenu:
            OUTCoursesAndMenuWidgetCard(
                customization: customization,
                calendarViewModel: calendarViewModel,
                cantineViewModel: cantineViewModel,
                onOpenCalendar: onOpenCalendar,
                onOpenCantine: onOpenCantine
            )
        case .cantineMenu:
            OUTCantineWidgetCard(
                customization: customization,
                cantineViewModel: cantineViewModel,
                onOpenCantine: onOpenCantine
            )
        case .calendarUpcoming:
            OUTCalendarWidgetCard(
                customization: customization,
                calendarViewModel: calendarViewModel,
                onOpenCalendar: onOpenCalendar
            )
        case .liveTransfer:
            OUTLiveTransferWidgetCard(
                customization: customization,
                transferState: transferState,
                isFTPConnected: ftpViewModel.isConnected,
                hostLabel: ftpViewModel.explorerHostLabel,
                diagnostic: ftpViewModel.liveActivityDiagnostic,
                onCancelTransfer: { ftpViewModel.cancelActiveTransfer() },
                onTestLockScreen: { ftpViewModel.testLockScreenLiveActivity() },
                onOpenFTP: onOpenFTP
            )
        case .torrentDownloads:
            OUTTorrentWidgetCard(
                customization: customization,
                torrentViewModel: torrentViewModel,
                onOpenTorrent: onOpenTorrent
            )
        case .activityFeed:
            OUTActivityFeedWidgetCard(
                customization: customization,
                activities: widgetStore.recentActivities,
                onClearHistory: {
                    AppHaptics.light()
                    widgetStore.clearHistory()
                }
            )
        case .networkServer:
            OUTNetworkServerWidgetCard(
                customization: customization,
                ftpViewModel: ftpViewModel,
                localNetworkManager: localNetworkManager,
                onOpenFTP: onOpenFTP
            )
        case .localVault:
            OUTLocalVaultWidgetCard(
                customization: customization,
                localFilesService: localFilesService,
                latestFilename: widgetStore.liveSnapshot.latestLocalFilename,
                onOpenLocalFiles: onOpenLocalFiles
            )
        }
    }

    private var emptyWidgetsCard: some View {
        OUTWidgetCardContainer(customization: customization) {
            HStack(spacing: 12) {
                Image(systemName: "square.grid.2x2")
                    .font(.title2)
                    .foregroundColor(customization.effectivePrimaryColor)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Aucun widget affiché")
                        .font(.subheadline.weight(.semibold))
                    Text("Active et réorganise tes widgets de suivi depuis l'éditeur.")
                        .font(.caption)
                        .foregroundColor(customization.prefersLightForeground ? .white.opacity(0.75) : .secondary)
                }

                Spacer(minLength: 4)

                Button("Éditeur") {
                    AppHaptics.selection()
                    onOpenCustomizer()
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(customization.effectivePrimaryColor)
            }
        }
    }
}

/// Widget 1 : Suivi du transfert en direct et test Live Activity.
private struct OUTLiveTransferWidgetCard: View {
    let customization: OUTWidgetCustomization
    @ObservedObject var transferState: FTPTransferState
    let isFTPConnected: Bool
    let hostLabel: String
    let diagnostic: FTPLiveActivityDiagnostic
    let onCancelTransfer: () -> Void
    let onTestLockScreen: () -> Void
    let onOpenFTP: () -> Void

    private var secondaryColor: Color {
        customization.prefersLightForeground ? Color.white.opacity(0.76) : .secondary
    }

    private var theme: OUTWidgetAccentTheme {
        customization.accentTheme
    }

    var body: some View {
        OUTWidgetCardContainer(customization: customization) {
            if let task = transferState.task {
                activeTransferBody(task)
            } else {
                idleTransferBody
            }
        }
    }

    private func activeTransferBody(_ task: FTPTransferTask) -> some View {
        VStack(alignment: .leading, spacing: customization.density == .compact ? 6 : 10) {
            HStack(spacing: 10) {
                Image(systemName: task.direction == .upload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundColor((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))

                VStack(alignment: .leading, spacing: 2) {
                    Text(task.filename)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if customization.showServer {
                        Text(hostLabel)
                            .font(.caption)
                            .foregroundColor(secondaryColor)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                if customization.showQueue, let queue = task.queueSummary, !queue.isEmpty {
                    Text(queue)
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor).opacity(0.18), in: Capsule())
                        .foregroundColor((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))
                }

                if let pct = task.progressPercent {
                    Text("\(pct)%")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundColor((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))
                }
            }

            if let progress = task.progress {
                let clamped = min(max(progress, 0.0), 1.0)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(secondaryColor.opacity(0.20))
                            .frame(height: 6)

                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [(customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor), (customization.surfaceStyle == .gradient ? Color.white.opacity(0.85) : customization.effectiveSecondaryColor)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(8, proxy.size.width * CGFloat(clamped)), height: 6)
                    }
                }
                .frame(height: 6)
            } else {
                ProgressView()
                    .tint((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))
            }

            HStack(spacing: 8) {
                Text(taskBytesText(task))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(secondaryColor)

                Spacer(minLength: 6)

                if customization.showSpeed {
                    let speed = OUTFormatters.formatSpeed(task.bytesPerSecond)
                    if !speed.isEmpty {
                        Text(speed)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundColor((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))
                    }
                }

                if customization.showETA, let eta = task.formattedRemainingTime {
                    Text("• \(eta)")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(secondaryColor)
                }
            }

            if customization.density == .detailed {
                HStack(spacing: 10) {
                    Button {
                        AppHaptics.medium()
                        onCancelTransfer()
                    } label: {
                        Label("Annuler", systemImage: "xmark.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)

                    Spacer()

                    Button {
                        AppHaptics.selection()
                        onOpenFTP()
                    } label: {
                        Label("Voir dans FTP", systemImage: "arrow.right.circle")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .tint((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))
                }
            }
        }
    }

    private var idleTransferBody: some View {
        VStack(alignment: .leading, spacing: customization.density == .compact ? 6 : 9) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.up.arrow.down.circle.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundColor((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Transfert en direct")
                        .font(.subheadline.weight(.semibold))
                    Text(isFTPConnected ? "Prêt sur \(hostLabel)" : "En attente d'un transfert FTP")
                        .font(.caption)
                        .foregroundColor(secondaryColor)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Text(diagnostic.isHealthy ? "Live prêt" : "Limité")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background((diagnostic.isHealthy ? Color.green : Color.orange).opacity(0.18), in: Capsule())
                    .foregroundColor(diagnostic.isHealthy ? .green : .orange)
            }

            if customization.density != .compact {
                HStack(spacing: 8) {
                    Button {
                        AppHaptics.light()
                        onOpenFTP()
                    } label: {
                        Label(isFTPConnected ? "Ouvrir FTP" : "Connecter FTP", systemImage: "server.rack")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))
                    .fixedSize()

                    Spacer()
                }
            }
        }
    }

    private func taskBytesText(_ task: FTPTransferTask) -> String {
        if let total = task.totalBytes, total > 0 {
            return "\(OUTFormatters.formatSize(task.bytesTransferred)) / \(OUTFormatters.formatSize(total))"
        }
        return OUTFormatters.formatSize(task.bytesTransferred)
    }
}

/// Widget 2 : Journal horodaté des activités récentes dans OUT.
private struct OUTActivityFeedWidgetCard: View {
    let customization: OUTWidgetCustomization
    let activities: [OUTActivityEventItem]
    let onClearHistory: () -> Void

    private var secondaryColor: Color {
        customization.prefersLightForeground ? Color.white.opacity(0.76) : .secondary
    }

    private var theme: OUTWidgetAccentTheme {
        customization.accentTheme
    }

    private var visibleCount: Int {
        switch customization.density {
        case .compact: return min(2, customization.maxHistoryCount)
        case .standard, .detailed: return customization.maxHistoryCount
        }
    }

    var body: some View {
        OUTWidgetCardContainer(customization: customization) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))

                    Text("Activités récentes")
                        .font(.subheadline.weight(.semibold))

                    if !activities.isEmpty {
                        Text("\(activities.count)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor).opacity(0.16), in: Capsule())
                            .foregroundColor((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))
                    }

                    Spacer()

                    if !activities.isEmpty && customization.density != .compact {
                        Button("Effacer") {
                            onClearHistory()
                        }
                        .font(.caption.weight(.medium))
                        .buttonStyle(.borderless)
                        .foregroundColor(secondaryColor)
                    }
                }

                let slice = Array(activities.prefix(visibleCount))
                if slice.isEmpty {
                    Text("Les transferts, connexions FTP et ajouts locaux apparaîtront ici.")
                        .font(.caption)
                        .foregroundColor(secondaryColor)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(slice) { event in
                            HStack(alignment: .center, spacing: 8) {
                                Image(systemName: event.symbolName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(colorForStatus(event.status))
                                    .frame(width: 16)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(event.title)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)

                                    if customization.density == .detailed {
                                        let sub = [event.subtitle, event.detail]
                                            .compactMap { $0 }
                                            .filter { !$0.isEmpty }
                                            .joined(separator: " • ")
                                        if !sub.isEmpty {
                                            Text(sub)
                                                .font(.caption2)
                                                .foregroundColor(secondaryColor)
                                                .lineLimit(1)
                                        }
                                    }
                                }

                                Spacer(minLength: 4)

                                Text(Self.shortTimeString(event.timestamp))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(secondaryColor)
                            }
                        }
                    }
                }
            }
        }
    }

    private func colorForStatus(_ status: OUTActivityEventItem.Status) -> Color {
        switch status {
        case .completed: return .green
        case .failed: return .red
        case .cancelled: return .orange
        case .running: return (customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor)
        case .info: return (customization.surfaceStyle == .gradient ? Color.white.opacity(0.85) : customization.effectiveSecondaryColor)
        }
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    private static func shortTimeString(_ date: Date) -> String {
        clockFormatter.string(from: date)
    }
}

/// Widget 3 : État du réseau Wi-Fi et de la session FTP.
private struct OUTNetworkServerWidgetCard: View {
    let customization: OUTWidgetCustomization
    @ObservedObject var ftpViewModel: FTPViewModel
    @ObservedObject var localNetworkManager: LocalNetworkManager
    let onOpenFTP: () -> Void

    private var secondaryColor: Color {
        customization.prefersLightForeground ? Color.white.opacity(0.76) : .secondary
    }

    private var theme: OUTWidgetAccentTheme {
        customization.accentTheme
    }

    var body: some View {
        OUTWidgetCardContainer(customization: customization) {
            HStack(spacing: 12) {
                Image(systemName: ftpViewModel.isConnected ? "externaldrive.connected.to.line.below.fill" : "wifi")
                    .font(.title3.weight(.semibold))
                    .foregroundColor(ftpViewModel.isConnected ? .green : (customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("Réseau & Serveur FTP")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)

                        if localNetworkManager.snapshot.hasActiveVPN {
                            Text("VPN")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.orange.opacity(0.20), in: Capsule())
                                .foregroundColor(.orange)
                        }
                    }

                    let wifiText = localNetworkManager.snapshot.wifiIPv4.map { "Wi-Fi \($0)" } ?? "Wi-Fi hors ligne"
                    if customization.showServer && ftpViewModel.isConnected {
                        Text("\(ftpViewModel.explorerHostLabel) • \(wifiText)")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(secondaryColor)
                            .lineLimit(1)
                    } else {
                        Text(ftpViewModel.isConnected ? "Session FTP active • \(wifiText)" : wifiText)
                            .font(.caption.monospacedDigit())
                            .foregroundColor(secondaryColor)
                            .lineLimit(1)
                    }

                    if customization.density == .detailed {
                        Text(permissionLabel)
                            .font(.caption2)
                            .foregroundColor(secondaryColor)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    AppHaptics.selection()
                    onOpenFTP()
                } label: {
                    Text(ftpViewModel.isConnected ? "Explorateur" : "Ouvrir")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))
            }
        }
    }

    private var permissionLabel: String {
        switch localNetworkManager.authState {
        case .granted: return "Permission réseau local : accordée"
        case .denied: return "Permission réseau local : refusée"
        case .checking: return "Vérification du réseau local..."
        case .unknown: return "Découverte réseau prête"
        }
    }
}

/// Widget 4 : Synthèse du coffre local OUT.
private struct OUTLocalVaultWidgetCard: View {
    let customization: OUTWidgetCustomization
    @ObservedObject var localFilesService: LocalFilesService
    let latestFilename: String?
    let onOpenLocalFiles: () -> Void

    private var secondaryColor: Color {
        customization.prefersLightForeground ? Color.white.opacity(0.76) : .secondary
    }

    private var theme: OUTWidgetAccentTheme {
        customization.accentTheme
    }

    var body: some View {
        OUTWidgetCardContainer(customization: customization) {
            HStack(spacing: 12) {
                Image(systemName: "internaldrive.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundColor((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))

                VStack(alignment: .leading, spacing: 3) {
                    Text("Coffre local OUT")
                        .font(.subheadline.weight(.semibold))

                    let count = localFilesService.items.count
                    let countLabel = count <= 1 ? "\(count) élément" : "\(count) éléments"
                    Text("\(countLabel) • \(OUTFormatters.formatSize(localFilesService.totalBytesInFolder))")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(secondaryColor)

                    if customization.density == .detailed, let latestFilename, !latestFilename.isEmpty {
                        Text("Dernier : \(latestFilename)")
                            .font(.caption2)
                            .foregroundColor(secondaryColor)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    AppHaptics.selection()
                    onOpenLocalFiles()
                } label: {
                    Text("Fichiers")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))
            }
        }
    }
}

/// Widget 5 : Agenda et prochains cours / événements (Pronote, MBN, Calendrier iPhone).
private struct OUTCalendarWidgetCard: View {
    let customization: OUTWidgetCustomization
    @ObservedObject var calendarViewModel: CalendarViewModel
    let onOpenCalendar: () -> Void

    private var secondaryColor: Color {
        customization.prefersLightForeground ? Color.white.opacity(0.76) : .secondary
    }

    private var theme: OUTWidgetAccentTheme {
        customization.accentTheme
    }

    private var maxVisible: Int {
        switch customization.density {
        case .compact: return 1
        case .standard: return 2
        case .detailed: return 3
        }
    }

    var body: some View {
        OUTWidgetCardContainer(customization: customization) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "calendar")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))

                    Text("Agenda et cours")
                        .font(.subheadline.weight(.semibold))

                    Spacer()

                    Button {
                        AppHaptics.selection()
                        onOpenCalendar()
                    } label: {
                        Text("Ouvrir")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))
                }

                let upcoming = Array(calendarViewModel.nextEventsForWidget.prefix(maxVisible))
                if upcoming.isEmpty {
                    Text(
                        calendarViewModel.services.isEmpty && !calendarViewModel.phoneAuthStatus.canReadEvents
                            ? "Ajoute Pronote, Mon Bureau Numérique ou connecte le calendrier iPhone."
                            : "Aucun cours ou événement à venir."
                    )
                    .font(.caption)
                    .foregroundColor(secondaryColor)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(upcoming) { ev in
                            HStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(ev.source.accentColor)
                                    .frame(width: 3, height: 22)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(ev.title)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)

                                    let details = [
                                        ev.formattedTimeRange,
                                        ev.location,
                                        customization.density == .detailed ? ev.source.displayLabel : nil
                                    ]
                                    .compactMap { $0 }
                                    .filter { !$0.isEmpty }
                                    .joined(separator: " • ")

                                    Text(details)
                                        .font(.caption2)
                                        .foregroundColor(ev.isHappeningNow ? (customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor) : secondaryColor)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 4)

                    if ev.isHappeningNow {
                        Text("En cours")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor).opacity(0.18), in: Capsule())
                            .foregroundColor((customization.surfaceStyle == .gradient ? Color.white : customization.effectivePrimaryColor))
                    }
                }
            }
        }
                }
            }
        }
    }
}

/// Widget combiné : Cours + Menu du jour côte à côte dans le tableau de bord OUT.
private struct OUTCoursesAndMenuWidgetCard: View {
    let customization: OUTWidgetCustomization
    @ObservedObject var calendarViewModel: CalendarViewModel
    @ObservedObject var cantineViewModel: CantineViewModel
    let onOpenCalendar: () -> Void
    let onOpenCantine: () -> Void

    private var primary: Color {
        customization.surfaceStyle == .gradient ? .white : customization.effectivePrimaryColor
    }

    private var secondaryColor: Color {
        customization.prefersLightForeground ? Color.white.opacity(0.76) : .secondary
    }

    var body: some View {
        OUTWidgetCardContainer(customization: customization) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Journée : Menu & Cours", systemImage: "rectangle.split.2x1.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(primary)
                    Spacer()
                    HStack(spacing: 8) {
                        Button("Cantine") {
                            AppHaptics.selection()
                            onOpenCantine()
                        }
                        .font(.caption2.weight(.semibold))
                        .buttonStyle(.bordered)
                        .tint(primary)

                        Button("Cours") {
                            AppHaptics.selection()
                            onOpenCalendar()
                        }
                        .font(.caption2.weight(.semibold))
                        .buttonStyle(.bordered)
                        .tint(primary)
                    }
                }

                HStack(alignment: .top, spacing: 12) {
                    // Colonne Menu du jour
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Menu", systemImage: "fork.knife")
                            .font(.caption.weight(.bold))
                            .foregroundColor(primary)

                        if let menu = cantineViewModel.todayMenu ?? cantineViewModel.menuResult?.days.first {
                            if customization.showCantineStarterAndDessert, let starter = menu.starter, !starter.isEmpty {
                                Text(starter)
                                    .font(.caption2)
                                    .foregroundColor(secondaryColor)
                                    .lineLimit(1)
                            }
                            Text(menu.mainCourse)
                                .font(.caption.weight(.bold))
                                .lineLimit(2)
                            if let side = menu.sideDish, !side.isEmpty {
                                Text(side)
                                    .font(.caption2)
                                    .foregroundColor(secondaryColor)
                                    .lineLimit(1)
                            }
                            if customization.showCantineStarterAndDessert, let dessert = menu.dessert, !dessert.isEmpty {
                                Text(dessert)
                                    .font(.caption2.weight(.medium))
                                    .foregroundColor(primary)
                                    .lineLimit(1)
                            }
                        } else {
                            Text("Ouvrez Cantine IA pour charger votre menu.")
                                .font(.caption2)
                                .foregroundColor(secondaryColor)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Divider()
                        .opacity(0.35)

                    // Colonne Prochains cours
                    VStack(alignment: .leading, spacing: 5) {
                        Label("Cours", systemImage: "calendar")
                            .font(.caption.weight(.bold))
                            .foregroundColor(primary)

                        let upcoming = Array(calendarViewModel.nextEventsForWidget.prefix(min(customization.maxCoursesInWidget, 3)))
                        if upcoming.isEmpty {
                            Text("Aucun cours proche.")
                                .font(.caption2)
                                .foregroundColor(secondaryColor)
                        } else {
                            ForEach(upcoming) { ev in
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(ev.title)
                                        .font(.caption2.weight(.semibold))
                                        .lineLimit(1)
                                    Text([ev.formattedTimeRange, customization.showCourseRoomAndSource ? ev.location : nil].compactMap { $0 }.joined(separator: " • "))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundColor(ev.isHappeningNow ? primary : secondaryColor)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// Widget dédié : Menu du jour (Cantine IA).
private struct OUTCantineWidgetCard: View {
    let customization: OUTWidgetCustomization
    @ObservedObject var cantineViewModel: CantineViewModel
    let onOpenCantine: () -> Void

    private var primary: Color {
        customization.surfaceStyle == .gradient ? .white : customization.effectivePrimaryColor
    }

    private var secondaryColor: Color {
        customization.prefersLightForeground ? Color.white.opacity(0.76) : .secondary
    }

    var body: some View {
        OUTWidgetCardContainer(customization: customization) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "fork.knife")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(primary)
                    Text("Menu du jour")
                        .font(.subheadline.weight(.semibold))
                    if customization.showCantineSchoolName, let school = cantineViewModel.menuResult?.schoolName {
                        Text("· \(school)")
                            .font(.caption2)
                            .foregroundColor(secondaryColor)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("Cantine") {
                        AppHaptics.selection()
                        onOpenCantine()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(primary)
                }

                if let menu = cantineViewModel.todayMenu ?? cantineViewModel.menuResult?.days.first {
                    if customization.showCantineStarterAndDessert, let starter = menu.starter, !starter.isEmpty {
                        Text("Entrée : \(starter)")
                            .font(.caption)
                            .foregroundColor(secondaryColor)
                    }
                    Text(menu.mainCourse)
                        .font(.subheadline.weight(.bold))
                    if let side = menu.sideDish, !side.isEmpty {
                        Text("Accompagnement : \(side)")
                            .font(.caption)
                            .foregroundColor(secondaryColor)
                    }
                    if customization.showCantineStarterAndDessert {
                        let extras = [menu.dairyOrCheese, menu.dessert].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " • ")
                        if !extras.isEmpty {
                            Text(extras)
                                .font(.caption)
                                .foregroundColor(primary)
                        }
                    }
                } else {
                    Text("Aucun menu en cache. Lancez une recherche dans Cantine IA.")
                        .font(.caption)
                        .foregroundColor(secondaryColor)
                }
            }
        }
    }
}

/// Widget dédié : Téléchargements Torrent & Streaming.
private struct OUTTorrentWidgetCard: View {
    let customization: OUTWidgetCustomization
    @ObservedObject var torrentViewModel: TorrentViewModel
    let onOpenTorrent: () -> Void

    private var primary: Color {
        customization.surfaceStyle == .gradient ? .white : customization.effectivePrimaryColor
    }

    private var secondaryColor: Color {
        customization.prefersLightForeground ? Color.white.opacity(0.76) : .secondary
    }

    var body: some View {
        OUTWidgetCardContainer(customization: customization) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundColor(primary)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Téléchargements & Vidéos")
                        .font(.subheadline.weight(.semibold))
                    if torrentViewModel.activeDownloadCount > 0,
                       let active = torrentViewModel.downloadTasks.first(where: { $0.phase.isActive }) {
                        Text("\(active.fileName) · \(Int(active.progress * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(primary)
                            .lineLimit(1)
                    } else if let latest = torrentViewModel.downloadTasks.first {
                        Text("Dernier : \(latest.fileName)")
                            .font(.caption)
                            .foregroundColor(secondaryColor)
                            .lineLimit(1)
                    } else {
                        Text("\(torrentViewModel.savedSources.count) source(s) enregistrée(s)")
                            .font(.caption)
                            .foregroundColor(secondaryColor)
                    }
                }

                Spacer()

                Button("Ouvrir") {
                    AppHaptics.selection()
                    onOpenTorrent()
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .tint(primary)
            }
        }
    }
}
