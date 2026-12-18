import Foundation
import OpenProxyCore
import Synchronization

/// One registry per provider session. Registration and publication of the
/// cancellation handle are a single transaction with respect to stopProxy.
final class FlowRegistry: Sendable {
    private struct Identity: Hashable {
        let uid: UInt32
        let executable: String
    }

    private struct Entry {
        let app: RuleID
        var info: ActiveFlowInfo
        let cancel: @Sendable (ProxyFailureReason) -> Void
        var watchdog: Task<Void, Never>?
        var cancellationReason: ProxyFailureReason?
        var proxyID: ProxyID?
        var appAttribution: AppTrafficAttribution?
        var lastRecordedStats = RelayStats(bytesUp: 0, bytesDown: 0)

        var snapshot: ActiveFlowInfo {
            let stats = lastRecordedStats
            guard stats.bytesUp != 0 || stats.bytesDown != 0 else { return info }
            return ActiveFlowInfo(
                id: info.id, startedAt: info.startedAt, appName: info.appName,
                processPath: info.processPath, transport: info.transport,
                destination: info.destination, outletLabel: info.outletLabel,
                bytesUp: stats.bytesUp, bytesDown: stats.bytesDown
            )
        }
    }

    private struct State {
        var stopping = false
        var flows: [UUID: Entry] = [:]
        var perApp: [RuleID: Int] = [:]
        var handshakes = 0
        var probes: [UUID: Task<Void, Never>] = [:]
        var recent: [Identity: [ContinuousClock.Instant]] = [:]
        var nextSweep = ContinuousClock.now
        var bypassed: UInt64 = 0

        mutating func admit(_ identity: Identity, limit: Int) -> Bool {
            let now = ContinuousClock.now
            let cutoff = now - .seconds(1)
            if now >= nextSweep {
                recent = recent.filter { $0.value.last.map { $0 > cutoff } == true }
                nextSweep = now + .seconds(1)
            }
            recent[identity, default: []].removeAll { $0 <= cutoff }
            guard recent[identity, default: []].count < limit else { return false }
            recent[identity, default: []].append(now)
            return true
        }
    }

    let budget: ResourceBudget
    private let traffic: SessionTrafficTracker
    private let state = Mutex(State())
    private let drain = DispatchGroup()

    init(budget: ResourceBudget = ResourceBudget(), traffic: SessionTrafficTracker = SessionTrafficTracker()) {
        self.budget = budget
        self.traffic = traffic
    }

    var activeFlows: [ActiveFlowInfo] {
        let entries = state.withLock { Array($0.flows.values) }
        return entries.map(\.snapshot).sorted { $0.startedAt > $1.startedAt }
    }

    var counts: (active: Int, bypassed: UInt64) {
        state.withLock { ($0.flows.count, $0.bypassed) }
    }

    func recordBypass() {
        state.withLock { $0.bypassed &+= 1 }
    }

