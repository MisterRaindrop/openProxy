import Foundation
import Network
import NetworkExtension
import OpenProxyCore

@objc(TransparentProxyProvider)
final class TransparentProxyProvider: NETransparentProxyProvider, NEAppProxyUDPFlowHandling {
    private let runtime = RuntimeSnapshotStore()
    private let identities = ProcessIdentityResolver()

    override func startProxy(
        options: [String: Any]? = nil,
        completionHandler: @escaping @Sendable (Error?) -> Void
    ) {
        do {
            guard identities.isAvailable else { throw POSIXError(.ENOSYS) }
            guard let tunnel = protocolConfiguration as? NETunnelProviderProtocol,
                  let data = tunnel.providerConfiguration?["config"] as? Data else {
                throw POSIXError(.EINVAL)
            }
            let config = try ConfigCodec.decode(data)
            let credentials = try (options?["credentials"] as? Data).map {
                try JSONDecoder().decode([CredentialUpdatePayload].self, from: $0)
            } ?? []
            let epoch = (options?["credentialEpoch"] as? NSNumber)?.uint64Value ?? 0
            var signingIDs = Set<String>()
            if let identifier = Bundle.main.bundleIdentifier {
                signingIDs.insert(identifier)
                if identifier.hasSuffix(".extension") {
                    signingIDs.insert(String(identifier.dropLast(".extension".count)))
                }
            }
            let sessionID = try runtime.start(
                config: config, credentials: credentials, epoch: epoch,
                signingIDs: signingIDs, bundlePrefixes: [Bundle.main.bundlePath]
            )
            let writer = SettingsWriter(provider: self)
            runtime.enqueueSettings { [runtime] in
                guard let initial = runtime.snapshot, initial.sessionID == sessionID else {
                    return completionHandler(POSIXError(.ECANCELED))
                }
                do {
                    try await writer.install(udp: initial.needsUDP)
                    completionHandler(runtime.snapshot?.sessionID == sessionID ? nil : POSIXError(.ECANCELED))
                } catch {
                    if let registry = runtime.stop(sessionID: sessionID) {
                        Task { await registry.abortAll(timeout: registry.budget.stopDrainTimeoutSeconds) }
                    }
                    completionHandler(error)
                }
            }
        } catch {
            completionHandler(error)
        }
    }

    // The only use of this Objective-C reference across tasks is installing
    // settings, serialized through RuntimeSnapshotStore.enqueueSettings.
    private struct SettingsWriter: @unchecked Sendable {
        let provider: NETunnelProvider

        func install(udp: Bool) async throws {
            let settings = NETransparentProxyNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
            var rules = [
                NENetworkRule(
                    remoteNetworkEndpoint: nil, remotePrefix: 0, localNetworkEndpoint: nil, localPrefix: 0,
                    protocol: .TCP, direction: .outbound
                )
            ]
            if udp {
                rules.append(NENetworkRule(
                    remoteNetworkEndpoint: nil, remotePrefix: 0, localNetworkEndpoint: nil, localPrefix: 0,
                    protocol: .UDP, direction: .outbound
                ))
            }
            settings.includedNetworkRules = rules
            try await provider.setTunnelNetworkSettings(settings)
        }
    }

    override func handleNewFlow(_ flow: NEAppProxyFlow) -> Bool {
        guard let tcp = flow as? NEAppProxyTCPFlow, let snapshot = runtime.snapshot else { return false }
        let identity = identities.resolve(tcp.metaData)
        let destination = Self.destination(tcp.remoteFlowEndpoint, hostname: tcp.remoteHostname, transport: .tcp)
        let decision = RuleMatcher.evaluate(snapshot: snapshot.routing, identity: identity, destination: destination)
        let session = snapshot.session
        let rule: RuleID
        let outlet: Outlet
        let inspect: Bool
        switch decision.verdict {
        case .passthrough:
            session.registry.recordBypass()
            return false
        case .reject(_, let reason):
            let record = FlowRecord(session, identity, destination, decision, label: "Reject")
            let local = NEFlowByteStream(flow: tcp)
            record.reject(reason) { local.abort(reason) }
            return true
        case .relay(let proxyID, let ruleID):
            (rule, outlet, inspect) = (ruleID, .proxy(proxyID), false)
        case .inspectSNI(let fallbackOutlet, let appRuleID):
            // Flows covered only by a global domain rule share a bounded slot pool.
            (rule, outlet, inspect) = (appRuleID ?? session.id, fallbackOutlet, true)
        }
        guard case .resolved(let process) = identity else { return false }
        let local = NEFlowByteStream(flow: tcp)
        let label = inspect ? "识别域名" : snapshot.label(for: outlet)
        let record = FlowRecord(session, identity, destination, decision, label: label)
        let failure = session.registry.start(
            record.info, app: rule, process: process, abort: { local.abort($0) }
        ) {
            await record.relayTCP(
                local, snapshot: snapshot, process: process, destination: destination,
                initialOutlet: outlet, inspect: inspect
            )
        }
        if let failure { record.reject(failure) { local.abort(failure) } }
        return true
    }

