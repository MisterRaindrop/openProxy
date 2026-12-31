import Foundation

public extension TunnelState {
    enum StopReason: Sendable {
        case paused, awaitingProxy, disconnected
    }

    /// A stopped provider alone says nothing about the user's intent.
    func stopReason(for config: RoutingConfig) -> StopReason? {
        guard self == .stopped else { return nil }
        guard config.isMasterEnabled else { return .paused }
        return config.hasAnyEnabledProxyRule ? .disconnected : .awaitingProxy
    }

    /// A save can land after the provider has read the startup snapshot.
    func needsRuleSync(for config: RoutingConfig, appliedRevision: UInt64? = nil) -> Bool {
        guard isRunning else { return false }
        guard config.hasAnyEnabledProxyRule else { return true }
        if case .connected(let revision, _) = self { return revision < config.revision }
        // .missingCredentials carries no revision for this session.
        return appliedRevision.map { $0 < config.revision } ?? true
    }
}

/// Serialize provider writes on the main actor. Every pass reads the latest saved
/// configuration, so an edit during an await needs just one more pass.
@MainActor
public final class TunnelRuleSyncQueue {
    private var worker: Task<Bool, Never>?
    private var pending: (@MainActor () async -> Bool)?
    private var stopDepth = 0
    private var stopWaiter: CheckedContinuation<Void, Never>?

    public init() {}

    public var isSyncing: Bool { worker != nil }
    public var isStopping: Bool { stopDepth > 0 }

    public func beginStop() { stopDepth += 1 }

    public func endStop() {
        precondition(stopDepth > 0)
        stopDepth -= 1
        if !isStopping { resumeWorker() }
    }

    public func cancel() {
        pending = nil
        worker?.cancel()
        resumeWorker()
    }

    private func resumeWorker() {
        stopWaiter?.resume()
        stopWaiter = nil
    }

    /// Concurrent callers share the result of the last pass. The worker may
    /// enqueue a follow-up from a state callback without awaiting itself.
    @discardableResult
    public func request(_ syncLatest: @escaping @MainActor () async -> Bool) -> Task<Bool, Never> {
        pending = syncLatest
        if let worker { return worker }
        let task = Task {
            defer { worker = nil }
            var ready = false
            while let next = pending, !Task.isCancelled {
                if isStopping {
                    await withCheckedContinuation { stopWaiter = $0 }
                    continue
                }
                pending = nil
                ready = await next()
            }
            return ready && !Task.isCancelled
        }
        worker = task
        return task
    }
}

public struct TunnelReconnectPolicy: Sendable {
    public static let delay: Duration = .milliseconds(1500)
    public static let maxBusyDeferrals = 20
    private var busyDeferrals = 0
    private var attempts: [ContinuousClock.Instant] = []
    private var reassertingFrom: TunnelState?

    public init() {}

    public static func shouldSchedule(
        from previous: TunnelState, to current: TunnelState, config: RoutingConfig, intentionallyStopping: Bool
    ) -> Bool {
        !intentionallyStopping && previous.isRunning && current.stopReason(for: config) == .disconnected
    }

    public mutating func resetDeferrals() {
        busyDeferrals = 0
    }

    public mutating func endSession() {
        reassertingFrom = nil
        resetDeferrals()
    }

    /// NE publishes .activating during both first startup and reassertion.
    /// Only a previously running session can be lost.
    public mutating func didDisconnect(
        from previous: TunnelState, to current: TunnelState, config: RoutingConfig, intentionallyStopping: Bool
    ) -> Bool {
        let source = previous == .activating ? (reassertingFrom ?? previous) : previous
        if current == .activating, source.isRunning, !intentionallyStopping, config.hasAnyEnabledProxyRule {
            reassertingFrom = source
        } else {
            reassertingFrom = nil
        }
        let disconnected = Self.shouldSchedule(from: source, to: current, config: config, intentionallyStopping: intentionallyStopping)
        if disconnected { resetDeferrals() }
        return disconnected
    }

    public enum Action: Sendable { case wait, reconnect, exhausted }

    public mutating func nextAction(isBusy: Bool, at now: ContinuousClock.Instant = .now) -> Action {
        if isBusy {
            guard busyDeferrals < Self.maxBusyDeferrals else {
                resetDeferrals()
                return .exhausted
            }
            busyDeferrals += 1
            return .wait
        }
        resetDeferrals()
        return takeAttempt(at: now) ? .reconnect : .exhausted
    }

    /// Count actual attempts, never cancelled delays. A brief success does not reset the window.
    public mutating func takeAttempt(at now: ContinuousClock.Instant = .now) -> Bool {
        attempts.removeAll { $0.duration(to: now) >= .seconds(60) }
        guard attempts.count < 2 else { return false }
        attempts.append(now)
        return true
    }
}

public enum TunnelControlError: LocalizedError {
    case stopped
    case disconnectedDuringStartup

    public var errorDescription: String? {
        switch self {
        case .stopped: "透明代理未连接"
        case .disconnectedDuringStartup: "透明代理在启动时断开，请检查网络扩展权限后重新连接。"
        }
    }
}

public extension TunnelControlling {
    /// Start from the controller's live state. A successful handshake can already
    /// have applied a newer save made while macOS was asking for permission.
    @MainActor
    func synchronizeEnabledRules(
        _ pending: RoutingConfig, isCurrent: () -> Bool
    ) async throws -> ApplyResult? {
        func checkIntent() throws {
            guard !Task.isCancelled, pending.hasAnyEnabledProxyRule, isCurrent() else {
                throw CancellationError()
            }
        }

        func confirmed(_ state: TunnelState) -> ApplyResult? {
            guard case .connected(let revision, let sessionID) = state, !state.needsRuleSync(for: pending) else {
                return nil
            }
            return ApplyResult(accepted: true, sessionID: sessionID, appliedRevision: revision)
        }

        func startAndCheck() async throws -> ApplyResult? {
            try checkIntent()
            try await startTunnel(config: pending)
            let afterStart = await currentState
            try checkIntent()
            guard afterStart.isRunning else { throw TunnelControlError.disconnectedDuringStartup }
            return confirmed(afterStart)
        }

        let liveState = await currentState
        try checkIntent()
        switch liveState {
        case .notInstalled, .needsExtensionApproval, .needsVPNPermission, .needsRestart, .activating:
            return nil
        case .stopped, .error:
            if let result = try await startAndCheck() { return result }
        case .connected, .missingCredentials:
            if let result = confirmed(liveState) { return result }
        }

        do {
            return try await applyConfig(pending)
        } catch {
            // An NE disconnect can race both the live read and the IPC reply.
            // Never retry a rejection, a superseded save or an intentional stop.
            let current = await currentState
            try checkIntent()
            if let result = confirmed(current) { return result }
            guard current == .stopped || (current.isRunning && error as? TunnelControlError == .stopped) else {
                throw error
            }
            if let result = try await startAndCheck() { return result }
            return try await applyConfig(pending)
        }
    }
}
