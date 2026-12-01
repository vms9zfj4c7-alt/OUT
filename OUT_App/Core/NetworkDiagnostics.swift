import Foundation
import Network
import Darwin
import UIKit
import Combine

enum TCPProbeStatus: Equatable {
    case reachable(latencyMs: Int)
    case unreachable(String)
}

enum LocalNetworkAuthState: Equatable {
    case unknown
    case checking
    case granted
    case denied
}

struct WiFiFTPServer: Identifiable, Equatable {
    let id: String
    let name: String
    let endpoint: NWEndpoint
}

/// Gestionnaire centralisé des permissions Réseau local / Wi-Fi et découverte Bonjour (_ftp._tcp).
@MainActor
final class LocalNetworkManager: ObservableObject {
    @Published private(set) var authState: LocalNetworkAuthState = .unknown
    @Published private(set) var snapshot: NetworkDiagnostics.LocalNetworkSnapshot
    @Published private(set) var isLocalNetworkBlockedByPath: Bool = false
    @Published private(set) var isUsingWiFi: Bool = false
    @Published private(set) var discoveredServers: [WiFiFTPServer] = []

    private var pathMonitor: NWPathMonitor?
    private var browser: NWBrowser?
    private var settleTimer: Timer?
    private var didAutoPrompt = false
    private let monitorQueue = DispatchQueue(label: "com.out.app.netmonitor", qos: .utility)

    init() {
        self.snapshot = NetworkDiagnostics.snapshot()
        startPathMonitoring()
    }

    func startPathMonitoring() {
        pathMonitor?.cancel()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let snap = NetworkDiagnostics.snapshot()
            let wifi = path.usesInterfaceType(.wifi)
            let denied: Bool
            if #available(iOS 14.2, *) {
                denied = (path.unsatisfiedReason == .localNetworkDenied)
            } else {
                denied = false
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.snapshot = snap
                self.isUsingWiFi = wifi || (snap.wifiIPv4 != nil)
                self.isLocalNetworkBlockedByPath = denied
                if denied {
                    self.authState = .denied
                }
            }
        }
        pathMonitor = monitor
        monitor.start(queue: monitorQueue)
    }

    func refreshSnapshot() {
        snapshot = NetworkDiagnostics.snapshot()
        if snapshot.wifiIPv4 != nil {
            isUsingWiFi = true
        }
    }

    /// Déclenche officiellement la boîte de dialogue iOS « Réseau local » via NWBrowser (_ftp._tcp).
    func requestPermissionIfNeeded(force: Bool = false) {
        refreshSnapshot()
        if !force && (didAutoPrompt || authState == .granted) {
            return
        }
        didAutoPrompt = true
        authState = .checking
        startBonjourDiscovery(duration: 8.0)
    }

    func markGrantedFromTraffic() {
        if authState != .granted {
            authState = .granted
        }
        isLocalNetworkBlockedByPath = false
    }

    func markDeniedFromTraffic() {
        authState = .denied
        isLocalNetworkBlockedByPath = true
    }

    func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func startBonjourDiscovery(duration: TimeInterval) {
        browser?.cancel()
        settleTimer?.invalidate()

        let params = NWParameters()
        params.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjour(type: "_ftp._tcp", domain: "local.")
        let newBrowser = NWBrowser(for: descriptor, using: params)

        newBrowser.stateUpdateHandler = { [weak self] state in
            let isDenied: Bool
            let isReady: Bool
            switch state {
            case .waiting(let err), .failed(let err):
                isDenied = NetworkDiagnostics.isLocalNetworkDeniedError(err)
                isReady = false
            case .ready:
                isDenied = false
                isReady = true
            default:
                isDenied = false
                isReady = false
            }

            Task { @MainActor [weak self] in
                guard let self else { return }
                if isDenied {
                    self.authState = .denied
                    self.isLocalNetworkBlockedByPath = true
                } else if isReady, !self.isLocalNetworkBlockedByPath, self.authState == .checking {
                    self.scheduleGrantConfirmation()
                }
            }
        }

        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            let sortedServers = results.compactMap { result -> WiFiFTPServer? in
                guard case let .service(name, type, domain, _) = result.endpoint else { return nil }
                return WiFiFTPServer(
                    id: "\(name)|\(type)|\(domain)",
                    name: name,
                    endpoint: result.endpoint
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.discoveredServers = sortedServers
                if !sortedServers.isEmpty {
                    self.authState = .granted
                }
            }
        }

        browser = newBrowser
        newBrowser.start(queue: monitorQueue)

        settleTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.browser?.cancel()
                self.browser = nil
                if self.authState == .checking && !self.isLocalNetworkBlockedByPath {
                    self.authState = .granted
                }
            }
        }
    }

    private func scheduleGrantConfirmation() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self else { return }
            if self.authState == .checking && !self.isLocalNetworkBlockedByPath {
                self.authState = .granted
            }
        }
    }
}