    /// Helpers covered by the same app rule share a concurrency budget. A
    /// process restart cannot reset the one-second sliding identity window.
    func start(
        _ info: ActiveFlowInfo, app: RuleID, process: ProcessIdentity,
        abort: @escaping @Sendable (ProxyFailureReason) -> Void,
        operation: @escaping @Sendable () async -> Void
    ) -> ProxyFailureReason? {
        let id = info.id
        let identity = Identity(
            uid: process.uid, executable: process.signingIdentifier ?? process.executablePath?.lowercased() ?? app.uuidString
        )
        return state.withLock { state in
            guard !state.stopping else { return .providerStopping }
            guard state.flows[id] == nil, state.flows.count < budget.maxActiveFlows,
                  state.perApp[app, default: 0] < budget.maxActiveFlowsPerApp,
                  state.handshakes < budget.maxConcurrentHandshakes else { return .concurrencyLimitExceeded }
            guard state.admit(identity, limit: budget.maxNewFlowsPerSecondPerIdentity) else {
                return .rateLimitCircuitBroken
            }

            drain.enter()
            state.perApp[app, default: 0] += 1
            state.handshakes += 1
            let task = Task {
                defer { remove(id) }
                await operation()
            }
            let deadline = ContinuousClock.now + .seconds(budget.handshakeTimeoutSeconds)
            let watchdog = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                self?.expire(id)
            }
            state.flows[id] = Entry(app: app, info: info, cancel: { reason in
                abort(reason)
                task.cancel()
            }, watchdog: watchdog)
            return nil
        }
    }

    private func expire(_ id: UUID) {
        let cancel = state.withLock { state -> (@Sendable (ProxyFailureReason) -> Void)? in
            guard !state.stopping, state.flows[id]?.watchdog != nil,
                  state.flows[id]?.cancellationReason == nil else { return nil }
            state.flows[id]?.cancellationReason = .proxyHandshakeTimeout
            return state.flows[id]?.cancel
        }
        cancel?(.proxyHandshakeTimeout)
    }

    func cancellationReason(_ id: UUID) -> ProxyFailureReason? {
        state.withLock { state in
            if let reason = state.flows[id]?.cancellationReason { return reason }
            return state.stopping ? .providerStopping : nil
        }
    }

    func handshakeFinished(_ id: UUID, resolvedInfo: ActiveFlowInfo? = nil) throws {
        let timer = try state.withLock { state in
            guard !state.stopping, let timer = state.flows[id]?.watchdog else {
                throw ProxyFailureReason.providerStopping
            }
            if let reason = state.flows[id]?.cancellationReason { throw reason }
            // SNI routing and failover can change the destination label and outlet.
            if let resolvedInfo, resolvedInfo.id == id { state.flows[id]?.info = resolvedInfo }
            state.flows[id]?.watchdog = nil
            state.handshakes -= 1
            return timer
        }
        timer.cancel()
    }

    func setFlowRouting(_ id: UUID, proxyID: ProxyID?, app: AppTrafficAttribution?) {
        state.withLock {
            $0.flows[id]?.proxyID = proxyID
            $0.flows[id]?.appAttribution = app
        }
    }

    func update(_ id: UUID, stats: RelayStats) {
        let change = state.withLock { state -> (ProxyID, AppTrafficAttribution, RelayStats)? in
            guard let entry = state.flows[id] else { return nil }
            state.flows[id]?.lastRecordedStats = stats
            guard let proxyID = entry.proxyID, let app = entry.appAttribution else { return nil }
            return (proxyID, app, entry.lastRecordedStats)
        }
        guard let (proxyID, app, previous) = change else { return }
        let up = stats.bytesUp >= previous.bytesUp ? stats.bytesUp - previous.bytesUp : stats.bytesUp
        let down = stats.bytesDown >= previous.bytesDown ? stats.bytesDown - previous.bytesDown : stats.bytesDown
        guard up != 0 || down != 0 else { return }
        if traffic.recordDelta(proxyID: proxyID, app: app, deltaUp: up, deltaDown: down) {
            abortFlows(forProxy: proxyID, reason: .proxyQuotaExceeded)
        }
    }

    func hasTransferredBytes(_ id: UUID) -> Bool {
        state.withLock {
            guard let stats = $0.flows[id]?.lastRecordedStats else { return false }
            return stats.bytesUp != 0 || stats.bytesDown != 0
        }
    }

    private func remove(_ id: UUID) {
        let entry = state.withLock { state -> Entry? in
            guard let entry = state.flows.removeValue(forKey: id) else { return nil }
            if entry.watchdog != nil { state.handshakes -= 1 }
            state.perApp[entry.app, default: 1] -= 1
            if state.perApp[entry.app] == 0 { state.perApp.removeValue(forKey: entry.app) }
            return entry
        }
        entry?.watchdog?.cancel()
        drain.leave()
    }

    /// Probes share handshake slots and the stop barrier, but are not app flows.
    func startProbe(_ operation: @escaping @Sendable () async -> Void) -> ProxyFailureReason? {
        let id = UUID()
        return state.withLock { state in
            guard !state.stopping else { return .providerStopping }
            guard state.handshakes < budget.maxConcurrentHandshakes else { return .concurrencyLimitExceeded }
            drain.enter()
            state.handshakes += 1
            state.probes[id] = Task {
                await operation()
                self.state.withLock {
                    $0.probes.removeValue(forKey: id)
                    $0.handshakes -= 1
                }
                drain.leave()
            }
            return nil
        }
    }

    /// Close admission synchronously, including for callers holding a snapshot
    /// they fetched immediately before the provider detached this session.
    func stopAccepting() {
        state.withLock { $0.stopping = true }
    }

    func abortFlows(forProxy proxyID: ProxyID, reason: ProxyFailureReason) {
        let cancellations = state.withLock { state in
            var callbacks: [@Sendable (ProxyFailureReason) -> Void] = []
            for (id, entry) in state.flows where entry.proxyID == proxyID && entry.cancellationReason == nil {
                state.flows[id]?.cancellationReason = reason
                callbacks.append(entry.cancel)
            }
            return callbacks
        }
        // Closing a transport may synchronously re-enter the registry.
        for cancel in cancellations { cancel(reason) }
    }

    func abortAll(timeout: TimeInterval) async {
        let deadline = DispatchTime.now() + max(0, timeout)
        let (flows, probes) = state.withLock { state in
            state.stopping = true
            return (state.flows.values.map(\.cancel), Array(state.probes.values))
        }
        guard !flows.isEmpty || !probes.isEmpty else { return }

        // A slow framework close must not hold up the deadline or the registry lock.
        let queue = DispatchQueue.global(qos: .userInitiated)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let waiter = Mutex<CheckedContinuation<Void, Never>?>(continuation)
            let finish: @Sendable () -> Void = {
                let pending = waiter.withLock { value in
                    defer { value = nil }
                    return value
                }
                pending?.resume()
            }
            drain.notify(queue: queue, execute: finish)
            queue.asyncAfter(deadline: deadline, execute: finish)
            for cancel in flows { queue.async { cancel(.providerStopping) } }
            for probe in probes { queue.async { probe.cancel() } }
        }
    }
}