    func handleNewUDPFlow(
        _ flow: NEAppProxyUDPFlow, initialRemoteFlowEndpoint remoteEndpoint: Network.NWEndpoint
    ) -> Bool {
        guard let snapshot = runtime.snapshot, snapshot.needsUDP else { return false }
        let session = snapshot.session
        let identity = identities.resolve(flow.metaData)
        let destination = Self.destination(remoteEndpoint, hostname: flow.remoteHostname, transport: .udp)
        guard case .resolved(let process) = identity, destination.port != 0,
              snapshot.selectsUDP(identity, destination: destination) else {
            session.registry.recordBypass()
            return false
        }
        let decision = RuleMatcher.evaluate(snapshot: snapshot.routing, identity: identity, destination: destination)
        switch decision.verdict {
        case .passthrough, .inspectSNI:
            session.registry.recordBypass()
            return false
        case .reject(_, let reason):
            let record = FlowRecord(session, identity, destination, decision, label: "Reject")
            let relay = UDPFlowRelay(flow: flow, registry: session.registry, id: record.info.id)
            record.reject(reason) { relay.abort(reason) }
        case .relay(let proxyID, let ruleID):
            let endpoint = snapshot.endpoints[proxyID]
            let record = FlowRecord(session, identity, destination, decision, label: endpoint?.name ?? "Unknown")
            let relay = UDPFlowRelay(flow: flow, registry: session.registry, id: record.info.id)
            guard let endpoint else {
                record.reject(.missingProxyReference) { relay.abort(.missingProxyReference) }
                return true
            }
            if session.traffic.isQuotaExceeded(proxyID: proxyID) {
                record.reject(.proxyQuotaExceeded) { relay.abort(.proxyQuotaExceeded) }
                return true
            }
            let credentials = snapshot.credentials[proxyID]
            let failure = session.registry.start(
                record.info, app: ruleID, process: process, abort: { relay.abort($0) }
            ) {
                do {
                    let app = AppTrafficAttribution.resolve(from: process)
                    session.registry.setFlowRouting(record.info.id, proxyID: proxyID, app: app)
                    // Catch a quota crossing between admission and route publication.
                    guard !session.traffic.isQuotaExceeded(proxyID: proxyID) else {
                        throw ProxyFailureReason.proxyQuotaExceeded
                    }
                    try Task.checkCancellation()
                    session.traffic.recordFlowStart(proxyID: proxyID, app: app)
                    try await relay.run(endpoint: endpoint, credentials: credentials)
                    record.log(.proxied)
                } catch {
                    let cancelled = session.registry.cancellationReason(record.info.id)
                    let reason = cancelled ?? (error as? ProxyFailureReason) ?? .udpAssociateFailed
                    relay.abort(reason)
                    // A reset on the upstream ASSOCIATE control stream is a failure.
                    if cancelled == nil, error is NEAppProxyFlowError, FlowTermination.isPeerClose(error) {
                        record.log(.proxied)
                    } else {
                        record.log(.failed, failure: reason)
                    }
                }
            }
            if let failure { record.reject(failure) { relay.abort(failure) } }
        }
        return true
    }

    private static func destination(
        _ endpoint: Network.NWEndpoint, hostname: String?, transport: TransportProtocol
    ) -> DestinationContext {
        var ip: String?
        var name = hostname
        var port: UInt16 = 0
        if case .hostPort(let host, let remotePort) = endpoint {
            port = remotePort.rawValue
            switch host {
            case .ipv4(let address): ip = address.debugDescription
            case .ipv6(let address): ip = address.debugDescription
            case .name(let host, _):
                if name?.isEmpty != false { name = host }
            @unknown default: break
            }
        }
        return DestinationClassifier.classify(remoteIP: ip, remoteHostname: name, port: port, transport: transport)
    }

    private static let maxIPCMessageBytes = 2 * 1024 * 1024

