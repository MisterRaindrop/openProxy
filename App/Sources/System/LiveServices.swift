import Foundation
import OpenProxyCore

public struct LiveBackendServices: Sendable {
    public let tunnel: any TunnelControlling
    public let credentials: any CredentialStoring
    public let config: any ConfigEditing
    public let connections: any ConnectionObserving
    public let prober: any ProxyProbing
    public let launchAtLogin: any LaunchAtLoginControlling
    public let sshTunnels: any SSHTunnelManaging
    public let singBoxTunnels: any SingBoxTunnelManaging
    public let trafficObserver: any TrafficObserving
    public let trafficLedger: any TrafficLedgerStoring
    public let powerAssertion: any PowerAssertionControlling

    public init(
        tunnel: any TunnelControlling, credentials: any CredentialStoring,
        config: any ConfigEditing, connections: any ConnectionObserving,
        prober: any ProxyProbing
    ) {
        self.init(
            tunnel: tunnel, credentials: credentials, config: config, connections: connections,
            prober: prober, launchAtLogin: LaunchAtLoginManager(), sshTunnels: SSHTunnelManager()
        )
    }

    public init(
        tunnel: any TunnelControlling, credentials: any CredentialStoring,
        config: any ConfigEditing, connections: any ConnectionObserving,
        prober: any ProxyProbing, launchAtLogin: any LaunchAtLoginControlling,
        sshTunnels: any SSHTunnelManaging = SSHTunnelManager(),
        singBoxTunnels: any SingBoxTunnelManaging = SingBoxTunnelManager(),
        trafficObserver: (any TrafficObserving)? = nil,
        trafficLedger: any TrafficLedgerStoring = TrafficLedgerStore(),
        powerAssertion: any PowerAssertionControlling = PowerAssertionManager()
    ) {
        self.tunnel = tunnel
        self.credentials = credentials
        self.config = config
        self.connections = connections
        self.prober = prober
        self.launchAtLogin = launchAtLogin
        self.sshTunnels = sshTunnels
        self.singBoxTunnels = singBoxTunnels
        self.trafficObserver = trafficObserver ?? LiveTrafficObserver(tunnel: tunnel as? any TrafficObserving)
        self.trafficLedger = trafficLedger
        self.powerAssertion = powerAssertion
    }
}

public enum LiveServiceFactory {
    public static func make() -> LiveBackendServices {
        let credentials = KeychainCredentialStore()
        let config = ConfigStore()
        let tunnel = TunnelController(credentials: credentials, configStore: config)
        let sshTunnels = SSHTunnelManager()
        let singBoxTunnels = SingBoxTunnelManager(credentials: credentials)
        let powerAssertion = PowerAssertionManager()
        return LiveBackendServices(
            tunnel: tunnel, credentials: credentials, config: config,
            connections: LiveConnectionObserver(tunnel: tunnel),
            prober: LiveProxyProber(tunnel: tunnel),
            launchAtLogin: LaunchAtLoginManager(),
            sshTunnels: sshTunnels,
            singBoxTunnels: singBoxTunnels,
            trafficObserver: LiveTrafficObserver(tunnel: tunnel),
            trafficLedger: TrafficLedgerStore(),
            powerAssertion: powerAssertion
        )
    }
}

struct LiveConnectionObserver: ConnectionObserving {
    let tunnel: TunnelController

    func fetchSnapshot(sinceCursor: UInt64, maxEvents: Int) async throws -> ConnectionSnapshot {
        try await tunnel.fetchSnapshot(sinceCursor: sinceCursor, maxEvents: maxEvents)
    }

    func clearHistory() async throws {
        try await tunnel.clearHistory()
    }
}

struct LiveTrafficObserver: TrafficObserving {
    // Older service initializers can supply a tunnel without traffic support.
    let tunnel: (any TrafficObserving)?

    func fetchTrafficUsage() async throws -> TrafficUsageSnapshot {
        guard let tunnel else { throw CocoaError(.featureUnsupported) }
        return try await tunnel.fetchTrafficUsage()
    }

    func syncTrafficBaselines(_ baselines: [ProxyTrafficBaseline]) async throws {
        guard let tunnel else { throw CocoaError(.featureUnsupported) }
        try await tunnel.syncTrafficBaselines(baselines)
    }
}

struct LiveProxyProber: ProxyProbing {
    let tunnel: TunnelController
    private let local = ProxyProbeService(dialer: NWConnectionUpstreamDialer(), executor: .appProcess)

    func probe(endpoint: ProxyEndpoint, credentials: ProxyCredentials?) async -> ProbeReport {
        do {
            if let report = try await tunnel.probeProxy(endpoint: endpoint, credentials: credentials) {
                return report
            }
            return await local.probe(endpoint: endpoint, credentials: endpoint.isManagedTunnel ? nil : credentials)
        } catch {
            // A failed provider probe must not appear to succeed via the app's network path.
            let detail = error is CancellationError ? "已取消探测" : "未收到有效的扩展探测结果"
            return ProbeReport(
                executor: .systemExtension, proxyName: endpoint.name,
                tcpConnect: ProbeStageResult(name: "TCP 连接", status: .failed, detail: detail),
                tcpTunnel: ProbeStageResult(name: "TCP 隧道", status: .skipped, detail: detail),
                udpAssociate: ProbeStageResult(name: "UDP ASSOCIATE", status: .skipped, detail: detail),
                udpEcho: ProbeStageResult(name: "UDP 回包", status: .skipped, detail: detail)
            )
        }
    }
}
