import SwiftUI
import UIKit

/// Conteneur visuel commun aux widgets OUT respectant le thème, le style de surface et la densité.
struct OUTWidgetCardContainer<Content: View>: View {
    let theme: OUTWidgetAccentTheme
    let surfaceStyle: OUTWidgetSurfaceStyle
    let density: OUTWidgetDensity
    @ViewBuilder let content: () -> Content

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
                            theme.primaryColor.opacity(colorScheme == .dark ? 0.24 : 0.12),
                            theme.secondaryColor.opacity(colorScheme == .dark ? 0.12 : 0.05)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        case .solid:
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.09, green: 0.10, blue: 0.13))
        }
    }

    private var borderColor: Color {
        switch surfaceStyle {
        case .frosted:
            return Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07)
        case .tinted:
            return theme.primaryColor.opacity(0.32)
        case .solid:
            return theme.primaryColor.opacity(0.45)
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
            .foregroundColor(surfaceStyle == .solid ? .white : .primary)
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
    let onOpenFTP: () -> Void
    let onOpenLocalFiles: () -> Void
    let onOpenCalendar: () -> Void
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
        case .activityFeed:
            OUTActivityFeedWidgetCard(
                customization: customization,
                activities: widgetStore.recentActivities,
                onClearHistory: {
                    AppHaptics.light()
                    widgetStore.clearHistory()
                }
            )
        case .calendarUpcoming:
            OUTCalendarWidgetCard(
                customization: customization,
                calendarViewModel: calendarViewModel,
                onOpenCalendar: onOpenCalendar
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
        OUTWidgetCardContainer(
            theme: customization.accentTheme,
            surfaceStyle: customization.surfaceStyle,
            density: .standard
        ) {
            HStack(spacing: 12) {
                Image(systemName: "square.grid.2x2")
                    .font(.title2)
                    .foregroundColor(customization.accentTheme.primaryColor)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Aucun widget affiché")
                        .font(.subheadline.weight(.semibold))
                    Text("Active et réorganise tes widgets de suivi depuis le studio.")
                        .font(.caption)
                        .foregroundColor(customization.surfaceStyle == .solid ? .white.opacity(0.75) : .secondary)
                }

                Spacer(minLength: 4)

                Button("Configurer") {
                    AppHaptics.selection()
                    onOpenCustomizer()
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(customization.accentTheme.primaryColor)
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
        customization.surfaceStyle == .solid ? Color.white.opacity(0.72) : .secondary
    }

    private var theme: OUTWidgetAccentTheme {
        customization.accentTheme
    }

    var body: some View {
        OUTWidgetCardContainer(
            theme: theme,
            surfaceStyle: customization.surfaceStyle,
            density: customization.density
        ) {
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
                    .foregroundColor(theme.primaryColor)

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
                        .background(theme.primaryColor.opacity(0.18), in: Capsule())
                        .foregroundColor(theme.primaryColor)
                }

                if let pct = task.progressPercent {
                    Text("\(pct)%")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundColor(theme.primaryColor)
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
                                    colors: [theme.primaryColor, theme.secondaryColor],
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
                    .tint(theme.primaryColor)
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
                            .foregroundColor(theme.primaryColor)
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
                    .tint(theme.primaryColor)
                }
            }
        }
    }

    private var idleTransferBody: some View {
        VStack(alignment: .leading, spacing: customization.density == .compact ? 6 : 9) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.up.arrow.down.circle.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundColor(theme.primaryColor)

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
                    .tint(theme.primaryColor)

                    if diagnostic.isExtensionPresent {
                        Button {
                            AppHaptics.light()
                            onTestLockScreen()
                        } label: {
                            Label("Tester Live", systemImage: "iphone.gen3")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .tint(theme.primaryColor)
                    }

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
        customization.surfaceStyle == .solid ? Color.white.opacity(0.72) : .secondary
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
        OUTWidgetCardContainer(
            theme: theme,
            surfaceStyle: customization.surfaceStyle,
            density: customization.density
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(theme.primaryColor)

                    Text("Activités récentes")
                        .font(.subheadline.weight(.semibold))

                    if !activities.isEmpty {
                        Text("\(activities.count)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(theme.primaryColor.opacity(0.16), in: Capsule())
                            .foregroundColor(theme.primaryColor)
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
        case .running: return theme.primaryColor
        case .info: return theme.secondaryColor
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
        customization.surfaceStyle == .solid ? Color.white.opacity(0.72) : .secondary
    }

    private var theme: OUTWidgetAccentTheme {
        customization.accentTheme
    }

    var body: some View {
        OUTWidgetCardContainer(
            theme: theme,
            surfaceStyle: customization.surfaceStyle,
            density: customization.density
        ) {
            HStack(spacing: 12) {
                Image(systemName: ftpViewModel.isConnected ? "externaldrive.connected.to.line.below.fill" : "wifi")
                    .font(.title3.weight(.semibold))
                    .foregroundColor(ftpViewModel.isConnected ? .green : theme.primaryColor)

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
                .tint(theme.primaryColor)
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
        customization.surfaceStyle == .solid ? Color.white.opacity(0.72) : .secondary
    }

    private var theme: OUTWidgetAccentTheme {
        customization.accentTheme
    }

    var body: some View {
        OUTWidgetCardContainer(
            theme: theme,
            surfaceStyle: customization.surfaceStyle,
            density: customization.density
        ) {
            HStack(spacing: 12) {
                Image(systemName: "internaldrive.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundColor(theme.primaryColor)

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
                .tint(theme.primaryColor)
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
        customization.surfaceStyle == .solid ? Color.white.opacity(0.72) : .secondary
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
        OUTWidgetCardContainer(
            theme: theme,
            surfaceStyle: customization.surfaceStyle,
            density: customization.density
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "calendar")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(theme.primaryColor)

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
                    .tint(theme.primaryColor)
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
                                        .foregroundColor(ev.isHappeningNow ? theme.primaryColor : secondaryColor)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 4)

                                if ev.isHappeningNow {
                                    Text("En cours")
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(theme.primaryColor.opacity(0.18), in: Capsule())
                                        .foregroundColor(theme.primaryColor)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
