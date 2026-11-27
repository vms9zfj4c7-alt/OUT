import SwiftUI

/// Écran d'accueil modulaire de l'application OUT regroupant les outils disponibles et futurs.
struct OutilsHomeView: View {
    @ObservedObject var ftpViewModel: FTPViewModel
    @ObservedObject var localFilesViewModel: LocalFilesViewModel
    let onOpenTab: (OUTTab) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    heroHeaderCard

                    if ftpViewModel.isConnected || ftpViewModel.connectionState.isBusy {
                        activeFTPStatusCard
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("OUTILS DISPONIBLES")
                            .font(.caption.weight(.bold))
                            .tracking(0.6)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)

                        ForEach(ToolRegistry.allTools) { tool in
                            ToolCardView(
                                tool: tool,
                                badgeInfo: badgeMetadata(for: tool.id)
                            ) {
                                AppHaptics.medium()
                                onOpenTab(tool.targetTab)
                            }
                        }
                    }

                    roadmapCard
                }
                .frame(maxWidth: 680)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("OUT")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var heroHeaderCard: some View {
        VStack(spacing: 8) {
            Text("OUT")
                .font(.largeTitle.weight(.black))
                .tracking(1.6)
                .foregroundStyle(.primary)

            Text("Transfert, récupération et boîte à outils réseau")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 10) {
                MetricPill(label: "\(ToolRegistry.allTools.count) outils actifs", tint: .accentColor)
                MetricPill(
                    label: "\(localFilesViewModel.filteredItems.count) éléments locaux",
                    tint: .teal
                )
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .padding(.horizontal, 16)
        .appleGroupedCard(cornerRadius: 20)
    }

    private var activeFTPStatusCard: some View {
        Button {
            AppHaptics.selection()
            onOpenTab(.ftp)
        } label: {
            HStack(spacing: 12) {
                LivePulseBeacon(
                    color: ftpViewModel.isConnected ? .green : .orange,
                    isPulsing: ftpViewModel.connectionState.isBusy,
                    dotSize: 10
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(ftpViewModel.connectionState.statusText)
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
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.accentColor.opacity(0.14))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .appleGroupedCard(cornerRadius: 16)
        }
        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.98))
    }

    private var roadmapCard: some View {
        VStack(spacing: 6) {
            Text("Architecture extensible")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Text("Chaque nouvel outil (serveur Wi-Fi, SFTP, scanner réseau, compression) s'ajoute directement comme module indépendant dans OUT.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .appleGroupedCard(cornerRadius: 18)
    }

    private func badgeMetadata(for id: OUTToolID) -> String {
        switch id {
        case .ftpClient:
            return ftpViewModel.isConnected ? "Connecté" : "\(ftpViewModel.savedProfiles.count) serveur(s)"
        case .localFiles:
            return "\(localFilesViewModel.service.items.count) fichier(s)"
        }
    }
}

private struct ToolCardView: View {
    let tool: OUTToolDescriptor
    let badgeInfo: String
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(tool.accentColor.opacity(0.15))
                        .frame(width: 54, height: 54)
                    Text(tool.badgeCode)
                        .font(.subheadline.weight(.black))
                        .tracking(0.4)
                        .foregroundStyle(tool.accentColor)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(tool.title)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 4)
                        Text(badgeInfo)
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
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                }
            }
            .padding(14)
            .appleGroupedCard(cornerRadius: 18)
        }
        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.97))
    }
}

private struct MetricPill: View {
    let label: String
    let tint: Color

    var body: some View {
        Text(label)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(tint.opacity(0.14))
            .foregroundStyle(tint)
            .clipShape(Capsule())
    }
}
