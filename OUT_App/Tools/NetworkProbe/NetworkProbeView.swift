import SwiftUI

/// Outil Testeur IP & Port TCP : diagnostic réseau instantané sur iPhone.
struct NetworkProbeView: View {
    @StateObject private var viewModel: NetworkProbeViewModel

    init(initialHost: String = "", initialPort: String = "1337") {
        _viewModel = StateObject(wrappedValue: NetworkProbeViewModel(defaultHost: initialHost, defaultPort: initialPort))
    }

    private let quickPorts = [21, 1337, 22, 80, 443, 8888]

    var body: some View {
        Form {
            Section("Réseau local de cet iPhone") {
                HStack(spacing: 12) {
                    LivePulseBeacon(
                        color: viewModel.snapshot.wifiIPv4 == nil ? .orange : .green,
                        isPulsing: false,
                        dotSize: 9
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(viewModel.snapshot.statusSummary)
                            .font(.subheadline.weight(.semibold))
                        if viewModel.snapshot.hasActiveVPN {
                            Text("Un VPN actif peut bloquer les connexions IP locales 192.168.x.x.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    Spacer()
                    Button {
                        AppHaptics.light()
                        viewModel.refreshSnapshot()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                }
            }

            Section("Tester une adresse IP & un port") {
                TextField("Adresse IP (ex. 192.168.1.21)", text: $viewModel.host)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                TextField("Port (ex. 1337)", text: $viewModel.portText)
                    .keyboardType(.numberPad)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(quickPorts, id: \.self) { port in
                            Button("\(port)") {
                                AppHaptics.selection()
                                viewModel.applyPresetPort(port)
                            }
                            .buttonStyle(.plain)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(viewModel.portText == String(port) ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill))
                            .foregroundStyle(viewModel.portText == String(port) ? Color.accentColor : .primary)
                            .clipShape(Capsule())
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 3)
                }

                Button {
                    AppHaptics.medium()
                    viewModel.runTest()
                } label: {
                    HStack {
                        Spacer()
                        if viewModel.isTesting {
                            ProgressView()
                                .padding(.trailing, 6)
                        }
                        Text(viewModel.isTesting ? "Test en cours..." : "Tester la joignabilité")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                }
                .disabled(viewModel.isTesting)
            }

            if let result = viewModel.lastResult, let target = viewModel.lastTestedTarget {
                Section("Résultat pour \(target)") {
                    switch result {
                    case .reachable(let ms):
                        HStack(spacing: 12) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Port ouvert et accessible")
                                    .font(.subheadline.weight(.bold))
                                Text("Réponse TCP en \(ms) ms")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    case .unreachable(let reason):
                        HStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.title2)
                                .foregroundStyle(.orange)
                            Text(reason)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                        }
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Testeur IP & Port")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            viewModel.refreshSnapshot()
        }
    }
}
