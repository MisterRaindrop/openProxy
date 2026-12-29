import Foundation
import Synchronization

/// Fault-injectable fake services enabling SwiftUI previews and unit tests
/// to verify every UI state without requiring a signed System Extension.
public actor FakeTunnelController: TunnelControlling {
    private var state: TunnelState
    private var sessionID = UUID()
    private var appliedRevision: UInt64 = 1
    private var continuations: [UUID: AsyncStream<TunnelState>.Continuation] = [:]
    public var simulatedDelayNanoseconds: UInt64 = 120_000_000
    public var injectedApplyError: Error?

    public init(initialState: TunnelState = .connected(appliedRevision: 1, sessionID: UUID())) {
        self.state = initialState
        if case .connected(let rev, let sid) = initialState {
            self.appliedRevision = rev
            self.sessionID = sid
        }
    }

    public var currentState: TunnelState { state }

    public func stateStream() -> AsyncStream<TunnelState> {
        let id = UUID()
        return AsyncStream { continuation in
            continuation.yield(state)
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }

    public func setState(_ newState: TunnelState) {
        self.state = newState
        for c in continuations.values {
            c.yield(newState)
        }
    }

    public func installAndActivateExtension() async throws {
        setState(.activating)
        try? await Task.sleep(nanoseconds: simulatedDelayNanoseconds)
        setState(.stopped)
    }

    public func startTunnel(config: RoutingConfig) async throws {
        setState(.activating)
        try? await Task.sleep(nanoseconds: simulatedDelayNanoseconds)
        sessionID = UUID()
        appliedRevision = config.revision
        setState(.connected(appliedRevision: appliedRevision, sessionID: sessionID))
    }

    public func applyConfig(_ config: RoutingConfig) async throws -> ApplyResult {
        if let err = injectedApplyError { throw err }
        if !config.hasAnyEnabledProxyRule {
            setState(.stopped)
            return ApplyResult(accepted: true, sessionID: sessionID, appliedRevision: config.revision, reason: "无启用规则，已自动停用")
        }
        appliedRevision = config.revision
        if !state.isRunning {
            sessionID = UUID()
        }
        setState(.connected(appliedRevision: appliedRevision, sessionID: sessionID))
        return ApplyResult(accepted: true, sessionID: sessionID, appliedRevision: appliedRevision)
    }

    public func stopTunnel() async throws {
        setState(.stopped)
    }

    public func emergencyStop() async {
        setState(.stopped)
    }

    public func uninstallExtension() async throws {
        setState(.notInstalled)
    }

    public func fetchHealth() async throws -> ProviderHealthInfo {
        ProviderHealthInfo(
            sessionID: sessionID,
            appliedRevision: appliedRevision,
            credentialEpoch: 1,
            missingCredentialProxyIDs: [],
            activeFlowCount: state.isRunning ? 2 : 0,
            totalBypassedCount: 418
        )
    }
}

public final class FakeCredentialStore: CredentialStoring, @unchecked Sendable {
    private let storage = Mutex<[String: String]>([:])

    public init() {}

    public func savePassword(_ password: String, forKey key: String) throws {
        storage.withLock { $0[key] = password }
    }

    public func loadPassword(forKey key: String) throws -> String? {
        storage.withLock { $0[key] }
    }

    public func deletePassword(forKey key: String) throws {
        storage.withLock { _ = $0.removeValue(forKey: key) }
    }
}

public struct FakeAppDiscovery: AppDiscovering {
    public init() {}

    public func inspectApplication(at url: URL) throws -> DiscoveredApp {
        let name = url.deletingPathExtension().lastPathComponent
        let normalized = PathNormalizer.normalize(url.path, resolveSymlinks: false)
        let isCustom = !normalized.hasPrefix("/Applications/")
        return DiscoveredApp(
            displayName: name.isEmpty ? "Unknown App" : name,
            bundleIdentifier: "app.local.\(name.lowercased().replacingOccurrences(of: " ", with: ""))",
            signingIdentifier: "app.local.\(name.lowercased().replacingOccurrences(of: " ", with: ""))",
            bundlePath: normalized.hasSuffix(".app") ? normalized : nil,
            executablePath: normalized.hasSuffix(".app") ? "\(normalized)/Contents/MacOS/\(name)" : normalized,
            isRunning: false,
            runningPID: nil,
            isCustomPath: isCustom,
            isTranslocated: PathNormalizer.isAppTranslocated(normalized)
        )
    }

    public func listRunningApplications() async -> [DiscoveredApp] {
        [
            DiscoveredApp(
                displayName: "ExampleApp",
                bundleIdentifier: "com.example.app",
                signingIdentifier: "com.example.app",
                bundlePath: "~/Applications/ExampleApp.app",
                executablePath: "~/Applications/ExampleApp.app/Contents/MacOS/ExampleApp",
                isRunning: true,
                runningPID: 4201,
                isCustomPath: true
            ),
            DiscoveredApp(
                displayName: "Safari",
                bundleIdentifier: "com.apple.Safari",
                signingIdentifier: "com.apple.Safari",
                bundlePath: "/Applications/Safari.app",
                executablePath: "/Applications/Safari.app/Contents/MacOS/Safari",
                isRunning: true,
                runningPID: 3102,
                isCustomPath: false
            ),
            DiscoveredApp(
                displayName: "Terminal",
                bundleIdentifier: "com.apple.Terminal",
                signingIdentifier: "com.apple.Terminal",
                bundlePath: "/System/Applications/Utilities/Terminal.app",
                executablePath: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
                isRunning: true,
                runningPID: 2811,
                isCustomPath: false
            )
        ]
    }

    public func listInstalledApplications() async -> [DiscoveredApp] {
        await listRunningApplications() + [
            DiscoveredApp(
                displayName: "ExampleBrowser",
                bundleIdentifier: "com.example.browser",
                signingIdentifier: "com.example.browser",
                bundlePath: "/Applications/ExampleBrowser.app",
                executablePath: "/Applications/ExampleBrowser.app/Contents/MacOS/ExampleBrowser",
                isRunning: false,
                isCustomPath: false
            )
        ]
    }

    public func relaunchApplication(bundlePath: String?, bundleIdentifier: String?, runningPID: Int32?) async throws {}
}

public struct FakeProxyProber: ProxyProbing {
    public init() {}

    public func probe(endpoint: ProxyEndpoint, credentials: ProxyCredentials?) async -> ProbeReport {
        try? await Task.sleep(nanoseconds: 250_000_000)
        return ProbeReport(
            executor: .appProcess,
            proxyName: endpoint.name,
            tcpConnect: ProbeStageResult(name: "TCP Connect", status: .passed, latencyMs: 18, detail: "Connected to \(endpoint.host):\(endpoint.port)"),
            tcpTunnel: ProbeStageResult(name: "TCP Tunnel", status: .passed, latencyMs: 136, detail: "Established tunnel via \(endpoint.proto.rawValue)"),
            udpAssociate: ProbeStageResult(
                name: "SOCKS5 UDP ASSOCIATE",
                status: .skipped,
                detail: "Use Tools/openproxy-probe to verify upstream SOCKS5 UDP independently"
            ),
            udpEcho: ProbeStageResult(
                name: "UDP Round-Trip",
                status: .skipped,
                detail: "Verified via standalone openproxy-probe tool"
            )
        )
    }
}

public actor FakeConnectionObserver: ConnectionObserving {
    private let sessionID = UUID()
    private var events: [ConnectionEvent]
    private var activeFlows: [ActiveFlowInfo]

    public init() {
        self.activeFlows = [
            ActiveFlowInfo(
                appName: "ExampleApp",
                processPath: "~/Applications/ExampleApp.app/Contents/MacOS/ExampleApp",
                transport: .tcp,
                destination: "api.example.com:443",
                outletLabel: "Local SOCKS5",
                bytesUp: 48_120,
                bytesDown: 192_400
            )
        ]
        self.events = [
            ConnectionEvent(
                sequence: 1,
                appName: "ExampleApp",
                signingIdentifier: "com.example.app",
                processPath: "~/Applications/ExampleApp.app/Contents/MacOS/ExampleApp",
                transport: .tcp,
                destination: "api.example.com:443",
                destinationSource: "remoteHostname",
                action: .proxied,
                outletLabel: "Local SOCKS5",
                reason: "Matched app rule ExampleApp → Local SOCKS5",
                latencyMs: 132
            ),
            ConnectionEvent(
                sequence: 2,
                appName: "Safari",
                signingIdentifier: "com.apple.Safari",
                processPath: "/Applications/Safari.app/Contents/MacOS/Safari",
                transport: .tcp,
                destination: "example.org:443",
                destinationSource: "remoteHostname",
                action: .systemDefault,
                outletLabel: "System Default",
                reason: "No rule matched → system default path"
            )
        ]
    }

    public func fetchSnapshot(sinceCursor: UInt64, maxEvents: Int) async throws -> ConnectionSnapshot {
        let filtered = events.filter { $0.sequence > sinceCursor }.prefix(maxEvents)
        let next = events.map(\.sequence).max() ?? sinceCursor
        return ConnectionSnapshot(
            sessionID: sessionID,
            activeFlows: activeFlows,
            events: Array(filtered),
            nextCursor: next,
            droppedEventCount: 0
        )
    }

    public func clearHistory() async throws {
        events.removeAll()
    }
}

public actor FakeTrafficObserver: TrafficObserving {
    private var snapshot: TrafficUsageSnapshot
    public private(set) var baselines: [ProxyTrafficBaseline] = []

    public init(initialSnapshot: TrafficUsageSnapshot? = nil) {
        self.snapshot = initialSnapshot ?? Self.previewSnapshot()
    }

    public func setSnapshot(_ snapshot: TrafficUsageSnapshot) {
        self.snapshot = snapshot
    }

    public func fetchTrafficUsage() async throws -> TrafficUsageSnapshot {
        snapshot
    }

    public func syncTrafficBaselines(_ baselines: [ProxyTrafficBaseline]) async throws {
        self.baselines = baselines
    }

    private static func previewSnapshot() -> TrafficUsageSnapshot {
        let safari = AppTrafficRecord(
            id: "com.apple.Safari",
            displayName: "Safari",
            bundlePath: "/Applications/Safari.app",
            bytesUp: 86_400_000,
            bytesDown: 1_824_000_000,
            flowCount: 1_205
        )
        let example = AppTrafficRecord(
            id: "com.example.app",
            displayName: "ExampleApp",
            bundlePath: "~/Applications/ExampleApp.app",
            bytesUp: 24_120_000,
            bytesDown: 192_400_000,
            flowCount: 318
        )
        let curl = AppTrafficRecord(
            id: "/usr/bin/curl",
            displayName: "curl",
            processPath: "/usr/bin/curl",
            bytesUp: 12_840,
            bytesDown: 42_300_000,
            flowCount: 7
        )
        return TrafficUsageSnapshot(sessionID: UUID(), proxies: [
            ProxySessionTraffic(
                proxyID: FakeConfigEditor.defaultProxyID,
                bytesUp: safari.bytesUp + example.bytesUp,
                bytesDown: safari.bytesDown + example.bytesDown,
                flowCount: safari.flowCount + example.flowCount,
                apps: [safari, example]
            ),
            ProxySessionTraffic(
                proxyID: FakeConfigEditor.backupProxyID,
                bytesUp: curl.bytesUp,
                bytesDown: curl.bytesDown,
                flowCount: curl.flowCount,
                apps: [curl]
            )
        ])
    }
}

public actor FakeTrafficLedgerStore: TrafficLedgerStoring {
    private var ledger: TrafficLedger

    public init(initialLedger: TrafficLedger = TrafficLedger()) {
        self.ledger = initialLedger
    }

    public func loadLedger() async throws -> TrafficLedger {
        ledger
    }

    public func saveLedger(_ ledger: TrafficLedger) async throws {
        self.ledger = ledger
    }
}

public actor FakeConfigEditor: ConfigEditing {
    // Keep the preview rules and traffic snapshots keyed to the same proxies.
    fileprivate static let defaultProxyID = UUID()
    fileprivate static let backupProxyID = UUID()
    private var config: RoutingConfig

    public init(initialConfig: RoutingConfig? = nil) {
        if let initialConfig {
            self.config = initialConfig
        } else {
            let backupProxy = ProxyEndpoint(
                id: Self.backupProxyID,
                name: "Backup HTTP",
                proto: .httpConnect,
                host: "127.0.0.1",
                port: 8080,
                isDefault: false
            )
            let defaultProxy = ProxyEndpoint(
                id: Self.defaultProxyID,
                name: "Local SOCKS5",
                proto: .socks5,
                host: "127.0.0.1",
                port: 7890,
                isDefault: true,
                fallbackProxyID: backupProxy.id
            )
            let safariRule = AppRule(
                displayName: "Safari",
                target: .bundlePrefix(
                    bundlePath: "/Applications/Safari.app",
                    bundleIdentifier: "com.apple.Safari",
                    signingIdentifier: "com.apple.Safari"
                ),
                outlet: .proxy(defaultProxy.id),
                protocolPolicy: .blockUDP443,
                isEnabled: true,
                isCustomPath: false
            )
            let exampleRule = AppRule(
                displayName: "ExampleApp",
                target: .bundlePrefix(
                    bundlePath: "~/Applications/ExampleApp.app",
                    bundleIdentifier: "com.example.app",
                    signingIdentifier: "com.example.app"
                ),
                outlet: .proxy(defaultProxy.id),
                protocolPolicy: .tcpAndUDP,
                isEnabled: true,
                isCustomPath: true
            )
            let cliRule = AppRule(
                displayName: "curl",
                target: .executablePath(
                    path: "/usr/bin/curl",
                    signingIdentifier: "com.apple.curl"
                ),
                outlet: .proxy(backupProxy.id),
                protocolPolicy: .tcpOnly,
                isEnabled: true,
                isCustomPath: true
            )
            let domainRule = DomainRule(
                name: "Example API",
                appRuleID: safariRule.id,
                hostPatterns: ["*.example.com", "api.example.org"],
                ports: [443],
                transport: .tcp,
                outlet: .proxy(defaultProxy.id),
                isEnabled: true
            )
            self.config = RoutingConfig(
                revision: 1,
                ownerUID: getuid(),
                isMasterEnabled: true,
                proxies: [defaultProxy, backupProxy],
                appRules: [safariRule, exampleRule, cliRule],
                domainRules: [domainRule]
            )
        }
    }

    public func loadConfig() async throws -> RoutingConfig {
        config
    }

    public func saveConfig(_ config: RoutingConfig) async throws -> RoutingConfig {
        var next = config
        next.revision = max(self.config.revision + 1, config.revision)
        self.config = next
        return next
    }
}

public final class FakeLaunchAtLoginController: LaunchAtLoginControlling, @unchecked Sendable {
    private let state: Mutex<Bool>

    public init(initialEnabled: Bool = false) {
        self.state = Mutex(initialEnabled)
    }

    public var isEnabled: Bool {
        state.withLock { $0 }
    }

    public func setEnabled(_ enabled: Bool) throws {
        state.withLock { $0 = enabled }
    }
}

public actor FakeSSHTunnelManager: SSHTunnelManaging {
    private var states: [ProxyID: SSHTunnelState] = [:]
    private var continuations: [UUID: AsyncStream<[ProxyID: SSHTunnelState]>.Continuation] = [:]

    public init() {}

    public func currentStates() -> [ProxyID: SSHTunnelState] {
        states
    }

    public func stateStream() -> AsyncStream<[ProxyID: SSHTunnelState]> {
        let id = UUID()
        return AsyncStream { continuation in
            continuation.yield(states)
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }

    private func publish() {
        for c in continuations.values {
            c.yield(states)
        }
    }

    public func reconcile(activeProxies: [ProxyEndpoint]) async {
        let desiredIDs = Set(activeProxies.filter(\.isSSHTunnel).map(\.id))
        for id in Array(states.keys) where !desiredIDs.contains(id) {
            states.removeValue(forKey: id)
        }
        for proxy in activeProxies where proxy.isSSHTunnel {
            states[proxy.id] = .connected(pid: 9999, localPort: proxy.port)
        }
        publish()
    }

    public func ensureConnected(_ proxy: ProxyEndpoint) async -> SSHTunnelState {
        guard proxy.isSSHTunnel else { return .stopped }
        let state = SSHTunnelState.connected(pid: 9999, localPort: proxy.port)
        states[proxy.id] = state
        publish()
        return state
    }

    public func restart(_ proxy: ProxyEndpoint) async {
        guard proxy.isSSHTunnel else { return }
        states[proxy.id] = .connecting
        publish()
        try? await Task.sleep(nanoseconds: 120_000_000)
        states[proxy.id] = .connected(pid: 9999, localPort: proxy.port)
        publish()
    }

    public func stop(proxyID: ProxyID) async {
        states[proxyID] = .stopped
        publish()
    }

    public func stopAll() async {
        states.removeAll()
        publish()
    }

    public nonisolated func terminateAllSynchronously() {}
}

public actor FakeSingBoxTunnelManager: SingBoxTunnelManaging {
    private struct Storage {
        var states: [ProxyID: SSHTunnelState] = [:]
        var continuations: [UUID: AsyncStream<[ProxyID: SSHTunnelState]>.Continuation] = [:]
    }

    // Synchronous termination must clear the same state observed by stream subscribers.
    private nonisolated let storage = Mutex(Storage())

    public init() {}

    public func state(for proxyID: ProxyID) -> SSHTunnelState {
        storage.withLock { $0.states[proxyID] ?? .stopped }
    }

    public func allStates() -> [ProxyID: SSHTunnelState] {
        storage.withLock { $0.states }
    }

    public func stateStream() -> AsyncStream<[ProxyID: SSHTunnelState]> {
        let id = UUID()
        return AsyncStream { continuation in
            storage.withLock {
                $0.continuations[id] = continuation
                continuation.yield($0.states)
            }
            continuation.onTermination = { [weak self] _ in
                self?.storage.withLock { $0.continuations[id] = nil }
            }
        }
    }

    private nonisolated func updateStates(_ update: (inout [ProxyID: SSHTunnelState]) -> Void) {
        storage.withLock { value in
            update(&value.states)
            for continuation in value.continuations.values {
                continuation.yield(value.states)
            }
        }
    }

    public func reconcile(activeProxies: [ProxyEndpoint]) async {
        updateStates { states in
            states.removeAll()
            for proxy in activeProxies where proxy.isSingBoxTunnel {
                states[proxy.id] = .connected(pid: 9999, localPort: proxy.port)
            }
        }
    }

    public func ensureConnected(_ proxy: ProxyEndpoint) async -> SSHTunnelState {
        guard proxy.isSingBoxTunnel else { return .stopped }
        let connected = SSHTunnelState.connected(pid: 9999, localPort: proxy.port)
        updateStates { $0[proxy.id] = connected }
        return connected
    }

    public func restart(_ proxy: ProxyEndpoint) async -> SSHTunnelState {
        guard proxy.isSingBoxTunnel else { return .stopped }
        updateStates { $0[proxy.id] = .connecting }
        try? await Task.sleep(for: .milliseconds(120))
        updateStates { states in
            if states[proxy.id] == .connecting {
                states[proxy.id] = .connected(pid: 9999, localPort: proxy.port)
            }
        }
        return state(for: proxy.id)
    }

    public func stop(proxyID: ProxyID) async {
        updateStates { $0[proxyID] = .stopped }
    }

    public func stopAll() async {
        terminateAllSynchronously()
    }

    public nonisolated func terminateAllSynchronously() {
        updateStates { $0.removeAll() }
    }

    public func resolvedBinaryPath() async -> String? {
        "/opt/homebrew/bin/sing-box"
    }
}

public actor FakePowerAssertionController: PowerAssertionControlling {
    private struct Storage {
        var isEnabled: Bool
        var pauseOnLowBattery: Bool
        var isOnBattery: Bool
        var batteryPercentage: Int?
        var isHoldingAssertion = false
        var simulatedAcquireFailureCode: Int32?
        var simulatedReleaseFailureCode: Int32?
        var isTerminated = false
        var synchronousReleaseCount = 0
        var nextSequence: UInt64 = 1
        var lastStatus = PowerAssertionStatus()
        var continuations: [UUID: AsyncStream<PowerAssertionStatus>.Continuation] = [:]

        mutating func applyRelease() -> PowerAssertionFailure? {
            guard isHoldingAssertion else { return nil }
            if let code = simulatedReleaseFailureCode {
                return .releaseFailed(code: code)
            }
            isHoldingAssertion = false
            return nil
        }

        mutating func publishIfChanged(
            isEnabled: Bool,
            isHoldingAssertion: Bool,
            pausedForLowBattery: Bool,
            failure: PowerAssertionFailure?,
            broadcast: Bool = true
        ) {
            let candidate = PowerAssertionStatus(
                isEnabled: isEnabled,
                isHoldingAssertion: isHoldingAssertion,
                pausedForLowBattery: pausedForLowBattery,
                failure: failure,
                sequence: lastStatus.sequence
            )
            guard !candidate.hasSameState(as: lastStatus) else { return }
            let seq = nextSequence
            nextSequence &+= 1
            let next = PowerAssertionStatus(
                isEnabled: isEnabled,
                isHoldingAssertion: isHoldingAssertion,
                pausedForLowBattery: pausedForLowBattery,
                failure: failure,
                sequence: seq
            )
            lastStatus = next
            if broadcast {
                for continuation in continuations.values {
                    continuation.yield(next)
                }
            }
        }

        mutating func recomputeAndBroadcast() {
            guard !isTerminated else { return }
            let desired = PowerAssertionPolicy.evaluate(
                isEnabled: isEnabled,
                pauseOnLowBattery: pauseOnLowBattery,
                isOnBattery: isOnBattery,
                batteryPercentage: batteryPercentage
            )
            var failure: PowerAssertionFailure?
            if !desired.isHoldingAssertion {
                failure = applyRelease()
            } else if !isHoldingAssertion {
                if let code = simulatedAcquireFailureCode {
                    failure = .acquireFailed(code: code)
                } else {
                    isHoldingAssertion = true
                }
            }

            publishIfChanged(
                isEnabled: desired.isEnabled,
                isHoldingAssertion: isHoldingAssertion,
                pausedForLowBattery: desired.pausedForLowBattery,
                failure: failure
            )
        }
    }

    private nonisolated let storage: Mutex<Storage>

    public init(
        isEnabled: Bool = false,
        pauseOnLowBattery: Bool = true,
        isOnBattery: Bool = false,
        batteryPercentage: Int? = nil
    ) {
        var initial = Storage(
            isEnabled: isEnabled,
            pauseOnLowBattery: pauseOnLowBattery,
            isOnBattery: isOnBattery,
            batteryPercentage: batteryPercentage
        )
        initial.recomputeAndBroadcast()
        self.storage = Mutex(initial)
    }

    public nonisolated var synchronousReleaseCount: Int {
        storage.withLock { $0.synchronousReleaseCount }
    }

    public nonisolated var activeListenerCount: Int {
        storage.withLock { $0.continuations.count }
    }

    public func currentStatus() async -> PowerAssertionStatus {
        storage.withLock { $0.lastStatus }
    }

    public func statusStream() async -> AsyncStream<PowerAssertionStatus> {
        let (stream, continuation) = AsyncStream<PowerAssertionStatus>.makeStream()
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            self?.storage.withLock { $0.continuations[id] = nil }
        }
        let terminated = storage.withLock { state -> Bool in
            continuation.yield(state.lastStatus)
            if !state.isTerminated {
                state.continuations[id] = continuation
            }
            return state.isTerminated
        }
        if terminated {
            continuation.finish()
        }
        return stream
    }

    public func setEnabled(_ enabled: Bool) async {
        storage.withLock { state in
            guard !state.isTerminated else { return }
            state.isEnabled = enabled
            state.recomputeAndBroadcast()
        }
    }

    public func setPauseOnLowBattery(_ enabled: Bool) async {
        storage.withLock { state in
            guard !state.isTerminated else { return }
            state.pauseOnLowBattery = enabled
            state.recomputeAndBroadcast()
        }
    }

    public func simulatePowerSource(isOnBattery: Bool, batteryPercentage: Int?) async {
        storage.withLock { state in
            guard !state.isTerminated else { return }
            state.isOnBattery = isOnBattery
            state.batteryPercentage = batteryPercentage
            state.recomputeAndBroadcast()
        }
    }

    public func setSimulatedAcquireFailureCode(_ code: Int32?) async {
        storage.withLock { state in
            state.simulatedAcquireFailureCode = code
        }
    }

    public func setSimulatedReleaseFailureCode(_ code: Int32?) async {
        storage.withLock { state in
            state.simulatedReleaseFailureCode = code
        }
    }

    public nonisolated func releaseSynchronously() {
        let continuations = storage.withLock { state -> [AsyncStream<PowerAssertionStatus>.Continuation]? in
            state.synchronousReleaseCount += 1
            if state.isTerminated {
                let failure = state.applyRelease()
                state.publishIfChanged(
                    isEnabled: false,
                    isHoldingAssertion: state.isHoldingAssertion,
                    pausedForLowBattery: false,
                    failure: failure,
                    broadcast: false
                )
                return nil
            }
            state.isTerminated = true
            state.isEnabled = false
            let failure = state.applyRelease()
            let activeContinuations = Array(state.continuations.values)
            let previous = state.lastStatus
            state.publishIfChanged(
                isEnabled: false,
                isHoldingAssertion: state.isHoldingAssertion,
                pausedForLowBattery: false,
                failure: failure,
                broadcast: false
            )
            state.continuations.removeAll()
            if state.lastStatus != previous {
                for continuation in activeContinuations {
                    continuation.yield(state.lastStatus)
                }
            }
            return activeContinuations
        }
        guard let continuations else { return }
        // finish() invokes onTermination, which takes the same mutex.
        for continuation in continuations {
            continuation.finish()
        }
    }
}
