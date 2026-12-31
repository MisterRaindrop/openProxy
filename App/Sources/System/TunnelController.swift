import Foundation
import NetworkExtension
import OpenProxyCore

actor TunnelController: TunnelControlling, ConnectionObserving, TrafficObserving {
    private enum Phase {
        case stopped, preparing, connecting, connected, stopping
    }

    private enum BridgeError: LocalizedError {
        case busy, timedOut, unexpectedReply, staleRevision, rejected

        var errorDescription: String? {
            switch self {
            case .busy: "透明代理正在切换状态，请稍后重试"
            case .timedOut: "等待透明代理响应超时"
            case .unexpectedReply: "扩展响应与当前会话不匹配"
            case .staleRevision: "配置版本落后于当前会话"
            case .rejected: "系统扩展未接受本次请求"
            }
        }
    }

    private let identifier: String
    private let credentials: any CredentialStoring
    private let configStore: any ConfigEditing
    private var manager: NETransparentProxyManager?
    private var inspected = false
    private var phase: Phase = .stopped
    private var state: TunnelState = .notInstalled
    private var listeners: [UUID: AsyncStream<TunnelState>.Continuation] = [:]
    private var statusTask: Task<Void, Never>?
    private var handshake: Task<Void, Never>?

    // A run spans NE reconnections. A provider session can change within that run.
    private var runID = UUID()
    private var desired: RoutingConfig?
    private var sessionID: UUID?
    // Keep the last confirmed network rules separate from the UI's desired config.
    private var appliedUDPEnabled: Bool?
    private var credentialEpoch: UInt64 = 0
    private var pendingEpoch: UInt64?
    private var startup: AsyncThrowingStream<Void, Error>.Continuation?
    private var pending: [UUID: AsyncThrowingStream<Data, Error>.Continuation] = [:]

    init(credentials: any CredentialStoring, configStore: any ConfigEditing) {
        self.credentials = credentials
        self.configStore = configStore
        identifier = Bundle.main.object(forInfoDictionaryKey: "OpenProxyExtensionBundleIdentifier") as? String
            ?? (Bundle.main.bundleIdentifier ?? "OpenProxy") + ".extension"
    }

    deinit {
        statusTask?.cancel()
        handshake?.cancel()
        for stream in listeners.values { stream.finish() }
    }

    var currentState: TunnelState {
        get async {
            await restoreIfNeeded()
            refreshConnectionStatus()
            return state
        }
    }

    // An IPC operation can observe the disconnect before NEVPNStatusDidChange arrives.
    private func refreshConnectionStatus() {
        guard phase == .connected, let status = manager?.connection.status, status != .connected else { return }
        statusChanged(status, run: runID)
    }

    func stateStream() async -> AsyncStream<TunnelState> {
        await restoreIfNeeded()
        let id = UUID()
        let (stream, continuation) = AsyncStream<TunnelState>.makeStream()
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeListener(id) }
        }
        continuation.yield(state)
        return stream
    }

    private func removeListener(_ id: UUID) {
        listeners[id] = nil
    }

    private func publish(_ next: TunnelState) {
        guard state != next else { return }
        state = next
        for listener in listeners.values { listener.yield(next) }
    }

    private func checkRun(_ id: UUID) throws {
        guard runID == id else { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func existingManager() async throws -> NETransparentProxyManager? {
        let managers = try await NETransparentProxyManager.loadAllFromPreferences()
        return managers.first {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == identifier
        }
    }

    private func restoreIfNeeded() async {
        guard !inspected else { return }
        inspected = true
        let id = runID
        do {
            let existing = try await existingManager()
            try checkRun(id)
            manager = existing
            if let existing, [.connected, .connecting, .reasserting].contains(existing.connection.status) {
                let config = try await configStore.loadConfig()
                try checkRun(id)
                guard config.hasAnyEnabledProxyRule else {
                    emergencyStop()
                    return
                }
                desired = config
                credentialEpoch = config.revision
                publish(.activating)
                try await connect(existing, options: nil, run: id)
            } else {
                try await requestExtension(.inspect, run: id)
            }
        } catch {
            if runID == id { endRun(.error(error.localizedDescription)) }
        }
    }

    private func requestExtension(_ operation: SystemExtensionManager.Operation, run id: UUID) async throws {
        let expectedBuild = operation == .inspect
            ? (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
            : nil
        try await SystemExtensionManager.perform(
            operation,
            identifier: identifier,
            expectedBuildVersion: expectedBuild
        ) { [weak self] state in
            await self?.extensionChanged(state, run: id)
        }
        try checkRun(id)
    }

    private func extensionChanged(_ state: TunnelState, run id: UUID) {
        if runID == id { publish(state) }
    }

    func installAndActivateExtension() async throws {
        guard phase == .stopped else { throw BridgeError.busy }
        inspected = true
        let id = UUID()
        runID = id
        phase = .preparing
        defer { if runID == id { phase = .stopped } }
        try await requestExtension(.activate, run: id)
    }

    func uninstallExtension() async throws {
        inspected = true
        endRun(.activating)
        let id = runID
        phase = .stopping
        defer { if runID == id { phase = .stopped } }
        do {
            let existing = try await existingManager()
            try checkRun(id)
            if let existing {
                existing.connection.stopVPNTunnel()
                try await existing.removeFromPreferences()
                try checkRun(id)
            }
            manager = nil
            try await requestExtension(.deactivate, run: id)
        } catch {
            if runID == id { publish(.error(error.localizedDescription)) }
            throw error
        }
    }

    func startTunnel(config: RoutingConfig) async throws {
        try Task.checkCancellation()
        guard config.hasAnyEnabledProxyRule else {
            emergencyStop()
            return
        }
        refreshConnectionStatus()
        if phase == .connected {
            if case .connected(let applied, _) = state, applied >= config.revision { return }
            guard try await applyConfig(config).accepted else { throw BridgeError.rejected }
            return
        }
        guard phase == .stopped else { throw BridgeError.busy }
        inspected = true
        let id = UUID()
        runID = id
        phase = .preparing
        publish(.activating)
        var config = config
        config.ownerUID = getuid()
        desired = config
        credentialEpoch = config.revision

        do {
            let existing = try await existingManager()
            try checkRun(id)
            let manager = existing ?? NETransparentProxyManager()
            self.manager = manager
            try await manager.loadFromPreferences()
            try checkRun(id)
            switch manager.connection.status {
            case .connected, .connecting, .reasserting:
                try await connect(manager, options: nil, run: id)
                return
            case .disconnecting:
                throw BridgeError.busy
            default:
                break
            }

            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = identifier
            proto.serverAddress = "OpenProxy"
            // Only ordinary proxy credentials go in startup options. Managed secrets stay in the app.
            proto.providerConfiguration = ["config": try ConfigStore.encode(config.redactedForExtension())]
            if existing == nil || !manager.isEnabled { publish(.needsVPNPermission) }
            manager.protocolConfiguration = proto
            manager.localizedDescription = "OpenProxy"
            manager.isOnDemandEnabled = false
            manager.isEnabled = true
            try await manager.saveToPreferences()
            try checkRun(id)
            publish(.activating)
            try await manager.loadFromPreferences()
            try checkRun(id)

            let updates = try await credentialUpdates(for: config)
            try checkRun(id)
            let options = ["credentials": try JSONEncoder().encode(updates) as NSData,
                           "credentialEpoch": NSNumber(value: credentialEpoch)]
            try await connect(manager, options: options, run: id)
        } catch {
            if runID == id {
                // Keep the reconnect action available after a failed start.
                endRun(state == .needsVPNPermission ? .needsVPNPermission : .stopped)
            }
            if error as? TunnelControlError == .stopped {
                throw TunnelControlError.disconnectedDuringStartup
            }
            throw error
        }
    }

    // Run synchronous Security calls away from the actor so a locked keychain cannot block stop.
    private nonisolated func credentialUpdates(for config: RoutingConfig) async throws -> [CredentialUpdatePayload] {
        // A fallbackProxyID points into this same list, even when no rule names it directly.
        // Match RoutingConfig.proxy(id:) by using only the first endpoint for each ID.
        var seen = Set<ProxyID>()
        return try config.proxies.compactMap { endpoint in
            try Task.checkCancellation()
            guard seen.insert(endpoint.id).inserted,
                  !endpoint.isManagedTunnel,
                  let key = endpoint.credentialKey, !key.isEmpty,
                  let password = try credentials.loadPassword(forKey: key) else { return nil }
            return CredentialUpdatePayload(proxyID: endpoint.id, username: endpoint.username ?? "", password: password)
        }
    }

    private func connect(
        _ manager: NETransparentProxyManager, options: [String: NSObject]?, run id: UUID
    ) async throws {
        phase = .connecting
        let ready = AsyncThrowingStream<Void, Error>.makeStream()
        startup = ready.continuation
        let connection = manager.connection
        let source = ObjectIdentifier(connection)
        let changes = NotificationCenter.default.notifications(named: .NEVPNStatusDidChange)
            .compactMap { note -> NEVPNStatus? in
                guard let vpn = note.object as? NEVPNConnection,
                      ObjectIdentifier(vpn) == source else { return nil }
                return vpn.status
            }
        statusTask = Task { [weak self] in
            for await status in changes {
                guard !Task.isCancelled else { return }
                await self?.statusChanged(status, run: id)
            }
        }
        if let options {
            try connection.startVPNTunnel(options: options)
        }
        // Cover an already running provider and a transition during observer registration.
        let status = connection.status
        if status == .connected || options == nil {
            statusChanged(status, run: id)
        }
        try await Self.receive(ready, timeout: .seconds(30))
        try checkRun(id)
    }

    private func statusChanged(_ status: NEVPNStatus, run id: UUID) {
        guard runID == id, manager?.connection.status == status else { return }
        switch status {
        case .connected:
            guard phase == .connecting else { return }
            phase = .connected
            handshake = Task { await self.connected(run: id) }
        case .connecting, .reasserting:
            phase = .connecting
            invalidateSession()
            publish(.activating)
        case .disconnecting, .disconnected, .invalid:
            endRun(.stopped, stopConnection: false)
        @unknown default:
            endRun(.error("未知的网络扩展连接状态"))
        }
    }

    private func connected(run id: UUID) async {
        do {
            try checkRun(id)
            // Rules may have changed while macOS was presenting a permission sheet.
            let latest = try await configStore.loadConfig()
            try checkRun(id)
            if latest.revision > (desired?.revision ?? 0) { desired = latest }
            guard desired?.hasAnyEnabledProxyRule == true else {
                emergencyStop()
                return
            }
            _ = try await reconcile()
            startup?.yield(())
            startup?.finish()
            startup = nil
        } catch {
            if !Task.isCancelled, runID == id, phase == .connected {
                startup?.finish(throwing: error)
                endRun(startup == nil ? .error(error.localizedDescription) : .stopped)
            }
        }
    }

    private func invalidateSession() {
        handshake?.cancel()
        handshake = nil
        pendingEpoch = nil
        sessionID = nil
        appliedUDPEnabled = nil
        for reply in pending.values { reply.finish(throwing: TunnelControlError.stopped) }
        pending.removeAll()
    }

    private func endRun(_ next: TunnelState, stopConnection: Bool = true) {
        phase = .stopping
        runID = UUID()
        statusTask?.cancel()
        statusTask = nil
        if stopConnection { manager?.connection.stopVPNTunnel() }
        invalidateSession()
        startup?.finish(throwing: TunnelControlError.stopped)
        startup = nil
        desired = nil
        phase = .stopped
        publish(next)
    }

    func stopTunnel() async throws {
        inspected = true
        endRun(.stopped)
        if manager == nil { try await stopUnloadedManager(run: runID) }
    }

    // A quit or emergency stop can race the UI's first load of NE preferences.
    private func stopUnloadedManager(run id: UUID) async throws {
        let existing = try await existingManager()
        try checkRun(id)
        existing?.connection.stopVPNTunnel()
    }

    func emergencyStop() {
        inspected = true
        endRun(.stopped)
        if manager == nil {
            Task { [runID] in try? await self.stopUnloadedManager(run: runID) }
        }
    }

    // No heartbeat. All IPC, even hello and diagnostic requests, passes this one gate.
    private func send(_ payload: IPCRequest, timeout: Duration = .seconds(5)) async throws -> IPCResponse {
        try Task.checkCancellation()
        guard phase == .connected,
              let session = manager?.connection as? NETunnelProviderSession,
              session.status == .connected, let desired else { throw TunnelControlError.stopped }
        let target: UUID?
        if case .hello = payload {
            target = nil // Discover the provider's identity after a restart.
        } else {
            guard let sessionID else { throw BridgeError.busy }
            target = sessionID
        }
        let envelope = IPCEnvelope(sessionID: target, revision: desired.revision, payload: payload)
        let data = try JSONEncoder().encode(envelope)
        let id = runID
        let response = AsyncThrowingStream<Data, Error>.makeStream()
        pending[envelope.requestID] = response.continuation
        defer { pending[envelope.requestID] = nil }
        try session.sendProviderMessage(data) { [reply = response.continuation] data in
            if let data {
                reply.yield(data)
                reply.finish()
            } else {
                reply.finish(throwing: BridgeError.unexpectedReply)
            }
        }
        let bytes = try await Self.receive(response, timeout: timeout)
        try checkRun(id)
        guard phase == .connected, session.status == .connected,
              target == nil || sessionID == target else { throw TunnelControlError.stopped }
        let result = try JSONDecoder().decode(IPCResponse.self, from: bytes)
        if case .error = result { throw BridgeError.rejected }
        return result
    }

    private static func receive<Value: Sendable>(
        _ channel: (stream: AsyncThrowingStream<Value, Error>,
                    continuation: AsyncThrowingStream<Value, Error>.Continuation),
        timeout: Duration
    ) async throws -> Value {
        let timer = Task {
            try await Task.sleep(for: timeout)
            channel.continuation.finish(throwing: BridgeError.timedOut)
        }
        defer { timer.cancel() }
        for try await value in channel.stream { return value }
        throw CancellationError()
    }

    private func hello() async throws -> ProviderHealthInfo {
        guard let config = desired else { throw TunnelControlError.stopped }
        let epoch = credentialEpoch
        let request = IPCRequest.hello(desiredRevision: config.revision, credentialEpoch: epoch)
        guard case .health(let health) = try await send(request) else { throw BridgeError.unexpectedReply }
        guard desired?.revision == config.revision, credentialEpoch == epoch else { throw BridgeError.busy }
        return health
    }

    func fetchHealth() async throws -> ProviderHealthInfo {
        guard phase == .connected else { throw TunnelControlError.stopped }
        guard startup == nil, pendingEpoch == nil else { throw BridgeError.busy }
        return try await reconcile()
    }

    private func needsNetworkRuleUpdate(_ config: RoutingConfig) -> Bool {
        guard let appliedUDPEnabled else { return false }
        return appliedUDPEnabled != config.hasAnyEnabledUDPRule
    }

    private func reconcile() async throws -> ProviderHealthInfo {
        guard let config = desired else { throw TunnelControlError.stopped }
        let health = try await hello()
        guard health.appliedRevision <= config.revision else { throw BridgeError.staleRevision }
        let changed = sessionID != nil && sessionID != health.sessionID
        if changed { appliedUDPEnabled = nil }
        sessionID = health.sessionID
        if changed || needsNetworkRuleUpdate(config)
            || health.appliedRevision != config.revision || health.credentialEpoch != credentialEpoch
            || !health.missingCredentialProxyIDs.isEmpty {
            credentialEpoch = max(credentialEpoch, health.credentialEpoch)
            let (result, updated) = try await push(config)
            guard result.accepted, let updated else { throw BridgeError.rejected }
            return updated
        }
        // A matching initial hello confirms the provider's startup snapshot.
        appliedUDPEnabled = config.hasAnyEnabledUDPRule
        publishHealth(health)
        return health
    }

    private func publishHealth(_ health: ProviderHealthInfo) {
        if health.missingCredentialProxyIDs.isEmpty {
            publish(.connected(appliedRevision: health.appliedRevision, sessionID: health.sessionID))
        } else {
            publish(.missingCredentials(proxyIDs: health.missingCredentialProxyIDs))
        }
    }

    func applyConfig(_ config: RoutingConfig) async throws -> ApplyResult {
        guard config.revision >= (desired?.revision ?? 0) else { throw BridgeError.staleRevision }
        guard config.hasAnyEnabledProxyRule else {
            let previous = sessionID ?? runID
            emergencyStop()
            return ApplyResult(accepted: true, sessionID: previous, appliedRevision: config.revision,
                               reason: "无启用规则，已自动停用")
        }
        guard phase == .connected, sessionID != nil else { throw TunnelControlError.stopped }
        var config = config
        config.ownerUID = getuid()
        if let desired, desired.revision == config.revision, desired != config {
            throw BridgeError.staleRevision
        }
        desired = config
        return try await push(config).0
    }

    // Each push replaces the complete credential set, including deletions at the same revision.
    private func push(_ config: RoutingConfig) async throws -> (ApplyResult, ProviderHealthInfo?) {
        guard let target = sessionID, credentialEpoch < UInt64.max else { throw BridgeError.rejected }
        let id = runID
        credentialEpoch += 1
        let epoch = credentialEpoch
        pendingEpoch = epoch
        defer {
            if id == runID, pendingEpoch == epoch { pendingEpoch = nil }
        }
        let updates = try await credentialUpdates(for: config)
        try checkRun(id)
        guard epoch == credentialEpoch, sessionID == target else { throw BridgeError.busy }
        let payload = IPCRequest.applyConfig(
            config: config.redactedForExtension(), credentials: updates, credentialEpoch: epoch
        )
        // applyConfig is the provider's signal to reinstall NENetworkRules. Allow time for
        // macOS on a mode change or when resyncing an unknown snapshot after reconnect.
        // Keep the last confirmed mode until both the apply reply and hello agree.
        let mayInstallRules = appliedUDPEnabled == nil || needsNetworkRuleUpdate(config)
        let timeout: Duration = mayInstallRules ? .seconds(20) : .seconds(5)
        guard case .applyResult(let result) = try await send(payload, timeout: timeout), result.sessionID == target,
              credentialEpoch == epoch else { throw BridgeError.unexpectedReply }
        guard result.accepted else { return (result, nil) }
        guard result.appliedRevision == config.revision else { throw BridgeError.unexpectedReply }
        let health = try await hello()
        guard health.sessionID == target, health.appliedRevision == config.revision,
              health.credentialEpoch == epoch else { throw BridgeError.unexpectedReply }
        appliedUDPEnabled = config.hasAnyEnabledUDPRule
        publishHealth(health)
        return (result, health)
    }

    func fetchSnapshot(sinceCursor: UInt64, maxEvents: Int) async throws -> ConnectionSnapshot {
        let request = IPCRequest.fetchConnections(sinceCursor: sinceCursor, maxEvents: min(500, max(0, maxEvents)))
        guard case .connections(let snapshot) = try await send(request),
              snapshot.sessionID == sessionID else { throw BridgeError.unexpectedReply }
        return snapshot
    }

    func clearHistory() async throws {
        guard case .ack = try await send(.clearHistory) else { throw BridgeError.unexpectedReply }
    }

    func fetchTrafficUsage() async throws -> TrafficUsageSnapshot {
        guard case .trafficUsage(let snapshot) = try await send(.fetchTrafficUsage),
              snapshot.sessionID == sessionID else { throw BridgeError.unexpectedReply }
        return snapshot
    }

    func syncTrafficBaselines(_ baselines: [ProxyTrafficBaseline]) async throws {
        guard case .ack = try await send(.syncTrafficBaselines(baselines)) else {
            throw BridgeError.unexpectedReply
        }
    }

    /// Only absence of a running extension permits a probe in the app process.
    func probeProxy(endpoint: ProxyEndpoint, credentials: ProxyCredentials?) async throws -> ProbeReport? {
        await restoreIfNeeded()
        guard phase == .connected, manager?.connection.status == .connected else { return nil }
        let update = endpoint.isManagedTunnel ? nil : credentials.map {
            CredentialUpdatePayload(proxyID: $0.proxyID, username: $0.username, password: $0.password)
        }
        let request = IPCRequest.probeProxy(
            endpoint: endpoint.redactedForExtension(), credentials: update, testHost: "example.com", testPort: 443
        )
        guard case .probeReport(let report) = try await send(request, timeout: .seconds(20)),
              report.executor == .systemExtension else { throw BridgeError.unexpectedReply }
        return report
    }
}
