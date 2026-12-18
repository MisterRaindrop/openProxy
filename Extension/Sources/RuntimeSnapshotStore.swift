import Darwin
import Foundation
import OpenProxyCore
import Synchronization

/// All mutable runtime data belongs to one provider session. A flow pins its
/// selected endpoint and credentials, never a mixture of two config revisions.
final class RuntimeSnapshotStore: Sendable {
    struct Session: Sendable {
        let id = UUID()
        let traffic: SessionTrafficTracker
        let registry: FlowRegistry
        let log = ConnectionLogBuffer()
        let signingIDs: Set<String>
        let bundlePrefixes: [String]

        init(signingIDs: Set<String>, bundlePrefixes: [String]) {
            self.signingIDs = signingIDs
            self.bundlePrefixes = bundlePrefixes
            traffic = SessionTrafficTracker(sessionID: id)
            registry = FlowRegistry(traffic: traffic)
        }

        func abortExceededFlows(_ proxies: Set<ProxyID>) {
            for id in proxies {
                registry.abortFlows(forProxy: id, reason: .proxyQuotaExceeded)
            }
        }
    }

    final class Snapshot: Sendable {
        let session: Session
        private let compiled: Mutex<CompiledRoutingSnapshot>
        var routing: CompiledRoutingSnapshot { compiled.withLock { $0 } }
        fileprivate let proxyPortsByName: [String: Set<UInt16>]
        fileprivate let resolved: Mutex<[String: Set<String>]>
        let needsUDP: Bool
        private let udpApplications: CompiledRoutingSnapshot?
        let endpoints: [ProxyID: ProxyEndpoint]
        let credentialEpoch: UInt64
        let credentials: [ProxyID: ProxyCredentials]
        let missingCredentialProxyIDs: [ProxyID]

        var sessionID: UUID { session.id }
        var appliedRevision: UInt64 { routing.config.revision }

        var health: ProviderHealthInfo {
            let counts = session.registry.counts
            return ProviderHealthInfo(
                sessionID: sessionID, appliedRevision: appliedRevision, credentialEpoch: credentialEpoch,
                missingCredentialProxyIDs: missingCredentialProxyIDs, activeFlowCount: counts.active,
                totalBypassedCount: counts.bypassed
            )
        }

        init(
            session: Session, config: RoutingConfig, updates: [CredentialUpdatePayload],
            epoch: UInt64, previous: Snapshot? = nil
        ) throws {
            guard config.schemaVersion == RoutingConfig.currentSchemaVersion,
                  Set(config.proxies.map(\.id)).count == config.proxies.count,
                  Set(updates.map(\.proxyID)).count == updates.count else {
                throw POSIXError(.EINVAL)
            }
            let endpoints = Dictionary(uniqueKeysWithValues: config.proxies.map { ($0.id, $0) })
            var secrets: [ProxyID: ProxyCredentials] = [:]
            for update in updates {
                guard let proxy = endpoints[update.proxyID], proxy.requiresAuth else { continue }
                if let expected = proxy.username, !expected.isEmpty, expected != update.username { continue }
                secrets[proxy.id] = ProxyCredentials(
                    proxyID: proxy.id, username: update.username, password: update.password
                )
            }
            self.session = session
            self.endpoints = endpoints
            needsUDP = config.hasAnyEnabledUDPRule

            // Core already covers literal IPs with their configured ports.
            var portsByName: [String: Set<UInt16>] = [:]
            func addEndpoint(_ host: String, port: UInt16) {
                let name = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !name.isEmpty, !name.utf8.contains(0),
                      DestinationClassifier.classify(
                          remoteIP: name, remoteHostname: nil, port: port, transport: .tcp
                      ).remoteIP == nil else { return }
                portsByName[name, default: []].insert(port)
            }
            for proxy in config.proxies {
                addEndpoint(proxy.host, port: proxy.port)
                if let ssh = proxy.sshTunnel { addEndpoint(ssh.remoteHost, port: ssh.remotePort) }
                if let hy2 = proxy.hysteria2 { addEndpoint(hy2.serverHost, port: hy2.serverPort) }
                if let vless = proxy.vlessReality { addEndpoint(vless.serverHost, port: vless.serverPort) }
            }
            proxyPortsByName = portsByName

            // Carry DNS answers only for retained hosts. A credential refresh
            // or adding another proxy must not briefly remove loop protection.
            var cached = previous?.resolved.withLock { $0 } ?? [:]
            cached = cached.filter { portsByName[$0.key] != nil }
            for name in portsByName.keys where name == "localhost" || name == "localhost." {
                cached[name] = ["127.0.0.1", "::1"]
            }
            resolved = Mutex(cached)
            compiled = Mutex(Self.compile(
                config: config, session: session, portsByName: portsByName, answers: cached
            ))
            // A global domain rule must never opt an unselected app into UDP.
            // Use Core's own identity matching, including bundle/helper semantics.
            if needsUDP && config.domainRules.contains(where: {
                $0.isEnabled && $0.appRuleID == nil && $0.transport != .tcp
            }) {
                var apps = config
                apps.domainRules = []
                udpApplications = CompiledRoutingSnapshot(config: apps)
            } else {
                udpApplications = nil
            }
            credentialEpoch = epoch
            credentials = secrets
            missingCredentialProxyIDs = config.proxies.compactMap {
                $0.requiresAuth && secrets[$0.id] == nil ? $0.id : nil
            }
        }