/// Outils réseau locaux : IP Wi-Fi de l'iPhone, détection VPN et test de joignabilité TCP IP:Port.
enum NetworkDiagnostics {
    struct LocalNetworkSnapshot: Equatable {
        let wifiIPv4: String?
        let hasActiveVPN: Bool

        var statusSummary: String {
            if let ip = wifiIPv4 {
                return hasActiveVPN ? "Wi-Fi : \(ip) (VPN actif)" : "Wi-Fi : \(ip)"
            }
            return hasActiveVPN ? "Hors Wi-Fi (VPN actif)" : "Wi-Fi déconnecté"
        }
    }

    static func posixErrorCode(from error: NWError) -> Int32? {
        if case .posix(let code) = error {
            return code.rawValue
        }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain {
            return Int32(ns.code)
        }
        if ns.domain == "Network.NWError" && ns.code > 0 && ns.code < 256 {
            return Int32(ns.code)
        }
        return nil
    }

    static func isStreamEOFError(_ error: NWError) -> Bool {
        if posixErrorCode(from: error) == 96 {
            return true
        }
        let desc = error.localizedDescription
        return desc.contains("error 96") || desc.localizedCaseInsensitiveContains("No message available on STREAM")
    }

    static func isLocalNetworkDeniedError(_ error: NWError) -> Bool {
        if case .dns(let dnsCode) = error, dnsCode == -65570 {
            return true
        }
        if posixErrorCode(from: error) == 1 {
            return true
        }
        let ns = error as NSError
        if ns.code == -65570 || error.localizedDescription.localizedCaseInsensitiveContains("PolicyDenied") {
            return true
        }
        return false
    }

    static func snapshot() -> LocalNetworkSnapshot {
        var wifiIP: String?
        var vpnActive = false

        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return LocalNetworkSnapshot(wifiIPv4: nil, hasActiveVPN: false)
        }
        defer { freeifaddrs(ifaddrPtr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            if isUp, let namePtr = interface.ifa_name {
                let name = String(cString: namePtr)
                if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") {
                    if let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                        vpnActive = true
                    }
                }
                if name == "en0", let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let res = getnameinfo(
                        addr,
                        socklen_t(addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    if res == 0 {
                        wifiIP = String(cString: hostname)
                    }
                }
            }
            ptr = interface.ifa_next
        }

