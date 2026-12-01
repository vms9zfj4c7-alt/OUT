import SwiftUI
import WidgetKit

/// Entrée temporelle partagée pour les widgets écran d'accueil et écran verrouillé OUT.
struct OUTHomeActivityEntry: TimelineEntry {
    let date: Date
    let customization: OUTWidgetCustomization
    let snapshot: OUTWidgetSnapshot
}

/// Fournisseur de timeline lisant les préférences et le dernier instantané partagé d'OUT.
struct OUTActivityTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> OUTHomeActivityEntry {
        OUTHomeActivityEntry(
            date: Date(),
            customization: .default,
            snapshot: samplePreviewSnapshot
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (OUTHomeActivityEntry) -> Void) {
        let custom = OUTWidgetSharedStorage.loadCustomization()
        let snap = context.isPreview ? samplePreviewSnapshot : OUTWidgetSharedStorage.loadSnapshot()
        completion(OUTHomeActivityEntry(date: Date(), customization: custom, snapshot: snap))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<OUTHomeActivityEntry>) -> Void) {
        let custom = OUTWidgetSharedStorage.loadCustomization()
        let snap = OUTWidgetSharedStorage.loadSnapshot()
        let entry = OUTHomeActivityEntry(date: Date(), customization: custom, snapshot: snap)
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date().addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }

    private var samplePreviewSnapshot: OUTWidgetSnapshot {
        OUTWidgetSnapshot(
            updatedAt: Date(),
            isFTPConnected: true,
            ftpServerLabel: "192.168.1.21",
            wifiIPv4: "192.168.1.14",
            isVPNActive: false,
            localFilesCount: 12,
            localTotalSizeText: "482 Mo",
            latestLocalFilename: "Sauvegarde_OUT.zip",
            activeTransfer: nil,
            recentEvents: [
                OUTActivityEventItem(
                    title: "Récupéré : Backup.zip",
                    subtitle: "192.168.1.21",
                    category: .transferDownload,
                    status: .completed
                ),
                OUTActivityEventItem(
                    title: "Connecté : 192.168.1.21",
                    subtitle: "Port 21",
                    category: .connection,
                    status: .completed
                )
            ]
        )
    }
}

/// Widget écran d'accueil et écran verrouillé pour suivre les transferts et activités OUT.
struct OUTHomeActivityWidget: Widget {
    let kind: String = "OUTHomeActivityWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: OUTActivityTimelineProvider()) { entry in
            OUTHomeActivityWidgetView(entry: entry)
        }
        .configurationDisplayName("Activités OUT")
        .description("Suivez vos transferts FTP, la connexion serveur, le coffre local et vos dernières activités.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryRectangular,
            .accessoryCircular
        ])
    }
}

private struct OUTHomeActivityWidgetView: View {
    let entry: OUTHomeActivityEntry
    @Environment(\.widgetFamily) private var family

    private var theme: OUTWidgetAccentTheme {
        entry.customization.accentTheme
    }

    private var surface: OUTWidgetSurfaceStyle {
        entry.customization.surfaceStyle
    }

    private var snapshot: OUTWidgetSnapshot {
        entry.snapshot
    }

    private var isDarkSurface: Bool {
        surface == .solid
    }