    override func handleAppMessage(
        _ messageData: Data, completionHandler: (@Sendable (Data?) -> Void)? = nil
    ) {
        let reply: @Sendable (IPCResponse) -> Void = { response in
            completionHandler?(try? JSONEncoder().encode(response))
        }
        guard messageData.count <= Self.maxIPCMessageBytes else {
            return reply(.error("Message payload too large"))
        }
        guard let request = try? JSONDecoder().decode(IPCEnvelope.self, from: messageData) else {
            return reply(.error("Invalid request"))
        }
        let writer = SettingsWriter(provider: self)
        Self.respond(to: request, in: runtime, install: { try await writer.install(udp: $0) }, reply: reply)
    }

    static func respond(
        to request: IPCEnvelope, in runtime: RuntimeSnapshotStore,
        install: @escaping @Sendable (Bool) async throws -> Void,
        reply: @escaping @Sendable (IPCResponse) -> Void
    ) {
        guard request.protocolVersion == IPCEnvelope.currentProtocolVersion else {
            return reply(.error("Unsupported protocol version"))
        }
        guard let snapshot = runtime.snapshot else { return reply(.error("Provider stopped")) }
        let session = snapshot.session
        let current = request.sessionID == session.id && request.revision >= snapshot.appliedRevision
        let stale = IPCResponse.error("Session mismatch or stale revision")
        switch request.payload {
        case .hello:
            // A reconnecting app discovers the current session from hello.
            guard current || (request.sessionID == nil && request.revision >= snapshot.appliedRevision) else {
                return reply(stale)
            }
            reply(.health(snapshot.health))
        case .applyConfig:
            runtime.apply(request, install: install, reply: reply)
        case .fetchTrafficUsage:
            guard current else { return reply(stale) }
            reply(.trafficUsage(session.traffic.snapshot(sessionID: session.id)))
        case .syncTrafficBaselines(let baselines):
            guard current else { return reply(stale) }
            let newlyExceeded = session.traffic.syncBaselines(baselines)
            session.abortExceededFlows(newlyExceeded)
            reply(.ack)
        case .fetchConnections(let cursor, let limit):
            guard current else { return reply(stale) }
            let page = session.log.fetch(sinceCursor: cursor, maxEvents: min(500, max(0, limit)))
            reply(.connections(ConnectionSnapshot(
                sessionID: session.id, activeFlows: session.registry.activeFlows, events: page.events,
                nextCursor: page.nextCursor, droppedEventCount: page.droppedCount
            )))
        case .clearHistory:
            guard current else { return reply(stale) }
            session.log.clear()
            reply(.ack)
        case .probeProxy(let endpoint, let update, let host, let port):
            guard current else { return reply(stale) }
            let credentials: ProxyCredentials?
            if let update {
                guard update.proxyID == endpoint.id else { return reply(.error("Credential ID mismatch")) }
                credentials = ProxyCredentials(
                    proxyID: update.proxyID, username: update.username, password: update.password
                )
            } else if snapshot.endpoints[endpoint.id] == endpoint {
                credentials = snapshot.credentials[endpoint.id]
            } else {
                // Never forward cached credentials to an edited probe endpoint.
                credentials = nil
            }
            let failure = session.registry.startProbe {
                let service = ProxyProbeService(dialer: NWConnectionUpstreamDialer(), executor: .systemExtension)
                let report = await service.probe(
                    endpoint: endpoint, credentials: credentials, testHost: host, testPort: port
                )
                reply(.probeReport(report))
            }
            if let failure { reply(.error(failure.userFacingSummary)) }
        }
    }

    override func stopProxy(with reason: NEProviderStopReason, completionHandler: @escaping @Sendable () -> Void) {
        guard let registry = runtime.stop() else { return completionHandler() }
        Task {
            await registry.abortAll(timeout: registry.budget.stopDrainTimeoutSeconds)
            completionHandler()
        }
    }

    override func sleep(completionHandler: @escaping () -> Void) { completionHandler() }
    override func wake() {}
}

private extension RuntimeSnapshotStore.Snapshot {
    func label(for outlet: Outlet) -> String {
        switch outlet {
        case .proxy(let id): endpoints[id]?.name ?? "Unknown"
        case .systemDefault: "Direct"
        case .reject: "Reject"
        }
    }
}

/// Classify only the local open/peek and established relay stages. A proxy
/// returning ECONNRESET during CONNECT is still a failed handshake.
enum FlowTermination {
    static func isPeerClose(_ error: any Error) -> Bool {
        if let flowError = error as? NEAppProxyFlowError {
            switch flowError.code {
            case .aborted, .notConnected, .peerReset: return true
            default: return false
            }
        }
        let code: POSIXErrorCode?
        if case .posix(let value) = error as? NWError {
            code = value
        } else {
            code = (error as? POSIXError)?.code
        }
        switch code {
        case .ECONNRESET, .ECONNABORTED, .EPIPE, .ENOTCONN, .ECANCELED: return true
        default: return false
        }
    }

