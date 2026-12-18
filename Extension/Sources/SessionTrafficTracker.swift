import Foundation
import OpenProxyCore
import Synchronization

/// Session counters stay cumulative for the ledger's watermarks. Baselines
/// contribute to enforcement only and are never echoed in usage snapshots.
final class SessionTrafficTracker: Sendable {
    private struct State {
        var policies: [ProxyID: ProxyQuotaPolicy] = [:]
        var baselines: [ProxyID: ProxyTrafficBaseline] = [:]
        var baselineSessionOffsets: [ProxyID: (up: UInt64, down: UInt64)] = [:]
        var sessionTotals: [ProxyID: (up: UInt64, down: UInt64, flows: UInt64)] = [:]
        var appTotals: [ProxyID: [String: AppTrafficRecord]] = [:]
        var exceededProxies: Set<ProxyID> = []

        func isExceeded(_ id: ProxyID) -> Bool {
            guard let policy = policies[id], policy.isEnabled else { return false }
            let baseline = baselines[id]
            guard baseline?.isQuotaBypassed != true else { return false }
            let totals = sessionTotals[id]
            let offset = baselineSessionOffsets[id] ?? (up: 0, down: 0)
            let sessionUp = totals?.up ?? 0
            let sessionDown = totals?.down ?? 0
            let deltaUp = sessionUp >= offset.up ? (sessionUp - offset.up) : sessionUp
            let deltaDown = sessionDown >= offset.down ? (sessionDown - offset.down) : sessionDown
            return policy.isExceeded(
                bytesUp: (baseline?.bytesUp ?? 0) &+ deltaUp,
                bytesDown: (baseline?.bytesDown ?? 0) &+ deltaDown
            )
        }

        mutating func reevaluate() -> Set<ProxyID> {
            let previous = exceededProxies
            exceededProxies = Set(policies.keys.filter { isExceeded($0) })
            return exceededProxies.subtracting(previous)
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

    private let state = Mutex(State())

    func updatePolicies(from proxies: [ProxyEndpoint]) -> Set<ProxyID> {
        state.withLock { state in
            state.policies.removeAll(keepingCapacity: true)
            for proxy in proxies {
                state.policies[proxy.id] = proxy.quotaPolicy
                if state.sessionTotals[proxy.id] == nil { state.sessionTotals[proxy.id] = (0, 0, 0) }
            }
            return state.reevaluate()
        }
    }

    func syncBaselines(_ baselines: [ProxyTrafficBaseline]) -> Set<ProxyID> {
        let updated = Dictionary(baselines.map { ($0.proxyID, $0) }, uniquingKeysWith: { _, latest in latest })
        return state.withLock { state in
            state.baselines = updated
            var offsets: [ProxyID: (up: UInt64, down: UInt64)] = [:]
            offsets.reserveCapacity(updated.count)
            for id in updated.keys {
                let totals = state.sessionTotals[id] ?? (up: 0, down: 0, flows: 0)
                offsets[id] = (up: totals.up, down: totals.down)
            }
            state.baselineSessionOffsets = offsets
            return state.reevaluate()
        }
    }

    func isQuotaExceeded(proxyID: ProxyID) -> Bool {
        state.withLock { $0.exceededProxies.contains(proxyID) }
    }

    func recordFlowStart(proxyID: ProxyID, app: AppTrafficAttribution) {
        state.withLock { $0.record(proxyID: proxyID, app: app, up: 0, down: 0, flows: 1) }
    }

    func recordDelta(
        proxyID: ProxyID, app: AppTrafficAttribution, deltaUp: UInt64, deltaDown: UInt64
    ) -> Bool {
        state.withLock { state in
            state.record(proxyID: proxyID, app: app, up: deltaUp, down: deltaDown, flows: 0)
            guard state.isExceeded(proxyID) else { return false }
            return state.exceededProxies.insert(proxyID).inserted
        }
    }

    func snapshot(sessionID: UUID) -> TrafficUsageSnapshot {
        // Take a consistent copy, then sort outside the hot path.
        let (snapshot, capturedAt) = state.withLock { ($0, Date()) }
        let proxies = snapshot.sessionTotals.map { id, totals in
            ProxySessionTraffic(
                proxyID: id, bytesUp: totals.up, bytesDown: totals.down, flowCount: totals.flows,
                apps: snapshot.appTotals[id]?.values.sorted { $0.id < $1.id } ?? [],
                isQuotaExceeded: snapshot.exceededProxies.contains(id)
            )
        }.sorted { $0.proxyID.uuidString < $1.proxyID.uuidString }
        return TrafficUsageSnapshot(sessionID: sessionID, proxies: proxies, capturedAt: capturedAt)
    }
}
