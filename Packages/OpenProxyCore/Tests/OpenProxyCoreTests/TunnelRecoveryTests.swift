import Foundation
import OpenProxyCore
import Testing

@Suite("Transparent proxy recovery")
@MainActor
struct TunnelRecoveryTests {
    private let active = RoutingConfig(
        revision: 7, isMasterEnabled: true,
        domainRules: [DomainRule(name: "Example", hostPatterns: ["example.com"], outlet: .reject)]
    )
    private let running = TunnelState.connected(appliedRevision: 6, sessionID: UUID())

    @Test("Only switching off the master can mean paused")
    func stoppedStatus() {
        var config = active
        #expect(TunnelState.stopped.stopReason(for: config) == .disconnected)
        #expect(TunnelState.stopped.shortLabel == "未连接")
        #expect(running.stopReason(for: config) == nil)
        #expect(TunnelState.activating.stopReason(for: config) == nil)
        config.domainRules[0].isEnabled = false
        #expect(TunnelState.stopped.stopReason(for: config) == .awaitingProxy)
        config.appRules = [AppRule(displayName: "Example", target: .signingIdentifier("com.example.app"),
                                   outlet: .systemDefault)]
        #expect(TunnelState.stopped.stopReason(for: config) == .awaitingProxy)
        config.appRules[0].outlet = .proxy(UUID())
        #expect(TunnelState.stopped.stopReason(for: config) == .disconnected)
        config.isMasterEnabled = false
        #expect(TunnelState.stopped.stopReason(for: config) == .paused)
    }

    @Test("Only unexpected running-to-stopped transitions schedule recovery")
    func reconnectEligibility() {
        func eligible(_ previous: TunnelState, _ next: TunnelState, _ config: RoutingConfig, stopping: Bool = false) -> Bool {
            TunnelReconnectPolicy.shouldSchedule(from: previous, to: next, config: config, intentionallyStopping: stopping)
        }
        #expect(eligible(running, .stopped, active))
        #expect(eligible(.missingCredentials(proxyIDs: [UUID()]), .stopped, active))
        #expect(!eligible(.stopped, .stopped, active))
        #expect(!eligible(.activating, .stopped, active))
        #expect(!eligible(running, .activating, active))
        #expect(!eligible(running, .stopped, active, stopping: true))
        #expect(!eligible(running, .stopped, RoutingConfig(isMasterEnabled: true)))
        var paused = active
        paused.isMasterEnabled = false
        #expect(!eligible(running, .stopped, paused))
    }

    @Test("Failed reassertion loses one running session, failed first startup loses none")
    func reassertion() {
        var policy = TunnelReconnectPolicy()
        func lost(_ previous: TunnelState, _ next: TunnelState) -> Bool {
            policy.didDisconnect(from: previous, to: next, config: active, intentionallyStopping: false)
        }
        #expect(!lost(.stopped, .activating))
        #expect(!lost(.activating, .stopped))
        #expect(!lost(running, .activating))
        #expect(lost(.activating, .stopped))
        #expect(!lost(.stopped, .stopped))
        #expect(!lost(.stopped, .activating))
        #expect(!lost(.activating, .stopped))
        #expect(!lost(.missingCredentials(proxyIDs: [UUID()]), .activating))
        #expect(!lost(.activating, .activating))
        #expect(lost(.activating, .stopped))
        #expect(!lost(running, .activating))
        policy.endSession()
        #expect(!lost(.activating, .stopped))
    }

    @Test("Busy timer expirations defer without spending or resetting the reconnect budget")
    func busyReconnect() {
        let start = ContinuousClock.now
        var policy = TunnelReconnectPolicy()
        func fire(_ seconds: Int, busy: Bool) -> TunnelReconnectPolicy.Action {
            policy.nextAction(isBusy: busy, at: start + .seconds(seconds))
        }
        #expect(fire(0, busy: true) == .wait)
        #expect(fire(2, busy: true) == .wait)
        #expect(fire(4, busy: false) == .reconnect)
        #expect(fire(6, busy: true) == .wait)
        #expect(fire(8, busy: false) == .reconnect)
        #expect(fire(10, busy: false) == .exhausted)
        #expect(fire(63, busy: false) == .exhausted)
        #expect(fire(64, busy: false) == .reconnect)
    }

    @Test("Consecutive busy expirations stop without spending either reconnect attempt")
    func busyDeferralLimit() {
        let now = ContinuousClock.now
        var policy = TunnelReconnectPolicy()
        func fire(busy: Bool = true) -> TunnelReconnectPolicy.Action {
            policy.nextAction(isBusy: busy, at: now)
        }
        for _ in 0..<TunnelReconnectPolicy.maxBusyDeferrals {
            #expect(fire() == .wait)
        }
        _ = policy.didDisconnect(from: .stopped, to: .stopped, config: active, intentionallyStopping: false)
        #expect(fire() == .exhausted)
        #expect(fire() == .wait)
        #expect(fire(busy: false) == .reconnect)
        #expect(fire(busy: false) == .reconnect)
        #expect(fire(busy: false) == .exhausted)
    }