    static func completed(_ error: any Error, transferred: Bool) -> Bool {
        // NWError comes from the upstream socket. A reset before any business
        // traffic is different from a local NE client abandoning the flow.
        if error is NWError && !transferred { return false }
        if isPeerClose(error) { return true }
        guard transferred else { return false }
        // Generic flow termination after successful writes is not a handshake
        // failure. Keep explicit upstream failures (timeouts, route loss, etc.).
        return error is NEAppProxyFlowError || error is CancellationError
            || (error as? ProxyFailureReason) == .flowClosedUnexpectedly
    }
}

private struct FlowRecord: Sendable {
    let session: RuntimeSnapshotStore.Session
    var info: ActiveFlowInfo
    let signingIdentifier: String?
    var destinationSource: String
    var explanation: String

    init(
        _ session: RuntimeSnapshotStore.Session, _ identity: IdentityResolution,
        _ destination: DestinationContext, _ decision: MatchDecision, label: String
    ) {
        let process: ProcessIdentity?
        if case .resolved(let resolved) = identity { process = resolved } else { process = nil }
        self.session = session
        info = ActiveFlowInfo(
            appName: decision.matchedRuleName ?? process?.signingIdentifier ?? "Unknown",
            processPath: process?.executablePath, transport: destination.transport,
            destination: destination.preferredDialTarget?.displayString ?? "Unknown", outletLabel: label
        )
        signingIdentifier = process?.signingIdentifier
        destinationSource = destination.remoteHostname == nil ? "ip" : "hostname"
        explanation = decision.explanation
    }

    private mutating func resolve(_ destination: DestinationContext, label: String) {
        info = ActiveFlowInfo(
            id: info.id, startedAt: info.startedAt, appName: info.appName, processPath: info.processPath,
            transport: info.transport, destination: destination.preferredDialTarget?.displayString ?? info.destination,
            outletLabel: label
        )
    }

