import Foundation
import Network

final class NetworkEnvironment {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.remoteeverything.network")
    private var generation = 0
    private var satisfied = true
    private var currentTransport = "unknown"
    private var isVpn = false
    private var started = false

    var onPathChange: (() -> Void)?

    /// The cache key. Read and written on the main thread only.
    var key: String {
        "network-\(generation)-\(satisfied ? "up" : "down")"
    }

    var isOffline: Bool { !satisfied }

    func describe() -> String {
        guard satisfied else { return "offline" }
        let internet = "✓"
        let vpnMark = isVpn ? "✓" : "✗"
        return "\(currentTransport) · internet \(internet) · vpn \(vpnMark)"
    }

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let transport: String
            if path.usesInterfaceType(.wifi) {
                transport = "wifi"
            } else if path.usesInterfaceType(.cellular) {
                transport = "cellular"
            } else if path.usesInterfaceType(.wiredEthernet) {
                transport = "ethernet"
            } else {
                transport = "other"
            }
            let vpn = path.availableInterfaces.contains {
                $0.name.hasPrefix("utun") || $0.name.hasPrefix("ppp") || $0.name.hasPrefix("ipsec")
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.generation += 1
                self.satisfied = satisfied
                self.currentTransport = transport
                self.isVpn = vpn
                self.onPathChange?()
            }
        }
        monitor.start(queue: queue)
    }
}

typealias NetworkMonitor = NetworkEnvironment
