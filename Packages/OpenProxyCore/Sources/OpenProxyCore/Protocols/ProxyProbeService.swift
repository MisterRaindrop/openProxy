import Foundation

public struct ProxyProbeService: ProxyProbing {
    private let dialer: any UpstreamDialer
    private let executor: ProbeExecutorSource
    private let handshakeTimeout: Duration

    public init(dialer: any UpstreamDialer, executor: ProbeExecutorSource) {
        self.init(dialer: dialer, executor: executor,
                  handshakeTimeout: .seconds(ResourceBudget().handshakeTimeoutSeconds))
    }

    init(dialer: any UpstreamDialer, executor: ProbeExecutorSource, handshakeTimeout: Duration) {
        self.dialer = dialer
        self.executor = executor
        self.handshakeTimeout = handshakeTimeout
    }

    public func probe(endpoint: ProxyEndpoint, credentials: ProxyCredentials?) async -> ProbeReport {
        await probe(endpoint: endpoint, credentials: credentials, testHost: "example.com")
    }

    public func probe(
        endpoint: ProxyEndpoint,
        credentials: ProxyCredentials?,
        testHost: String = "example.com",
        testPort: UInt16 = 443
    ) async -> ProbeReport {
        let clock = ContinuousClock()
        let start = clock.now
        let stream: any ByteStream
        do {
            try Task.checkCancellation()
            stream = try await dialer.dial(DialParameters(host: endpoint.host, port: endpoint.port))
        } catch {
            return report(endpoint,
                          connect: failure("TCP 连接", start: start, error: error, fallback: .proxyUnreachable),
                          tunnel: ProbeStageResult(name: "TCP 隧道", status: .skipped, detail: "未连接到上游代理"))
        }
        defer { stream.abort() }
        let connect = ProbeStageResult(name: "TCP 连接", status: .passed, latencyMs: elapsed(since: start),
                                       detail: "上游代理端口可达")
        let tunnelStart = clock.now
        let tunnel: ProbeStageResult
        do {
            try Task.checkCancellation()
            try validate(credentials, for: endpoint)
            let target: DialTarget = ProxyIPLiteral(testHost) == nil
                ? .host(testHost, testPort) : .ip(testHost, testPort)
            try await openTunnel(stream, via: endpoint.proto, target: target, credentials: credentials)
            try Task.checkCancellation()
            tunnel = ProbeStageResult(name: "TCP 隧道", status: .passed, latencyMs: elapsed(since: tunnelStart),
                                      detail: "已通过代理连接 \(target.displayString)")
        } catch {
            tunnel = failure("TCP 隧道", start: tunnelStart, error: error, fallback: .proxyProtocolError)
        }
        return report(endpoint, connect: connect, tunnel: tunnel)
    }

    private func validate(_ credentials: ProxyCredentials?, for endpoint: ProxyEndpoint) throws {
        guard let credentials else {
            if endpoint.requiresAuth { throw ProxyFailureReason.missingCredentials }
            return
        }
        guard credentials.proxyID == endpoint.id else { throw ProxyFailureReason.missingCredentials }
        // A DNS name starting with "127." alone is insufficient to establish loopback.
        let local = endpoint.host.lowercased() == "localhost" || ProxyIPLiteral(endpoint.host)?.isLoopback == true
        guard local || endpoint.allowPlaintextRemoteAuth else {
            throw ProxyFailureReason.plaintextRemoteAuthNotAllowed
        }
    }

    private func openTunnel(
        _ stream: any ByteStream,
        via proto: ProxyProtocol,
        target: DialTarget,
        credentials: ProxyCredentials?
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                switch proto {
                case .httpConnect:
                    _ = try await HTTPConnectClient.handshake(stream: stream, target: target, credentials: credentials)
                case .socks5:
                    _ = try await SOCKS5TCPClient.handshake(stream: stream, target: target, credentials: credentials)
                }
            }
            group.addTask {
                try await Task.sleep(for: handshakeTimeout)
                throw ProxyFailureReason.proxyHandshakeTimeout
            }
            // The losing handshake's cancellation handler aborts the stream before the group joins.
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    private func elapsed(since start: ContinuousClock.Instant) -> Int {
        let duration = start.duration(to: .now).components
        return Int(duration.seconds * 1_000 + duration.attoseconds / 1_000_000_000_000_000)
    }

    private func failure(
        _ name: String, start: ContinuousClock.Instant, error: any Error, fallback: ProxyFailureReason
    ) -> ProbeStageResult {
        // Do not expose transport errors, wire responses or credentials in reports.
        let reason = error as? ProxyFailureReason ?? fallback
        return ProbeStageResult(name: name, status: .failed, latencyMs: elapsed(since: start),
                                detail: Task.isCancelled ? "探测已取消" : reason.userFacingSummary)
    }

    private func report(
        _ endpoint: ProxyEndpoint, connect: ProbeStageResult, tunnel: ProbeStageResult
    ) -> ProbeReport {
        let hint = "请使用 Tools/openproxy-probe 单独探测 UDP"
        return ProbeReport(
            executor: executor, proxyName: endpoint.name, tcpConnect: connect, tcpTunnel: tunnel,
            udpAssociate: ProbeStageResult(name: "UDP ASSOCIATE", status: .skipped, detail: hint),
            udpEcho: ProbeStageResult(name: "UDP 回包", status: .skipped, detail: hint)
        )
    }
}