        func selectsUDP(_ identity: IdentityResolution, destination: DestinationContext) -> Bool {
            guard needsUDP, case .resolved = identity else { return false }
            guard let udpApplications else { return true }
            let decision = RuleMatcher.evaluate(
                snapshot: udpApplications, identity: identity, destination: destination
            )
            return decision.verdict != .passthrough(.noMatchingRule)
        }

        private static func compile(
            config: RoutingConfig, session: Session,
            portsByName: [String: Set<UInt16>], answers: [String: Set<String>]
        ) -> CompiledRoutingSnapshot {
            var dynamicEndpoints = Set<ResolvedUpstreamEndpoint>()
            for (name, addresses) in answers {
                guard let ports = portsByName[name] else { continue }
                for ip in addresses {
                    for port in ports {
                        dynamicEndpoints.insert(ResolvedUpstreamEndpoint(ip: ip, port: port))
                    }
                }
            }
            return CompiledRoutingSnapshot(
                config: config, selfSigningIdentifiers: session.signingIDs,
                selfBundlePrefixes: session.bundlePrefixes,
                dynamicUpstreamIPs: [], dynamicUpstreamEndpoints: dynamicEndpoints
            )
        }

        fileprivate func updateAddresses(_ answers: [String: Set<String>]) {
            let changed = resolved.withLock {
                guard $0 != answers else { return false }
                $0 = answers
                return true
            }
            guard changed else { return }
            let updated = Self.compile(
                config: routing.config, session: session, portsByName: proxyPortsByName, answers: answers
            )
            compiled.withLock { $0 = updated }
        }
    }

    private let current = Mutex<Snapshot?>(nil)
    private let resolver = DispatchQueue(label: "OpenProxy.upstream-addresses", qos: .utility)
    private let settingsTail = Mutex<Task<Void, Never>?>(nil)

    var snapshot: Snapshot? { current.withLock { $0 } }

    /// Serialize the entire settings operation, including its asynchronous NE
    /// completion. Reads, flow admission and stop never wait for this queue.
    func enqueueSettings(_ operation: @escaping @Sendable () async -> Void) {
        settingsTail.withLock { tail in
            let previous = tail
            tail = Task {
                await previous?.value
                await operation()
            }
        }
    }

    func start(
        config: RoutingConfig, credentials: [CredentialUpdatePayload], epoch: UInt64,
        signingIDs: Set<String>, bundlePrefixes: [String]
    ) throws -> UUID {
        let session = Session(signingIDs: signingIDs, bundlePrefixes: bundlePrefixes)
        let initial = try Snapshot(session: session, config: config, updates: credentials, epoch: epoch)
        let newlyExceeded = session.traffic.updatePolicies(from: config.proxies)
        try current.withLock { value in
            guard value == nil else { throw POSIXError(.EALREADY) }
            value = initial
        }
        session.abortExceededFlows(newlyExceeded)
        refreshAddresses(for: initial)
        return session.id
    }