    @Test("Two attempts per rolling minute, including across a short-lived recovery")
    func cooldown() {
        let start = ContinuousClock.now
        var policy = TunnelReconnectPolicy()
        let results = [0, 10, 59, 60, 61, 70].map { policy.takeAttempt(at: start + .seconds($0)) }
        #expect(results == [true, true, false, true, false, true])
    }

    @Test("Live stopped state starts once and accepts the handshake revision", arguments: [UInt64(7), 8])
    func alreadyApplied(revision: UInt64) async throws {
        let tunnel = ScriptedTunnel(.stopped, afterStart: .connected(appliedRevision: revision, sessionID: UUID()))
        let result = try await tunnel.synchronizeEnabledRules(active) { true }
        #expect(result?.appliedRevision == revision)
        #expect(await tunnel.calls == [.start])
    }

    @Test("An older handshake still needs an apply")
    func behind() async throws {
        let tunnel = ScriptedTunnel(.stopped, afterStart: running)
        let result = try await tunnel.synchronizeEnabledRules(active) { true }
        #expect(result?.appliedRevision == active.revision)
        #expect(await tunnel.calls == [.start, .apply])
    }

    @Test("A new session rechecks edits made during startup, including removing the last rule")
    func changesDuringStartup() {
        var saved = active
        let session = TunnelState.connected(appliedRevision: saved.revision, sessionID: UUID())
        #expect(!session.needsRuleSync(for: saved))
        saved.revision += 1
        #expect(session.needsRuleSync(for: saved))
        saved.domainRules.removeAll()
        #expect(session.needsRuleSync(for: saved))
        #expect(TunnelState.missingCredentials(proxyIDs: [UUID()]).needsRuleSync(for: saved))
        #expect(!TunnelState.stopped.needsRuleSync(for: saved))
        #expect(!TunnelState.activating.needsRuleSync(for: saved))
    }

    @Test("Missing credentials after activation requires a current, confirmed revision")
    func missingCredentials() async throws {
        let missing = TunnelState.missingCredentials(proxyIDs: [UUID()])
        #expect(missing.needsRuleSync(for: active))
        #expect(missing.needsRuleSync(for: active, appliedRevision: 6))
        #expect(!missing.needsRuleSync(for: active, appliedRevision: 7))
        #expect(!missing.needsRuleSync(for: active, appliedRevision: 8))
        let tunnel = ScriptedTunnel(.stopped, afterStart: missing)
        let result = try await tunnel.synchronizeEnabledRules(active) { true }
        #expect(result?.appliedRevision == active.revision)
        #expect(await tunnel.calls == [.start, .apply])
    }

    @Test("Saves during last-rule removal drain the newest revision before going idle", arguments: [false, true])
    func saveDuringStop(providerAlreadyStopped: Bool) async {
        let queue = TunnelRuleSyncQueue()
        let tunnel = FakeTunnelController(initialState: running)
        let entered = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        var removing = active
        removing.domainRules.removeAll()
        var latest = removing
        var passes: [UInt64] = []

        let first = queue.request {
            let pending = latest
            passes.append(pending.revision)
            queue.beginStop()
            defer { queue.endStop() }
            if providerAlreadyStopped { try? await tunnel.stopTunnel() }
            entered.continuation.finish()
            for await _ in release.stream {}
            // The obsolete stop cannot claim the newer save was synchronized.
            return pending.revision == latest.revision
        }
        for await _ in entered.stream {}
        #expect(queue.isStopping)
        latest = active
        latest.revision += 1
        queue.request {
            Issue.record("An intermediate revision was not coalesced")
            return false
        }
        latest.revision += 1
        let last = queue.request {
            #expect(!queue.isStopping)
            let pending = latest
            passes.append(pending.revision)
            let result = try? await tunnel.synchronizeEnabledRules(pending) { pending.revision == latest.revision }
            return result?.appliedRevision == pending.revision
        }
        release.continuation.finish()
        #expect(await first.value)
        #expect(await last.value)
        #expect(passes == [7, 9])
        #expect(!queue.isSyncing)
        guard case .connected(let applied, _) = await tunnel.currentState else {
            Issue.record("The tunnel never resumed")
            return
        }
        #expect(applied == latest.revision)
    }

    @Test("An external stop defers new work until the outermost stop ends, and shutdown cancels it")
    func suspendedQueue() async {
        let queue = TunnelRuleSyncQueue()
        queue.beginStop()
        queue.beginStop()
        let pending = queue.request { !queue.isStopping }
        queue.endStop()
        #expect(queue.isStopping)
        await Task.yield()
        queue.endStop()
        #expect(await pending.value)
        queue.beginStop()
        let cancelled = queue.request {
            Issue.record("Shutdown must not resume pending routing")
            return true
        }
        await Task.yield()
        queue.cancel()
        #expect(await !cancelled.value)
        queue.endStop()
        #expect(!queue.isSyncing)
    }

