import Foundation
import OpenProxyCore

public struct LiveBackendServices: Sendable {
    public let tunnel: any TunnelControlling
    public let credentials: any CredentialStoring
    public let config: any ConfigEditing
    public let connections: any ConnectionObserving
    public let prober: any ProxyProbing
    public let launchAtLogin: any LaunchAtLoginControlling

    public init(
        tunnel: any TunnelControlling, credentials: any CredentialStoring,
        config: any ConfigEditing, connections: any ConnectionObserving,
        prober: any ProxyProbing
    ) {
        self.init(
            tunnel: tunnel, credentials: credentials, config: config, connections: connections,
            prober: prober, launchAtLogin: LaunchAtLoginManager()
        )
    }

    public init(
        tunnel: any TunnelControlling, credentials: any CredentialStoring,
        config: any ConfigEditing, connections: any ConnectionObserving,
        prober: any ProxyProbing, launchAtLogin: any LaunchAtLoginControlling
    ) {
        self.tunnel = tunnel
        self.credentials = credentials
        self.config = config
        self.connections = connections
        self.prober = prober
        self.launchAtLogin = launchAtLogin
    }
}

public enum LiveServiceFactory {
    public static func make() -> LiveBackendServices {
        let credentials = KeychainCredentialStore()
        let config = ConfigStore()
        let tunnel = TunnelController(credentials: credentials, configStore: config)
        return LiveBackendServices(
            tunnel: tunnel, credentials: credentials, config: config,
            connections: LiveConnectionObserver(tunnel: tunnel),
            prober: LiveProxyProber(tunnel: tunnel),
            launchAtLogin: LaunchAtLoginManager()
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

struct LiveProxyProber: ProxyProbing {
    let tunnel: TunnelController
    private let local = ProxyProbeService(dialer: NWConnectionUpstreamDialer(), executor: .appProcess)

    func probe(endpoint: ProxyEndpoint, credentials: ProxyCredentials?) async -> ProbeReport {
        do {
            if let report = try await tunnel.probeProxy(endpoint: endpoint, credentials: credentials) {
                return report
            }
            return await local.probe(endpoint: endpoint, credentials: credentials)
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
