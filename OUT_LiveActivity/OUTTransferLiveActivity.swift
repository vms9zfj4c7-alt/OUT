import ActivityKit
import SwiftUI
import WidgetKit

@main
struct OUTLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        OUTTransferLiveActivity()
        OUTHomeActivityWidget()
    }
}

/// Affichage Dynamic Island et écran verrouillé des transferts FTP en arrière-plan (iOS 16.2+).
struct OUTTransferLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FTPTransferActivityAttributes.self) { context in
            let theme = OUTWidgetAccentTheme.from(raw: context.state.accentThemeRaw)
            let surface = OUTWidgetSurfaceStyle.from(raw: context.state.surfaceStyleRaw)

            LockScreenTransferView(state: context.state, theme: theme, surface: surface)
                .activityBackgroundTint(lockScreenTint(theme: theme, surface: surface))
                .activitySystemActionForegroundColor(Color.white)
                .widgetURL(URL(string: "out://ftp"))
        } dynamicIsland: { context in
            let state = context.state
            let theme = OUTWidgetAccentTheme.from(raw: state.accentThemeRaw)
            let accent = dynamicAccentColor(phase: state.phase, theme: theme)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: phaseSymbol(state: state))
                            .font(.title3.weight(.semibold))
                            .foregroundColor(accent)
                        if state.showQueue, let queue = state.queueSummary, !queue.isEmpty {
                            Text(queue)
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(accent.opacity(0.24), in: Capsule())
                                .foregroundColor(accent)
                        }
                    }
                }

                DynamicIslandExpandedRegion(.trailing) {
                    if let pct = state.progressPercent, state.phase == .transferring {
                        Text("\(pct)%")
                            .font(.headline.weight(.bold).monospacedDigit())
                            .foregroundColor(accent)
                    } else {
                        Text(phaseBadgeText(state.phase))
                            .font(.caption.weight(.bold))
                            .foregroundColor(accent)
                    }
                }

                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.filename)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if state.showServer, !state.serverLabel.isEmpty {
                            Text(state.serverLabel)
                                .font(.caption2)
                                .foregroundColor(.white.opacity(0.72))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let progress = state.progress, state.phase == .transferring {
                            ProgressView(value: min(max(progress, 0.0), 1.0))
                                .tint(accent)
                        }

                        HStack(spacing: 8) {
                            Text(state.bytesText)
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(.white.opacity(0.84))
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            if state.phase == .transferring {
                                if state.showSpeed, !state.speedText.isEmpty {
                                    Text(state.speedText)
                                        .font(.caption2.weight(.semibold).monospacedDigit())
                                        .foregroundColor(accent)
                                }
                                if state.showETA, let eta = state.etaText, !eta.isEmpty {
                                    Text(eta)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundColor(.white.opacity(0.75))
                                }
                            } else if let note = state.statusNote, !note.isEmpty {
                                Text(note)
                                    .font(.caption2)
                                    .foregroundColor(.white.opacity(0.78))
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: phaseSymbol(state: state))
                    .font(.caption.weight(.semibold))
                    .foregroundColor(accent)
            } compactTrailing: {
                if state.phase == .transferring, let pct = state.progressPercent {
                    Text("\(pct)%")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundColor(accent)
                } else {
                    Text(phaseShortText(state.phase))
                        .font(.caption2.weight(.bold))
                        .foregroundColor(accent)
                }
            } minimal: {
                Image(systemName: phaseSymbol(state: state))
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(accent)
            }
            .widgetURL(URL(string: "out://ftp"))
            .keylineTint(accent)
        }
    }

    private func lockScreenTint(theme: OUTWidgetAccentTheme, surface: OUTWidgetSurfaceStyle) -> Color {
        switch surface {
        case .frosted:
            return Color.black.opacity(0.72)
        case .tinted:
            return theme.primaryColor.opacity(0.68)
        case .gradient:
            return theme.primaryColor.opacity(0.78)
        case .solid:
            return Color(red: 0.07, green: 0.08, blue: 0.11).opacity(0.92)
        case .oledBlack:
            return Color.black.opacity(0.96)
        }
    }

    private func dynamicAccentColor(phase: FTPTransferActivityPhase, theme: OUTWidgetAccentTheme) -> Color {
        switch phase {
        case .transferring: return theme.secondaryColor
        case .completed: return .green
        case .cancelled: return .orange
        case .failed: return .red
        }
    }

    private func phaseSymbol(state: FTPTransferActivityAttributes.ContentState) -> String {
        switch state.phase {
        case .transferring:
            return state.isUpload ? "arrow.up.circle.fill" : "arrow.down.circle.fill"
        case .completed:
            return "checkmark.circle.fill"
        case .cancelled:
            return "xmark.circle.fill"
        case .failed:
            return "exclamationmark.triangle.fill"
        }
    }

    private func phaseBadgeText(_ phase: FTPTransferActivityPhase) -> String {
        switch phase {
        case .transferring: return "En cours"
        case .completed: return "Terminé"
        case .cancelled: return "Annulé"
        case .failed: return "Échec"
        }
    }

    private func phaseShortText(_ phase: FTPTransferActivityPhase) -> String {
        switch phase {
        case .transferring: return "..."
        case .completed: return "OK"
        case .cancelled: return "--"
        case .failed: return "!"
        }
    }
}