    @Test("A running provider receives only missing revisions")
    func liveRevision() async throws {
        let tunnel = ScriptedTunnel(running)
        let applied = try await tunnel.synchronizeEnabledRules(active) { true }
        #expect(applied?.appliedRevision == active.revision)
        var earlier = active
        earlier.revision -= 1
        let confirmed = try await tunnel.synchronizeEnabledRules(earlier) { true }
        #expect(confirmed == applied)
        #expect(await tunnel.calls == [.apply])
    }

    @Test("System prompts and activation defer sync without starting")
    func deferred() async throws {
        for state: TunnelState in [.activating, .needsExtensionApproval, .needsVPNPermission, .needsRestart, .notInstalled] {
            let tunnel = ScriptedTunnel(state)
            let result = try await tunnel.synchronizeEnabledRules(active) { true }
            #expect(result == nil)
            #expect(await tunnel.calls.isEmpty)
        }
    }

    @Test("Recover a stopped apply even when the disconnect notification is delayed",
          arguments: [TunnelApplyFault.disconnect, .delayedNotification, .lostReply])
    func recoverApply(fault: TunnelApplyFault) async throws {
        let tunnel = ScriptedTunnel(running, fault: fault)
        let result = try await tunnel.synchronizeEnabledRules(active) { true }
        #expect(result?.appliedRevision == active.revision)
        #expect(await tunnel.calls == [.apply, .start])
    }

    @Test("A second disconnect exits instead of starting a loop")
    func retryOnlyOnce() async {
        let tunnel = ScriptedTunnel(running, afterStart: running, fault: .disconnect)
        await #expect(throws: TunnelControlError.stopped) {
            try await tunnel.synchronizeEnabledRules(active) { true }
        }
        #expect(await tunnel.calls == [.apply, .start, .apply])
    }

    @Test("A startup disconnect is actionable and does not trigger an apply")
    func startupDisconnect() async {
        let tunnel = ScriptedTunnel(.stopped, afterStart: .stopped)
        await #expect(throws: TunnelControlError.disconnectedDuringStartup) {
            try await tunnel.synchronizeEnabledRules(active) { true }
        }
        #expect(await tunnel.calls == [.start])
    }

    @Test("Rejection with a live session never restarts the provider")
    func reject() async {
        let tunnel = ScriptedTunnel(running, fault: .reject)
        await #expect(throws: TunnelApplyFault.reject) {
            try await tunnel.synchronizeEnabledRules(active) { true }
        }
        #expect(await tunnel.calls == [.apply])
    }

    @Test("A superseded or paused save cannot restart a disconnected provider")
    func obsolete() async {
        var current = true
        let tunnel = ScriptedTunnel(running, fault: .disconnect) { current = false }
        await #expect(throws: CancellationError.self) {
            try await tunnel.synchronizeEnabledRules(active) { current }
        }
        #expect(await tunnel.calls == [.apply])
        var paused = active
        paused.isMasterEnabled = false
        await #expect(throws: CancellationError.self) {
            try await tunnel.synchronizeEnabledRules(paused) { true }
        }
        #expect(await tunnel.calls == [.apply])
    }
}

enum TunnelApplyFault: Error {
    case disconnect, delayedNotification, lostReply, reject
}

/// Deterministic actor boundary for exercising the gap between currentState and applyConfig.
private actor ScriptedTunnel: TunnelControlling {
    enum Call: Sendable { case start, apply }
    private(set) var calls: [Call] = []
    private(set) var currentState: TunnelState
    private let afterStart: TunnelState?
    private let fault: TunnelApplyFault?
    private let duringApply: @MainActor @Sendable () -> Void

    init(_ state: TunnelState, afterStart: TunnelState? = nil, fault: TunnelApplyFault? = nil,
         duringApply: @escaping @MainActor @Sendable () -> Void = {}) {
        currentState = state
        self.afterStart = afterStart
        self.fault = fault
        self.duringApply = duringApply
    }

    func startTunnel(config: RoutingConfig) {
        calls.append(.start)
        currentState = afterStart ?? .connected(appliedRevision: config.revision, sessionID: UUID())
    }

    func applyConfig(_ config: RoutingConfig) async throws -> ApplyResult {
        calls.append(.apply)
        await duringApply()
        switch fault {
        case .disconnect:
            currentState = .stopped
            throw TunnelControlError.stopped
        case .delayedNotification:
            throw TunnelControlError.stopped
        case .lostReply:
            currentState = .stopped
            throw TunnelApplyFault.lostReply
        case .reject:
            throw TunnelApplyFault.reject
        case nil:
            let session = UUID()
            currentState = .connected(appliedRevision: config.revision, sessionID: session)
            return ApplyResult(accepted: true, sessionID: session, appliedRevision: config.revision)
        }
    }

    func stateStream() -> AsyncStream<TunnelState> { AsyncStream { $0.finish() } }
    func installAndActivateExtension() { Issue.record("Unexpected activation") }
    func stopTunnel() { Issue.record("Unexpected stop") }
    func emergencyStop() { Issue.record("Unexpected emergency stop") }
    func uninstallExtension() { Issue.record("Unexpected uninstall") }
    func fetchHealth() throws -> ProviderHealthInfo { throw TunnelApplyFault.reject }
}
