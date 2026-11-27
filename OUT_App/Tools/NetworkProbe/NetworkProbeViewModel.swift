import Foundation
import Combine

/// ViewModel de l'outil Testeur IP & Port TCP dans OUT.
@MainActor
final class NetworkProbeViewModel: ObservableObject {
    @Published var host: String = ""
    @Published var portText: String = "21"
    @Published private(set) var snapshot: NetworkDiagnostics.LocalNetworkSnapshot
    @Published private(set) var isTesting: Bool = false
    @Published private(set) var lastResult: TCPProbeStatus?
    @Published private(set) var lastTestedTarget: String?

    init(defaultHost: String = "", defaultPort: String = "21") {
        self.host = defaultHost
        self.portText = defaultPort
        self.snapshot = NetworkDiagnostics.snapshot()
    }

    func refreshSnapshot() {
        snapshot = NetworkDiagnostics.snapshot()
    }

    func applyPresetPort(_ port: Int) {
        portText = String(port)
    }

    func runTest() {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else {
            lastResult = .unreachable("Entrez une adresse IP à tester.")
            return
        }
        guard let portInt = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)),
              portInt >= 1, portInt <= 65535 else {
            lastResult = .unreachable("Port invalide (1 à 65535).")
            return
        }

        refreshSnapshot()
        isTesting = true
        lastResult = nil
        lastTestedTarget = "\(cleanHost):\(portInt)"

        Task {
            let status = await NetworkDiagnostics.testTCPPort(
                host: cleanHost,
                port: UInt16(portInt),
                timeout: 5.0
            )
            self.lastResult = status
            self.isTesting = false
            switch status {
            case .reachable:
                AppHaptics.success()
            case .unreachable:
                AppHaptics.warning()
            }
        }
    }
}