    func reject(_ reason: ProxyFailureReason, close: @escaping @Sendable () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            close()
            logFailure(reason)
        }
    }

    private func logFailure(_ reason: ProxyFailureReason) {
        let rejected = reason == .rejectedByRule || reason == .udpBlockedForQUICFallback
        log(rejected ? .rejected : .failed, failure: reason)
    }

    func relayTCP(
        _ local: NEFlowByteStream, snapshot: RuntimeSnapshotStore.Snapshot,
        process: ProcessIdentity, destination original: DestinationContext,
        initialOutlet: Outlet, inspect: Bool
    ) async {
        let registry = session.registry
        let started = DispatchTime.now()
        func elapsed() -> TimeInterval {
            Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000_000
        }

        var record = self
        var outlet = initialOutlet
        var destination = original
        var client: any ByteStream = local
        var handlingClient = false
        var latency: Int?
        do {
            try Task.checkCancellation()
            if inspect {
                handlingClient = true
                try await local.open()
                let peek = try await FirstPacketStream(local).inspect()
                client = peek.replay
                handlingClient = false
                if let hostname = peek.hostname {
                    destination = DestinationClassifier.classify(
                        remoteIP: original.remoteIP, remoteHostname: hostname, port: original.port, transport: .tcp
                    )
                    record.destinationSource = peek.source
                    let match = RuleMatcher.evaluate(
                        snapshot: snapshot.routing, identity: .resolved(process), destination: destination
                    )
                    record.explanation = match.explanation
                    switch match.verdict {
                    case .passthrough: outlet = .systemDefault
                    case .relay(let proxy, _): outlet = .proxy(proxy)
                    case .reject(_, let reason):
                        record.resolve(destination, label: "Reject")
                        throw reason
                    case .inspectSNI(let fallback, _): outlet = fallback
                    }
                } else {
                    record.explanation = "未识别到域名，使用回退出口"
                }
                record.resolve(destination, label: snapshot.label(for: outlet))
            }

            try Task.checkCancellation()
            let remaining = registry.budget.handshakeTimeoutSeconds - elapsed()
            guard remaining > 0 else { throw ProxyFailureReason.proxyHandshakeTimeout }
            let upstream: any ByteStream
            switch outlet {
            case .reject:
                throw ProxyFailureReason.rejectedByRule
            case .systemDefault:
                // NE already owns this flow. Keep the original socket destination:
                // the plaintext Host/SNI is a routing hint, not a redirect.
                guard let target = original.preferredDialTarget, target.port != 0 else {
                    throw ProxyFailureReason.missingDialTarget
                }
                record.explanation += "，扩展直连原目标"
                upstream = try await NWConnectionUpstreamDialer().dial(DialParameters(
                    host: target.hostString, port: target.port, preferNoProxies: true, timeoutSeconds: remaining
                ))
            case .proxy(let id):
                guard let primary = snapshot.endpoints[id] else { throw ProxyFailureReason.missingProxyReference }
                // Cover the handshake too. A trip on the primary must cancel a
                // pending connect instead of allowing it to proceed to failover.
                registry.setFlowRouting(info.id, proxyID: id, app: nil)
                if session.traffic.isQuotaExceeded(proxyID: id) {
                    throw ProxyFailureReason.proxyQuotaExceeded
                }
                guard let target = destination.preferredDialTarget, target.port != 0 else {
                    throw ProxyFailureReason.missingDialTarget
                }
                if destination.scope == .fakeIP && destination.remoteHostname == nil {
                    throw ProxyFailureReason.fakeIPWithoutHostname
                }
                let backup = primary.fallbackProxyID.flatMap { $0 == id ? nil : snapshot.endpoints[$0] }
                let effectiveBackup: ProxyEndpoint?
                if let candidateBackup = backup, session.traffic.isQuotaExceeded(proxyID: candidateBackup.id) {
                    effectiveBackup = nil
                } else {
                    effectiveBackup = backup
                }
                // FailoverConnector applies its timeout per attempt. Both attempts and any SNI
                // read must fit within the registry's single handshake watchdog.
                let connected = try await FailoverConnector.connectTCP(
                    primary: primary, fallback: effectiveBackup, credentialsFor: { snapshot.credentials[$0] },
                    target: target, dialer: NWConnectionUpstreamDialer(),
                    timeoutSeconds: effectiveBackup == nil ? remaining : remaining / 2,
                    shouldDialFallback: effectiveBackup.map { backupProxy in
                        { @Sendable [traffic = session.traffic, backupID = backupProxy.id] in
                            !traffic.isQuotaExceeded(proxyID: backupID)
                        }
                    }
                )
                upstream = connected.handshake.makeBufferedStream()
                let actualProxyID = connected.proxyID
                let app = AppTrafficAttribution.resolve(from: process)
                registry.setFlowRouting(info.id, proxyID: actualProxyID, app: app)
                if connected.usedFallback {
                    record.resolve(destination, label: connected.proxyName)
                    record.explanation += "，主代理连接失败，已切换至备用代理"
                }
                // Publish before rechecking so a concurrent trip either finds
                // this flow in the registry or is observed here before relay.
                if session.traffic.isQuotaExceeded(proxyID: actualProxyID)
                    || (connected.usedFallback && session.traffic.isQuotaExceeded(proxyID: id)) {
                    upstream.abort()
                    throw ProxyFailureReason.proxyQuotaExceeded
                }
                session.traffic.recordFlowStart(proxyID: actualProxyID, app: app)
            }
            defer { upstream.abort() }
            try Task.checkCancellation()
            handlingClient = true
            if !inspect { try await local.open() }
            try registry.handshakeFinished(info.id, resolvedInfo: record.info)
            latency = Int(elapsed() * 1000)
            _ = try await TCPRelayEngine.relay(local: client, upstream: upstream) { [id = info.id] stats in
                registry.update(id, stats: stats)
            }
            local.finishReading()
            record.log(outlet == .systemDefault ? .systemDefault : .proxied, latency: latency)
        } catch {
            let cancellation = registry.cancellationReason(info.id)
            let reason = cancellation ?? (error as? ProxyFailureReason)
                ?? (handlingClient ? .flowClosedUnexpectedly : .proxyUnreachable)
            local.abort(reason)
            if cancellation == nil, handlingClient,
               FlowTermination.completed(error, transferred: registry.hasTransferredBytes(info.id)) {
                record.log(outlet == .systemDefault ? .systemDefault : .proxied, latency: latency)
            } else {
                record.logFailure(reason)
            }
        }
    }

    func log(_ action: ConnectionAction, failure: ProxyFailureReason? = nil, latency: Int? = nil) {
        _ = session.log.append(ConnectionEventDraft(
            appName: info.appName, signingIdentifier: signingIdentifier, processPath: info.processPath,
            transport: info.transport, destination: info.destination, destinationSource: destinationSource,
            action: action, outletLabel: info.outletLabel, reason: failure?.userFacingSummary ?? explanation,
            failureReason: failure, latencyMs: latency
        ))
    }
}