    /// DNS never runs on an NE callback or under a snapshot lock. Refresh only
    /// while this exact revision is current, and discard removed hosts on apply.
    private func refreshAddresses(for active: Snapshot) {
        guard !active.proxyPortsByName.isEmpty else { return }
        resolver.async { [weak self, weak active] in
            guard let self, let active, snapshot === active else { return }
            var answers = active.resolved.withLock { $0 }
            for name in active.proxyPortsByName.keys {
                guard snapshot === active else { return }
                let addresses = Self.resolve(name)
                if !addresses.isEmpty { answers[name] = addresses }
            }
            active.updateAddresses(answers)
            resolver.asyncAfter(deadline: .now() + 60) { [weak self, weak active] in
                guard let self, let active, snapshot === active else { return }
                refreshAddresses(for: active)
            }
        }
    }

    private static func resolve(_ name: String) -> Set<String> {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var head: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &head) == 0, let first = head else { return [] }
        defer { freeaddrinfo(first) }
        var result = Set<String>()
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        while let entry = head?.pointee {
            if getnameinfo(entry.ai_addr, entry.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                result.insert(DestinationClassifier.normalizeIP(ip))
            }
            head = entry.ai_next
        }
        return result
    }

    /// Detach first so new flows and messages cannot reach an old registry, even
    /// if its workers outlive the drain deadline. A late start failure is scoped.
    func stop(sessionID: UUID? = nil) -> FlowRegistry? {
        let registry = current.withLock { value -> FlowRegistry? in
            guard let active = value, sessionID == nil || sessionID == active.sessionID else { return nil }
            value = nil
            return active.session.registry
        }
        registry?.stopAccepting()
        return registry
    }

    func apply(
        _ envelope: IPCEnvelope, install: @escaping @Sendable (Bool) async throws -> Void,
        reply: @escaping @Sendable (IPCResponse) -> Void
    ) {
        enqueueSettings { [self] in
            reply(await applySerially(envelope, install: install))
        }
    }

    private func applySerially(
        _ envelope: IPCEnvelope, install: @Sendable (Bool) async throws -> Void
    ) async -> IPCResponse {
        guard let previous = snapshot else { return .error("Provider stopped") }
        func result(_ active: Snapshot, _ reason: String? = nil) -> IPCResponse {
            .applyResult(ApplyResult(
                accepted: reason == nil, sessionID: active.sessionID,
                appliedRevision: active.appliedRevision, reason: reason
            ))
        }
        guard envelope.protocolVersion == IPCEnvelope.currentProtocolVersion,
              case let .applyConfig(config, updates, epoch) = envelope.payload,
              envelope.sessionID == previous.sessionID, envelope.revision == config.revision,
              config.ownerUID == previous.routing.config.ownerUID else {
            return result(previous, "Invalid session, revision or owner")
        }
        guard config.revision >= previous.appliedRevision, epoch >= previous.credentialEpoch else {
            return result(previous, "Stale revision or credential epoch")
        }
        // Compile outside the hot-path lock. Every update is an authoritative
        // credential set. Removed endpoints and unavailable secrets are dropped.
        guard let next = try? Snapshot(
            session: previous.session, config: config, updates: updates, epoch: epoch, previous: previous
        ) else { return result(previous, "Invalid configuration") }

        if next.appliedRevision == previous.appliedRevision {
            guard config == previous.routing.config else {
                return result(previous, "Revision already in use")
            }
            if epoch == previous.credentialEpoch, next.credentials != previous.credentials {
                return result(previous, "Credential epoch already in use")
            }
        }
        if previous.needsUDP != next.needsUDP {
            do { try await install(next.needsUDP) }
            catch { return result(previous, "Failed to update network rules") }
        }
        // Publish the new routing only once its quotas are in force. A rejected
        // or superseded revision must never change the live session's policies.
        let newlyExceeded = current.withLock { value -> Set<ProxyID>? in
            guard value === previous else { return nil }
            let exceeded = next.session.traffic.updatePolicies(from: config.proxies)
            value = next
            return exceeded
        }
        guard let newlyExceeded else { return .error("Session changed") }
        next.session.abortExceededFlows(newlyExceeded)
        refreshAddresses(for: next)
        return result(next)
    }
}