    private var secondaryForeground: Color {
        isDarkSurface ? Color.white.opacity(0.72) : .secondary
    }

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                smallView
            case .systemMedium:
                mediumView
            case .accessoryRectangular:
                accessoryRectangularView
            case .accessoryCircular:
                accessoryCircularView
            @unknown default:
                smallView
            }
        }
        .widgetURL(
            URL(
                string: snapshot.activeTransfer != nil
                    ? "out://ftp"
                    : (!snapshot.nextCalendarEvents.isEmpty ? "out://calendar" : "out://tools")
            )
        )
        .modifier(OUTWidgetBackgroundModifier(theme: theme, surface: surface))
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: snapshot.activeTransfer != nil ? "arrow.up.arrow.down.circle.fill" : (!snapshot.nextCalendarEvents.isEmpty ? "calendar" : "shippingbox.fill"))
                    .font(.caption.weight(.bold))
                    .foregroundColor(theme.primaryColor)
                Text("OUT")
                    .font(.caption.weight(.bold))
                Spacer()
                Circle()
                    .fill(snapshot.isFTPConnected ? Color.green : secondaryForeground.opacity(0.4))
                    .frame(width: 7, height: 7)
            }

            if let transfer = snapshot.activeTransfer {
                Text(transfer.filename)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(2)
                if let progress = transfer.progress {
                    ProgressView(value: min(max(progress, 0.0), 1.0))
                        .tint(theme.primaryColor)
                }
                Spacer(minLength: 0)
                HStack {
                    Text(transfer.bytesText)
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(secondaryForeground)
                        .lineLimit(1)
                    Spacer()
                    if let pct = transfer.progressPercent {
                        Text("\(pct)%")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundColor(theme.primaryColor)
                    }
                }
            } else if let nextCourse = snapshot.nextCalendarEvents.first {
                Spacer(minLength: 0)
                Text(nextCourse.title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(2)
                Text([nextCourse.timeText, nextCourse.location].compactMap { $0 }.joined(separator: " • "))
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(nextCourse.isHappeningNow ? theme.primaryColor : secondaryForeground)
                    .lineLimit(1)
                Text(nextCourse.sourceName)
                    .font(.caption2)
                    .foregroundColor(secondaryForeground)
                    .lineLimit(1)
            } else {
                Spacer(minLength: 0)
                if let last = snapshot.recentEvents.first {
                    Text(last.title)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(2)
                    Text(last.subtitle)
                        .font(.caption2)
                        .foregroundColor(secondaryForeground)
                        .lineLimit(1)
                } else {
                    Text(snapshot.isFTPConnected ? snapshot.ftpServerLabel : "Tableau prêt")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(2)
                    Text("\(snapshot.localFilesCount) fichiers • \(snapshot.localTotalSizeText)")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(secondaryForeground)
                        .lineLimit(1)
                }
            }
        }
        .foregroundColor(isDarkSurface ? .white : .primary)
    }

    private var mediumView: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.arrow.down.circle.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(theme.primaryColor)
                    Text("OUT Activités")
                        .font(.subheadline.weight(.bold))
                    Spacer()
                }

                if let transfer = snapshot.activeTransfer {
                    Text(transfer.filename)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if let progress = transfer.progress {
                        ProgressView(value: min(max(progress, 0.0), 1.0))
                            .tint(theme.primaryColor)
                    }
                    HStack(spacing: 6) {
                        Text(transfer.bytesText)
                            .font(.caption2.monospacedDigit())
                            .foregroundColor(secondaryForeground)
                        if entry.customization.showSpeed && !transfer.speedText.isEmpty {
                            Text(transfer.speedText)
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundColor(theme.primaryColor)
                        }
                    }
                } else if let nextCourse = snapshot.nextCalendarEvents.first {
                    Text(nextCourse.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text([nextCourse.timeText, nextCourse.location].compactMap { $0 }.joined(separator: " • "))
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(nextCourse.isHappeningNow ? theme.primaryColor : secondaryForeground)
                        .lineLimit(1)
                } else {
                    Text(snapshot.isFTPConnected ? "Connecté : \(snapshot.ftpServerLabel)" : "FTP prêt")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text("Coffre : \(snapshot.localFilesCount) éléments • \(snapshot.localTotalSizeText)")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(secondaryForeground)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if let wifi = snapshot.wifiIPv4 {
                    Text("Wi-Fi \(wifi)")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(secondaryForeground)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider()
                .opacity(0.35)

            VStack(alignment: .leading, spacing: 5) {
                Text("Récent")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(secondaryForeground)

                if snapshot.recentEvents.isEmpty {
                    Text("Aucune activité récente")
                        .font(.caption2)
                        .foregroundColor(secondaryForeground)
                    Spacer(minLength: 0)
                } else {
                    ForEach(Array(snapshot.recentEvents.prefix(3))) { event in
                        HStack(spacing: 5) {
                            Image(systemName: event.symbolName)
                                .font(.caption2)
                                .foregroundColor(theme.primaryColor)
                            Text(event.title)
                                .font(.caption2)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundColor(isDarkSurface ? .white : .primary)
    }

    private var accessoryRectangularView: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let transfer = snapshot.activeTransfer {
                HStack(spacing: 4) {
                    Image(systemName: transfer.isUpload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                    Text(transfer.filename)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                if let progress = transfer.progress {
                    ProgressView(value: min(max(progress, 0.0), 1.0))
                }
                Text(entry.customization.showSpeed && !transfer.speedText.isEmpty ? transfer.speedText : transfer.bytesText)
                    .font(.caption2.monospacedDigit())
                    .lineLimit(1)
            } else if let nextCourse = snapshot.nextCalendarEvents.first {
                HStack(spacing: 4) {
                    Image(systemName: "calendar")
                    Text(nextCourse.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                Text([nextCourse.timeText, nextCourse.location].compactMap { $0 }.joined(separator: " • "))
                    .font(.caption2.monospacedDigit())
                    .lineLimit(1)
                Text(nextCourse.sourceName)
                    .font(.caption2)
                    .lineLimit(1)
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "shippingbox.fill")
                    Text("OUT • \(snapshot.localFilesCount) fichiers")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                if let event = snapshot.recentEvents.first {
                    Text(event.title)
                        .font(.caption2)
                        .lineLimit(1)
                } else {
                    Text(snapshot.isFTPConnected ? snapshot.ftpServerLabel : "En attente FTP")
                        .font(.caption2)
                        .lineLimit(1)
                }
            }
        }
    }

    private var accessoryCircularView: some View {
        Group {
            if let transfer = snapshot.activeTransfer, let progress = transfer.progress {
                Gauge(value: min(max(progress, 0.0), 1.0)) {
                    Image(systemName: transfer.isUpload ? "arrow.up" : "arrow.down")
                } currentValueLabel: {
                    Text("\(transfer.progressPercent ?? 0)")
                        .font(.caption2.monospacedDigit())
                }
                .gaugeStyle(.accessoryCircular)
            } else {
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 1) {
                        Image(systemName: "shippingbox.fill")
                            .font(.caption)
                        Text("\(snapshot.localFilesCount)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                    }
                }
            }
        }
    }
}

private struct OUTWidgetBackgroundModifier: ViewModifier {
    let theme: OUTWidgetAccentTheme
    let surface: OUTWidgetSurfaceStyle
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=5.9)
        if #available(iOS 17.0, *) {
            content.containerBackground(for: .widget) {
                backgroundView
            }
        } else {
            content
                .padding(12)
                .background(backgroundView)
        }
        #else
        content
            .padding(12)
            .background(backgroundView)
        #endif
    }

    @ViewBuilder
    private var backgroundView: some View {
        switch surface {
        case .frosted:
            colorScheme == .dark
                ? Color(red: 0.11, green: 0.11, blue: 0.13)
                : Color(red: 0.97, green: 0.97, blue: 0.99)
        case .tinted:
            LinearGradient(
                colors: [theme.primaryColor.opacity(0.22), theme.secondaryColor.opacity(0.08)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .solid:
            Color(red: 0.08, green: 0.09, blue: 0.12)
        }
    }
}
