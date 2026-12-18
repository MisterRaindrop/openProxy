import Foundation
import OpenProxyCore
import Synchronization

/// Session counters stay cumulative for the ledger's watermarks. Baselines
/// contribute to enforcement only and are never echoed in usage snapshots.
final class SessionTrafficTracker: Sendable {
    private struct State {
        private let sessionID: UUID
        var policies: [ProxyID: ProxyQuotaPolicy] = [:]
        var baselines: [ProxyID: ProxyTrafficBaseline] = [:]
        var hasSyncedBaselines = false
        var sessionTotals: [ProxyID: (up: UInt64, down: UInt64, flows: UInt64)] = [:]
        var appTotals: [ProxyID: [String: AppTrafficRecord]] = [:]
        var exceededProxies: Set<ProxyID> = []
        // Admission checks can observe expiry before a caller that can abort existing flows.
        var pendingFlowAborts: Set<ProxyID> = []

        init(sessionID: UUID) {
            self.sessionID = sessionID
        }

        func isExceeded(_ id: ProxyID, now: Date = Date()) -> Bool {
            guard let policy = policies[id], policy.isEnabled else { return false }
            guard hasSyncedBaselines, let baseline = baselines[id] else { return true }
            if baseline.isQuotaBypassed && (baseline.validUntil.map { now < $0 } ?? true) {
                return false
            }

            // The ledger may have read the counters well before this baseline arrived.
            let totals = sessionTotals[id]
            let sessionUp = totals?.up ?? 0
            let sessionDown = totals?.down ?? 0
            let sameSession = baseline.sessionID == sessionID
            let deltaUp = sameSession && sessionUp >= baseline.sessionWatermarkUp
                ? sessionUp - baseline.sessionWatermarkUp : sessionUp
            let deltaDown = sameSession && sessionDown >= baseline.sessionWatermarkDown
                ? sessionDown - baseline.sessionWatermarkDown : sessionDown
            return policy.isExceeded(
                bytesUp: baseline.bytesUp &+ deltaUp,
                bytesDown: baseline.bytesDown &+ deltaDown
            )
        }

        mutating func reevaluate(now: Date) -> Set<ProxyID> {
            let reported = exceededProxies.subtracting(pendingFlowAborts)
            pendingFlowAborts.removeAll(keepingCapacity: true)
            exceededProxies = Set(policies.keys.filter { isExceeded($0, now: now) })
            return exceededProxies.subtracting(reported)
        }

        mutating func record(
            proxyID: ProxyID, app: AppTrafficAttribution, up: UInt64, down: UInt64, flows: UInt64
        ) {
            var totals = sessionTotals[proxyID] ?? (up: 0, down: 0, flows: 0)
            totals.up &+= up
            totals.down &+= down
            totals.flows &+= flows
            sessionTotals[proxyID] = totals

            let now = Date()
            var record = appTotals[proxyID]?[app.appKey] ?? AppTrafficRecord(
                id: app.appKey, displayName: app.displayName, bundlePath: app.bundlePath,
                processPath: app.processPath, lastSeenAt: now
            )
            record.bytesUp &+= up
            record.bytesDown &+= down
            record.flowCount &+= flows
            record.lastSeenAt = now
            appTotals[proxyID, default: [:]][app.appKey] = record
        }
    }

    private let state: Mutex<State>

    init(sessionID: UUID = UUID()) {
        state = Mutex(State(sessionID: sessionID))
    }

    func updatePolicies(from proxies: [ProxyEndpoint]) -> Set<ProxyID> {
        state.withLock { state in
            state.policies.removeAll(keepingCapacity: true)
            for proxy in proxies {
                state.policies[proxy.id] = proxy.quotaPolicy
                if state.sessionTotals[proxy.id] == nil { state.sessionTotals[proxy.id] = (0, 0, 0) }
            }
            return state.reevaluate(now: Date())
        }
    }

    func syncBaselines(_ baselines: [ProxyTrafficBaseline]) -> Set<ProxyID> {
        let updated = Dictionary(baselines.map { ($0.proxyID, $0) }, uniquingKeysWith: { _, latest in latest })
        return state.withLock { state in
            state.hasSyncedBaselines = true
            state.baselines = updated
            return state.reevaluate(now: Date())
        }
    }

    func isQuotaExceeded(proxyID: ProxyID) -> Bool {
        state.withLock { state in
            let exceeded = state.isExceeded(proxyID, now: Date())
            if exceeded {
                if state.exceededProxies.insert(proxyID).inserted {
                    state.pendingFlowAborts.insert(proxyID)
                }
            } else {
                state.exceededProxies.remove(proxyID)
                state.pendingFlowAborts.remove(proxyID)
            }
            return exceeded
        }
    }

    func recordFlowStart(proxyID: ProxyID, app: AppTrafficAttribution) {
        state.withLock { $0.record(proxyID: proxyID, app: app, up: 0, down: 0, flows: 1) }
    }

    func recordDelta(
        proxyID: ProxyID, app: AppTrafficAttribution, deltaUp: UInt64, deltaDown: UInt64
    ) -> Bool {
        state.withLock { state in
            state.record(proxyID: proxyID, app: app, up: deltaUp, down: deltaDown, flows: 0)
            guard state.isExceeded(proxyID, now: Date()) else { return false }
            return state.exceededProxies.insert(proxyID).inserted || state.pendingFlowAborts.remove(proxyID) != nil
        }
    }

    func snapshot(sessionID: UUID) -> TrafficUsageSnapshot {
        // Take a consistent copy, then sort outside the hot path.
        let (snapshot, capturedAt) = state.withLock { ($0, Date()) }
        let proxies = snapshot.sessionTotals.map { id, totals in
            ProxySessionTraffic(
                proxyID: id, bytesUp: totals.up, bytesDown: totals.down, flowCount: totals.flows,
                apps: snapshot.appTotals[id]?.values.sorted { $0.id < $1.id } ?? [],
                isQuotaExceeded: snapshot.isExceeded(id, now: capturedAt)
            )
        }.sorted { $0.proxyID.uuidString < $1.proxyID.uuidString }
        return TrafficUsageSnapshot(sessionID: sessionID, proxies: proxies, capturedAt: capturedAt)
    }
}
