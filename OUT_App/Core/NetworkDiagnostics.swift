import Foundation
import Network
import Darwin

enum TCPProbeStatus: Equatable {
    case reachable(latencyMs: Int)
    case unreachable(String)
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
        tcpOptions.connectionTimeout = max(3, Int(timeout))
        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.includePeerToPeer = true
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
                conn?.stateUpdateHandler = nil
                conn?.cancel()
                if let waitErr = box.lastError() {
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
                    let first = box.recordWait(err)
                    let ns = err as NSError
                    if ns.code == -65570 || (ns.domain == NSPOSIXErrorDomain && ns.code == 1) {
                        timeoutWork.cancel()
                        conn.stateUpdateHandler = nil
                        conn.cancel()
                        box.finish(.unreachable("Accès Réseau local bloqué par iOS (Réglages > OUT > Réseau local)."))
                    } else if first && ns.domain == NSPOSIXErrorDomain && (ns.code == 61 || ns.code == 51 || ns.code == 64 || ns.code == 65) {
                        let work = DispatchWorkItem { [weak conn] in
                            timeoutWork.cancel()
                            conn?.stateUpdateHandler = nil
                            conn?.cancel()
                            box.finish(.unreachable(Self.describe(error: err, host: cleanHost, port: port)))
                        }
                        box.setFast(work)
                        queue.asyncAfter(deadline: .now() + 1.8, execute: work)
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
        let ns = error as NSError
        if ns.code == -65570 || error.localizedDescription.localizedCaseInsensitiveContains("PolicyDenied") {
            return "Accès Réseau local refusé par iOS (activez Réglages > OUT > Réseau local)."
        }
        if ns.domain == NSPOSIXErrorDomain {
            switch ns.code {
            case 61:
                return "Port \(port) fermé ou refusé par \(host) (serveur arrêté ou pare-feu)."
            case 51, 64, 65:
                return "Appareil \(host) introuvable sur le réseau Wi-Fi actuel."
            case 1:
                return "Permission réseau local refusée par iOS."
            default:
                break
            }
        }
        return "\(host):\(port) injoignable (\(error.localizedDescription))."
    }
}
