import ActivityKit
import SwiftUI
import WidgetKit

@main
struct OUTLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        OUTTransferLiveActivity()
    }
}

/// Affichage Dynamic Island et écran verrouillé des transferts FTP en arrière-plan (iOS 16.2+).
struct OUTTransferLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FTPTransferActivityAttributes.self) { context in
            LockScreenTransferView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.78))
                .activitySystemActionForegroundColor(Color.white)
        } dynamicIsland: { context in
            let state = context.state
            let tint = accentColor(for: state)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        directionBadge(for: state, size: 30)
                        if let q = state.queueSummary {
                            Text(q)
                                .font(.caption2.weight(.bold))
                                .monospacedDigit()
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(tint.opacity(0.22))
                                .foregroundStyle(tint)
                                .clipShape(Capsule())
                        }
                    }
                }

                DynamicIslandExpandedRegion(.trailing) {
                    if let pct = state.progressPercent {
                        Text("\(pct)%")
                            .font(.title3.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(tint)
                    } else if state.phase == .completed {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.green)
                    } else {
                        ProgressView()
                            .tint(tint)
                    }
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(state.filename)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text(state.isUpload ? "Envoi" : "Téléch.")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(tint)
                        }

                        progressBar(for: state, tint: tint)

                        HStack(spacing: 8) {
                            Text(state.statusNote ?? state.bytesText)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            if state.phase == .transferring {
                                Text(metricsSummary(for: state))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                        }
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.78))
                    }
                    .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: compactSymbol(for: state))
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(tint)
            } compactTrailing: {
                if let pct = state.progressPercent {
                    Text("\(pct)%")
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                } else {
                    Text(state.isUpload ? "UP" : "DL")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(tint)
                }
            } minimal: {
                if let prog = state.progress {
                    Gauge(value: prog) {
                        Image(systemName: compactSymbol(for: state))
                    }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .tint(tint)
                } else {
                    Image(systemName: compactSymbol(for: state))
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(tint)
                }
            }
            .keylineTint(tint)
        }
    }

    @ViewBuilder
    private func progressBar(for state: FTPTransferActivityAttributes.ContentState, tint: Color) -> some View {
        if let prog = state.progress {
            ProgressView(value: prog)
                .tint(tint)
        } else {
            ProgressView()
                .tint(tint)
        }
    }

    private func directionBadge(for state: FTPTransferActivityAttributes.ContentState, size: CGFloat) -> some View {
        let tint = accentColor(for: state)
        return ZStack {
            Circle()
                .fill(tint.opacity(0.22))
                .frame(width: size, height: size)
            Image(systemName: badgeIcon(for: state))
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(tint)
        }
    }

    private func accentColor(for state: FTPTransferActivityAttributes.ContentState) -> Color {
        switch state.phase {
        case .completed:
            return .green
        case .cancelled:
            return .orange
        case .failed:
            return .red
        case .transferring:
            return state.isUpload ? .blue : .teal
        }
    }

    private func badgeIcon(for state: FTPTransferActivityAttributes.ContentState) -> String {
        switch state.phase {
        case .completed:
            return "checkmark"
        case .cancelled:
            return "xmark"
        case .failed:
            return "exclamationmark"
        case .transferring:
            return state.isUpload ? "arrow.up" : "arrow.down"
        }
    }

    private func compactSymbol(for state: FTPTransferActivityAttributes.ContentState) -> String {
        switch state.phase {
        case .completed:
            return "checkmark.circle.fill"
        case .cancelled:
            return "xmark.circle.fill"
        case .failed:
            return "exclamationmark.triangle.fill"
        case .transferring:
            return state.isUpload ? "arrow.up.circle.fill" : "arrow.down.circle.fill"
        }
    }

    private func metricsSummary(for state: FTPTransferActivityAttributes.ContentState) -> String {
        var parts: [String] = []
        if !state.speedText.isEmpty {
            parts.append(state.speedText)
        }
        if let eta = state.etaText {
            parts.append(eta)
        }
        return parts.isEmpty ? (state.isUpload ? "Envoi..." : "Récupération...") : parts.joined(separator: " • ")
    }
}

private struct LockScreenTransferView: View {
    let state: FTPTransferActivityAttributes.ContentState

    private var tint: Color {
        switch state.phase {
        case .completed: return .green
        case .cancelled: return .orange
        case .failed: return .red
        case .transferring: return state.isUpload ? .blue : .teal
        }
    }

    private var iconName: String {
        switch state.phase {
        case .completed: return "checkmark"
        case .cancelled: return "xmark"
        case .failed: return "exclamationmark"
        case .transferring: return state.isUpload ? "arrow.up" : "arrow.down"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 11) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.20))
                        .frame(width: 34, height: 34)
                    Circle()
                        .strokeBorder(tint.opacity(0.35), lineWidth: 1)
                        .frame(width: 34, height: 34)
                    Image(systemName: iconName)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(tint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if let q = state.queueSummary {
                            Text(q)
                                .font(.caption2.weight(.bold))
                                .monospacedDigit()
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(tint.opacity(0.22))
                                .foregroundStyle(tint)
                                .clipShape(Capsule())
                        }
                        Text(state.filename)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Text(subtitleText)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                if let pct = state.progressPercent {
                    Text("\(pct)%")
                        .font(.headline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                }
            }

            if let prog = state.progress {
                ProgressView(value: prog)
                    .tint(tint)
            } else {
                ProgressView()
                    .tint(tint)
            }

            HStack(spacing: 8) {
                Text(state.statusNote ?? state.bytesText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if state.phase == .transferring {
                    Text(speedAndETA)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
            }
            .font(.caption.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.85))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private var subtitleText: String {
        switch state.phase {
        case .completed:
            return state.serverLabel.isEmpty ? "Transfert terminé" : "Terminé • \(state.serverLabel)"
        case .cancelled:
            return "Transfert annulé"
        case .failed:
            return "Échec du transfert"
        case .transferring:
            let dir = state.isUpload ? "Envoi FTP" : "Téléchargement FTP"
            return state.serverLabel.isEmpty ? dir : "\(dir) • \(state.serverLabel)"
        }
    }

    private var speedAndETA: String {
        var parts: [String] = []
        if !state.speedText.isEmpty {
            parts.append(state.speedText)
        }
        if let eta = state.etaText {
            parts.append(eta)
        }
        return parts.isEmpty ? "Analyse..." : parts.joined(separator: " • ")
    }
}