        return LocalNetworkSnapshot(wifiIPv4: wifiIP, hasActiveVPN: vpnActive)
    }

    static func testTCPPort(host: String, port: UInt16, timeout: TimeInterval = 5.0) async -> TCPProbeStatus {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else {
            return .unreachable("Adresse IP ou hôte vide.")
        }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            return .unreachable("Port invalide.")
        }

        let start = CFAbsoluteTimeGetCurrent()
        let queue = DispatchQueue(label: "com.out.app.probe.\(UUID().uuidString)")
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.disableECN = true
        tcpOptions.connectionTimeout = max(2, Int(timeout))
        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.includePeerToPeer = false
        params.preferNoProxies = true
        params.serviceClass = .responsiveData
        let conn = NWConnection(host: NWEndpoint.Host(cleanHost), port: nwPort, using: params)

        final class ProbeBox: @unchecked Sendable {
            private let lock = NSLock()
            private var cont: CheckedContinuation<TCPProbeStatus, Never>?
            private var lastWait: NWError?
            private var fastWork: DispatchWorkItem?

            init(_ cont: CheckedContinuation<TCPProbeStatus, Never>) {
                self.cont = cont
            }

            func finish(_ status: TCPProbeStatus) {
                lock.lock()
                let c = cont
                cont = nil
                let f = fastWork
                fastWork = nil
                lock.unlock()
                f?.cancel()
                c?.resume(returning: status)
            }

            func recordWait(_ err: NWError) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                lastWait = err
                return fastWork == nil
            }

            func setFast(_ work: DispatchWorkItem) {
                lock.lock()
                fastWork?.cancel()
                fastWork = work
                lock.unlock()
            }

            func lastError() -> NWError? {
                lock.lock()
                defer { lock.unlock() }
                return lastWait
            }
        }

        return await withCheckedContinuation { continuation in
            let box = ProbeBox(continuation)

            let timeoutWork = DispatchWorkItem { [weak conn] in
                let deniedByPath = conn?.currentPath?.unsatisfiedReason == .localNetworkDenied
                conn?.stateUpdateHandler = nil
                conn?.cancel()
                if deniedByPath {
                    box.finish(.unreachable("Accès Réseau local bloqué par iOS (Réglages > OUT > Réseau local)."))
                } else if let waitErr = box.lastError() {
                    box.finish(.unreachable(Self.describe(error: waitErr, host: cleanHost, port: port)))
                } else {
                    box.finish(.unreachable("Délai dépassé : aucune réponse de \(cleanHost):\(port)."))
                }
            }
            queue.asyncAfter(deadline: .now() + timeout, execute: timeoutWork)

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    timeoutWork.cancel()
                    let ms = max(1, Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded()))
                    conn.stateUpdateHandler = nil
                    conn.cancel()
                    box.finish(.reachable(latencyMs: ms))
                case .waiting(let err):
                    if conn.currentPath?.unsatisfiedReason == .localNetworkDenied || isLocalNetworkDeniedError(err) {
                        timeoutWork.cancel()
                        conn.stateUpdateHandler = nil
                        conn.cancel()
                        box.finish(.unreachable("Accès Réseau local bloqué par iOS (Réglages > OUT > Réseau local)."))
                        return
                    }
                    let first = box.recordWait(err)
                    let code = Self.posixErrorCode(from: err)
                    if first && (code == 61 || code == 51 || code == 64 || code == 65) {
                        let work = DispatchWorkItem { [weak conn] in
                            timeoutWork.cancel()
                            conn?.stateUpdateHandler = nil
                            conn?.cancel()
                            box.finish(.unreachable(Self.describe(error: err, host: cleanHost, port: port)))
                        }
                        box.setFast(work)
                        let delay: TimeInterval = (code == 61) ? 0.35 : 0.95
                        queue.asyncAfter(deadline: .now() + delay, execute: work)
                    }
                case .failed(let err):
                    timeoutWork.cancel()
                    conn.stateUpdateHandler = nil
                    conn.cancel()
                    box.finish(.unreachable(Self.describe(error: err, host: cleanHost, port: port)))
                case .cancelled:
                    timeoutWork.cancel()
                    conn.stateUpdateHandler = nil
                    box.finish(.unreachable("Test annulé."))
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
    }

    private static func describe(error: NWError, host: String, port: UInt16) -> String {
        if isLocalNetworkDeniedError(error) {
            return "Accès Réseau local refusé par iOS (activez Réglages > OUT > Réseau local)."
        }
        if let code = posixErrorCode(from: error) {
            switch code {
            case 61:
                return "Port \(port) fermé ou refusé par \(host) (serveur arrêté ou pare-feu)."
            case 51, 64, 65:
                return "Appareil \(host) introuvable sur le réseau Wi-Fi actuel."
            default:
                break
            }
        }
        return "\(host):\(port) injoignable (\(error.localizedDescription))."
    }
}
