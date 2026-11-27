import SwiftUI

/// Écran d'accueil de OUT : accès direct aux outils et diagnostic Wi-Fi en temps réel.
struct OutilsHomeView: View {
    @ObservedObject var ftpViewModel: FTPViewModel
    @ObservedObject var localFilesViewModel: LocalFilesViewModel
    let onOpenTab: (OUTTab) -> Void

    @State private var networkSnapshot = NetworkDiagnostics.snapshot()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        LivePulseBeacon(
                            color: ftpViewModel.isConnected ? .green : (networkSnapshot.wifiIPv4 != nil ? .teal : .orange),
                            isPulsing: ftpViewModel.connectionState.isBusy,
                            dotSize: 9
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(ftpViewModel.isConnected ? "FTP : \(ftpViewModel.connectionState.statusText)" : networkSnapshot.statusSummary)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(ftpViewModel.isConnected ? ftpViewModel.currentPath : "Prêt pour transfert réseau local")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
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
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("État réseau")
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
                                NetworkProbeView(
                                    initialHost: ftpViewModel.host,
                                    initialPort: ftpViewModel.portText
                                )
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
            .listStyle(.insetGrouped)
            .navigationTitle("OUT")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        AppHaptics.light()
                        networkSnapshot = NetworkDiagnostics.snapshot()
                        localFilesViewModel.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .onAppear {
                networkSnapshot = NetworkDiagnostics.snapshot()
            }
        }
    }

    private func statusBadge(for id: OUTToolID) -> String {
        switch id {
        case .ftpClient:
            return ftpViewModel.isConnected ? "Connecté" : "\(ftpViewModel.savedProfiles.count) favori(s)"
        case .localFiles:
            return "\(localFilesViewModel.service.items.count) fichier(s)"
        case .networkProbe:
            return networkSnapshot.wifiIPv4 ?? "Hors Wi-Fi"
        }
    }
}

private struct ToolRowContent: View {
    let tool: OUTToolDescriptor
    let statusText: String

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(tool.accentColor.opacity(0.15))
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