/// Bannière écran verrouillé pour le suivi des transferts FTP en arrière-plan.
private struct LockScreenTransferView: View {
    let state: FTPTransferActivityAttributes.ContentState
    let theme: OUTWidgetAccentTheme
    let surface: OUTWidgetSurfaceStyle

    private var accentColor: Color {
        switch state.phase {
        case .transferring: return surface == .tinted ? Color.white : theme.secondaryColor
        case .completed: return .green
        case .cancelled: return .orange
        case .failed: return .red
        }
    }

    private var symbolName: String {
        switch state.phase {
        case .transferring:
            return state.isUpload ? "arrow.up.circle.fill" : "arrow.down.circle.fill"
        case .completed:
            return "checkmark.circle.fill"
        case .cancelled:
            return "xmark.circle.fill"
        case .failed:
            return "exclamationmark.triangle.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: symbolName)
                    .font(.title3.weight(.semibold))
                    .foregroundColor(accentColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text(state.filename)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 6) {
                        Text(state.isUpload ? "Envoi FTP" : "Récupération FTP")
                        if state.showServer, !state.serverLabel.isEmpty {
                            Text("•")
                            Text(state.serverLabel)
                        }
                    }
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.76))
                    .lineLimit(1)
                }

                Spacer(minLength: 6)

                if state.showQueue, let queue = state.queueSummary, !queue.isEmpty {
                    Text(queue)
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.16), in: Capsule())
                        .foregroundColor(.white)
                }

                if let pct = state.progressPercent, state.phase == .transferring {
                    Text("\(pct)%")
                        .font(.headline.weight(.bold).monospacedDigit())
                        .foregroundColor(accentColor)
                }
            }

            if let progress = state.progress, state.phase == .transferring {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.20))
                            .frame(height: 6)
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [accentColor, theme.primaryColor],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(8, proxy.size.width * CGFloat(min(max(progress, 0.0), 1.0))), height: 6)
                    }
                }
                .frame(height: 6)
            }

            HStack(spacing: 8) {
                Text(state.bytesText)
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.white.opacity(0.84))
                    .lineLimit(1)

                Spacer(minLength: 6)

                if state.phase == .transferring {
                    if state.showSpeed, !state.speedText.isEmpty {
                        Text(state.speedText)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundColor(accentColor)
                    }
                    if state.showETA, let eta = state.etaText, !eta.isEmpty {
                        Text("• \(eta)")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.white.opacity(0.76))
                    }
                } else if let note = state.statusNote, !note.isEmpty {
                    Text(note)
                        .font(.caption.weight(.medium))
                        .foregroundColor(.white.opacity(0.88))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}
