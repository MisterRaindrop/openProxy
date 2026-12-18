import Foundation
import Testing
@testable import OpenProxyCore

@Suite("Traffic Accounting and Quotas")
struct TrafficQuotaTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 60 * 60)!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private var now: Date { date(2026, 12, 14, 12) }

    private func proxy(_ policy: ProxyQuotaPolicy? = nil) -> ProxyEndpoint {
        ProxyEndpoint(name: "Local", proto: .socks5, host: "127.0.0.1", port: 1080, quotaPolicy: policy)
    }

    private func snapshot(
        for proxy: ProxyEndpoint,
        sessionID: UUID,
        up: UInt64,
        down: UInt64,
        flows: UInt64
    ) -> TrafficUsageSnapshot {
        let app = AppTrafficRecord(
            id: "exec:/usr/bin/git", displayName: "git", processPath: "/usr/bin/git",
            bytesUp: up, bytesDown: down, flowCount: flows, lastSeenAt: now
        )
        let traffic = ProxySessionTraffic(
            proxyID: proxy.id, bytesUp: up, bytesDown: down, flowCount: flows, apps: [app]
        )
        return TrafficUsageSnapshot(sessionID: sessionID, proxies: [traffic], capturedAt: now)
    }

    @Test("Billing periods start at local midnight and roll across December and January")
    func billingPeriods() {
        let first = TrafficBillingPeriod.current(resetDay: 1, now: now, calendar: calendar)
        #expect(first == TrafficBillingPeriod(
            periodKey: "2026-12-01", startDate: date(2026, 12, 1), nextResetDate: date(2027, 1, 1)
        ))

        let before = TrafficBillingPeriod.current(resetDay: 15, now: now, calendar: calendar)
        #expect(before == TrafficBillingPeriod(
            periodKey: "2026-11-15", startDate: date(2026, 11, 15), nextResetDate: date(2026, 12, 15)
        ))
        let december = TrafficBillingPeriod(
            periodKey: "2026-12-15", startDate: date(2026, 12, 15), nextResetDate: date(2027, 1, 15)
        )
        for instant in [before.nextResetDate, date(2026, 12, 30, 23), date(2027, 1, 5)] {
            #expect(TrafficBillingPeriod.current(resetDay: 15, now: instant, calendar: calendar) == december)
        }
    }

    @Test("Reset days are clamped to 1 through 28 even in February")
    func clampedBillingPeriods() {
        let february = date(2026, 2, 28, 10)
        let low = TrafficBillingPeriod.current(resetDay: 0, now: february, calendar: calendar)
        let high = TrafficBillingPeriod.current(resetDay: 31, now: february, calendar: calendar)
        #expect(low == TrafficBillingPeriod(
            periodKey: "2026-02-01", startDate: date(2026, 2, 1), nextResetDate: date(2026, 3, 1)
        ))
        #expect(high == TrafficBillingPeriod(
            periodKey: "2026-02-28", startDate: date(2026, 2, 28), nextResetDate: date(2026, 3, 28)
        ))
    }

    private func attribution(_ path: String?, signingID: String? = nil) -> AppTrafficAttribution {
        AppTrafficAttribution.resolve(from: ProcessIdentity(
            pid: 123, uid: 501, executablePath: path, signingIdentifier: signingID
        ))
    }

    @Test("Chrome and its nested helpers share the outer bundle key and retain their own executable paths")
    func bundleAttribution() {
        let bundle = "/Applications/Google Chrome.app"
        let mainPath = bundle + "/Contents/MacOS/Google Chrome"
        let helperPath = bundle + "/Contents/Frameworks/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
        let main = attribution(mainPath, signingID: "com.google.Chrome")
        let helper = attribution("/System/Volumes/Data" + helperPath, signingID: "com.google.Chrome.helper")
        #expect(main == AppTrafficAttribution(
            appKey: "bundle:/applications/google chrome.app", displayName: "Google Chrome",
            bundlePath: bundle, processPath: mainPath
        ))
        #expect(helper.appKey == main.appKey)
        #expect(helper.displayName == main.displayName)
        #expect(helper.bundlePath == bundle)
        #expect(helper.processPath == helperPath)
        #expect(attribution("/Applications/Google Chrome.APP").appKey == main.appKey)
        #expect(attribution("/Applications/Google Chrome.ApP/Contents/MacOS/Chrome").appKey == main.appKey)
    }

    @Test("Attribution prefers executables, then signing identifiers, then Unknown")
    func fallbackAttribution() {
        let git = "/opt/homebrew/bin/git"
        #expect(attribution(git, signingID: "org.example.git") == AppTrafficAttribution(
            appKey: "exec:/opt/homebrew/bin/git", displayName: "git", processPath: git
        ))
        #expect(attribution("/tmp/Tool.appdata/CLI").appKey == "exec:/tmp/tool.appdata/cli")
        #expect(attribution(nil, signingID: "com.Example.Tool") == AppTrafficAttribution(
            appKey: "sig:com.example.tool", displayName: "com.Example.Tool"
        ))
        #expect(attribution("  ", signingID: " \n") == AppTrafficAttribution(appKey: "unknown", displayName: "Unknown"))
    }

    @Test("App rankings break ties alphabetically for total and downloaded bytes")
    func sortedApps() {
        let alpha = AppTrafficRecord(id: "3", displayName: "Alpha", bytesUp: 80, bytesDown: 20)
        let beta = AppTrafficRecord(id: "2", displayName: "Beta", bytesUp: 40, bytesDown: 60)
        let gamma = AppTrafficRecord(id: "1", displayName: "Gamma", bytesUp: 5, bytesDown: 60)
        let summary = ProxyTrafficPeriodSummary(
            periodKey: "2026-12-01", proxyID: UUID(), bytesUp: 125, bytesDown: 140,
            apps: [alpha.id: alpha, beta.id: beta, gamma.id: gamma]
        )
        #expect(summary.totalBytes == 265)
        #expect(summary.sortedAppsByTotal == [alpha, beta, gamma])
        #expect(summary.sortedAppsByDownload == [beta, gamma, alpha])
    }

    @Test("Quota direction controls counting, progress and the exact limit")
    func quotaDirections() {
        let total = ProxyQuotaPolicy(isEnabled: true, monthlyLimitBytes: 100, direction: .total)
        let download = ProxyQuotaPolicy(isEnabled: true, monthlyLimitBytes: 100, direction: .downloadOnly)
        #expect(total.countedBytes(bytesUp: 40, bytesDown: 60) == 100)
        #expect(total.usageRatio(bytesUp: 40, bytesDown: 60) == 1)
        #expect(!total.isExceeded(bytesUp: 39, bytesDown: 60))
        #expect(total.isExceeded(bytesUp: 40, bytesDown: 60))
        #expect(download.countedBytes(bytesUp: 40, bytesDown: 60) == 60)
        #expect(download.usageRatio(bytesUp: 40, bytesDown: 60) == 0.6)
        #expect(!download.isExceeded(bytesUp: 40, bytesDown: 60))
        #expect(download.isExceeded(bytesUp: 0, bytesDown: 100))
        #expect(ProxyQuotaPolicy(resetDayOfMonth: 0).resetDayOfMonth == 1)
        #expect(ProxyQuotaPolicy(resetDayOfMonth: 31).resetDayOfMonth == 28)
    }

    @Test("A legacy endpoint decodes without a quota and can round-trip a new policy")
    func legacyEndpoint() throws {
        let legacy = """
        {
            "id": "EBBBD783-B45D-4F33-AAD1-712B408662E7",
            "name": "Local", "proto": "socks5", "host": "127.0.0.1", "port": 1080,
            "isDefault": true, "allowPlaintextRemoteAuth": false
        }
        """
        var endpoint = try JSONDecoder().decode(ProxyEndpoint.self, from: Data(legacy.utf8))
        #expect(endpoint.quotaPolicy == nil)
        #expect(endpoint.name == "Local")
        #expect(endpoint.isDefault)
        endpoint.quotaPolicy = ProxyQuotaPolicy(isEnabled: true, direction: .downloadOnly, resetDayOfMonth: 15)
        let data = try JSONEncoder().encode(endpoint)
        let decoded = try JSONDecoder().decode(ProxyEndpoint.self, from: data)
        #expect(decoded == endpoint)
    }

    @Test("Replays, persisted watermarks, increments and fresh sessions count each byte and flow once")
    func cumulativeSnapshots() throws {
        let endpoint = proxy()
        let session = UUID()
        var ledger = TrafficLedger()
        let first = snapshot(for: endpoint, sessionID: session, up: 10, down: 20, flows: 2)
        ledger.merge(snapshot: first, proxies: [endpoint], now: now, calendar: calendar)
        let initial = ledger
        let key = TrafficLedger.entryKey(periodKey: "2026-12-01", proxyID: endpoint.id)
        #expect(key == "2026-12-01|\(endpoint.id.uuidString)")
        #expect(ledger.entries[key]?.totalBytes == 30)
        #expect(ledger.sessionWatermarks["\(session.uuidString)|\(endpoint.id.uuidString)"]?.bytesUp == 10)
        let data = try JSONEncoder().encode(ledger)
        ledger = try JSONDecoder().decode(TrafficLedger.self, from: data)
        ledger.merge(snapshot: first, proxies: [endpoint], now: now, calendar: calendar)
        #expect(ledger == initial)

        let increment = snapshot(for: endpoint, sessionID: session, up: 14, down: 26, flows: 3)
        ledger.merge(snapshot: increment, proxies: [endpoint], now: now, calendar: calendar)
        let updated = ledger.summary(for: endpoint, now: now, calendar: calendar)
        #expect(updated.bytesUp == 14)
        #expect(updated.bytesDown == 26)
        #expect(updated.flowCount == 3)
        #expect(updated.sortedAppsByTotal == increment.proxies[0].apps)

        let fresh = snapshot(for: endpoint, sessionID: UUID(), up: 5, down: 7, flows: 1)
        ledger.merge(snapshot: fresh, proxies: [endpoint], now: now, calendar: calendar)
        ledger.merge(snapshot: increment, proxies: [endpoint], now: now, calendar: calendar)
        let combined = ledger.summary(for: endpoint, now: now, calendar: calendar)
        #expect(combined.bytesUp == 19)
        #expect(combined.bytesDown == 33)
        #expect(combined.flowCount == 4)
        let app = try #require(combined.apps["exec:/usr/bin/git"])
        #expect(app.bytesUp == 19)
        #expect(app.bytesDown == 33)
        #expect(app.flowCount == 4)
    }

    @Test("A counter decrease restarts only that counter, including a reset to zero")
    func independentCounterResets() {
        let endpoint = proxy()
        let session = UUID()
        var ledger = TrafficLedger()
        for sample in [
            snapshot(for: endpoint, sessionID: session, up: 10, down: 30, flows: 3),
            snapshot(for: endpoint, sessionID: session, up: 2, down: 35, flows: 1),
            snapshot(for: endpoint, sessionID: session, up: 2, down: 0, flows: 1),
            snapshot(for: endpoint, sessionID: session, up: 4, down: 6, flows: 2)
        ] {
            ledger.merge(snapshot: sample, proxies: [endpoint], now: now, calendar: calendar)
        }
        let summary = ledger.summary(for: endpoint, now: now, calendar: calendar)
        #expect(summary.bytesUp == 14)
        #expect(summary.bytesDown == 41)
        #expect(summary.flowCount == 5)
        #expect(summary.apps["exec:/usr/bin/git"]?.bytesUp == 14)
        #expect(summary.apps["exec:/usr/bin/git"]?.bytesDown == 41)
        #expect(summary.apps["exec:/usr/bin/git"]?.flowCount == 5)
    }

    @Test("App watermarks follow IDs even when an app disappears and later returns")
    func appWatermarks() {
        let endpoint = proxy()
        var ledger = TrafficLedger()
        var sample = snapshot(for: endpoint, sessionID: UUID(), up: 10, down: 20, flows: 1)
        ledger.merge(snapshot: sample, proxies: [endpoint], now: now, calendar: calendar)
        var git = sample.proxies[0].apps[0]
        let other = AppTrafficRecord(
            id: "sig:other", displayName: "Other", bytesUp: 5, bytesDown: 7, flowCount: 1, lastSeenAt: now
        )
        sample.proxies[0] = ProxySessionTraffic(
            proxyID: endpoint.id, bytesUp: 15, bytesDown: 27, flowCount: 2, apps: [other]
        )
        ledger.merge(snapshot: sample, proxies: [endpoint], now: now, calendar: calendar)
        git.bytesDown += 4
        git.lastSeenAt = now.addingTimeInterval(1)
        sample.proxies[0].bytesDown += 4
        sample.proxies[0].apps.append(git)
        ledger.merge(snapshot: sample, proxies: [endpoint], now: git.lastSeenAt, calendar: calendar)
        let summary = ledger.summary(for: endpoint, now: now, calendar: calendar)
        #expect(summary.apps == [git.id: git, other.id: other])
    }

    @Test("One session tracks each proxy independently and records only the first exceedance time")
    func proxyQuotas() {
        let total = proxy(ProxyQuotaPolicy(isEnabled: true, monthlyLimitBytes: 100))
        let download = proxy(ProxyQuotaPolicy(isEnabled: true, monthlyLimitBytes: 100, direction: .downloadOnly))
        let disabled = proxy(ProxyQuotaPolicy(isEnabled: false, monthlyLimitBytes: 1))
        let endpoints = [total, download, disabled]
        let sample = TrafficUsageSnapshot(
            sessionID: UUID(),
            proxies: endpoints.map { ProxySessionTraffic(proxyID: $0.id, bytesUp: 40, bytesDown: 60, flowCount: 2) },
            capturedAt: now
        )
        var ledger = TrafficLedger()
        let exceeded = ledger.merge(snapshot: sample, proxies: endpoints, now: now, calendar: calendar)
        #expect(exceeded == [total.id])
        #expect(ledger.sessionWatermarks.count == 3)
        let later = now.addingTimeInterval(60)
        let repeated = ledger.merge(snapshot: sample, proxies: endpoints, now: later, calendar: calendar)
        #expect(repeated == [total.id])
        #expect(ledger.summary(for: total, now: later, calendar: calendar).quotaExceededAt == now)
        for endpoint in [download, disabled] {
            let summary = ledger.summary(for: endpoint, now: later, calendar: calendar)
            #expect(summary.quotaExceededAt == nil)
            #expect(summary.totalBytes == 100)
        }

        ledger.setBypassed(true, for: total, now: later, calendar: calendar)
        let bypassed = ledger.merge(snapshot: sample, proxies: endpoints, now: later, calendar: calendar)
        #expect(bypassed.isEmpty)
        #expect(ledger.baseline(for: total, now: later, calendar: calendar) == ProxyTrafficBaseline(
            proxyID: total.id, periodKey: "2026-12-01", bytesUp: 40, bytesDown: 60, flowCount: 2,
            isQuotaBypassed: true, validUntil: date(2027, 1, 1)
        ))
        ledger.setBypassed(false, for: total, now: later, calendar: calendar)
        let restored = ledger.merge(snapshot: sample, proxies: endpoints, now: later, calendar: calendar)
        #expect(restored == [total.id])
    }

    @Test("Manual reset clears usage and quota state while preserving live session watermarks")
    func manualReset() {
        let endpoint = proxy(ProxyQuotaPolicy(isEnabled: true, monthlyLimitBytes: 30))
        let session = UUID()
        let sample = snapshot(for: endpoint, sessionID: session, up: 10, down: 20, flows: 2)
        var ledger = TrafficLedger()
        ledger.merge(snapshot: sample, proxies: [endpoint], now: now, calendar: calendar)
        ledger.setBypassed(true, for: endpoint, now: now, calendar: calendar)
        let marks = ledger.sessionWatermarks
        ledger.resetCurrentPeriod(for: endpoint, now: now, calendar: calendar)
        let empty = ProxyTrafficPeriodSummary(periodKey: "2026-12-01", proxyID: endpoint.id)
        #expect(ledger.summary(for: endpoint, now: now, calendar: calendar) == empty)
        #expect(ledger.sessionWatermarks == marks)
        let replay = ledger.merge(snapshot: sample, proxies: [endpoint], now: now, calendar: calendar)
        #expect(replay.isEmpty)
        #expect(ledger.summary(for: endpoint, now: now, calendar: calendar) == empty)

        let increment = snapshot(for: endpoint, sessionID: session, up: 12, down: 25, flows: 3)
        ledger.merge(snapshot: increment, proxies: [endpoint], now: now, calendar: calendar)
        #expect(ledger.baseline(for: endpoint, now: now, calendar: calendar) == ProxyTrafficBaseline(
            proxyID: endpoint.id, periodKey: empty.periodKey, bytesUp: 2, bytesDown: 5, flowCount: 1,
            validUntil: date(2027, 1, 1)
        ))
        let apps = ledger.summary(for: endpoint, now: now, calendar: calendar).apps
        #expect(apps["exec:/usr/bin/git"]?.totalBytes == 7)
        #expect(apps["exec:/usr/bin/git"]?.flowCount == 1)
    }

    @Test("Baselines separate the requested session counters from period totals and expire at local reset")
    func sessionBaseline() {
        let endpoint = proxy(ProxyQuotaPolicy(isEnabled: true, resetDayOfMonth: 15))
        let previous = snapshot(for: endpoint, sessionID: UUID(), up: 11, down: 17, flows: 1)
        let current = snapshot(for: endpoint, sessionID: UUID(), up: 13, down: 19, flows: 2)
        var ledger = TrafficLedger()
        ledger.merge(snapshot: previous, proxies: [endpoint], now: now, calendar: calendar)
        ledger.merge(snapshot: current, proxies: [endpoint], now: now, calendar: calendar)
        ledger.setBypassed(true, for: endpoint, now: now, calendar: calendar)

        let baseline = ledger.baseline(for: endpoint, sessionID: current.sessionID, now: now, calendar: calendar)
        #expect(baseline == ProxyTrafficBaseline(
            proxyID: endpoint.id, periodKey: "2026-11-15", bytesUp: 24, bytesDown: 36, flowCount: 3,
            isQuotaBypassed: true, sessionID: current.sessionID, sessionWatermarkUp: 13, sessionWatermarkDown: 19,
            validUntil: date(2026, 12, 15)
        ))
        let freshID = UUID()
        let fresh = ledger.baseline(for: endpoint, sessionID: freshID, now: now, calendar: calendar)
        #expect(fresh.sessionID == freshID)
        #expect(fresh.sessionWatermarkUp == 0 && fresh.sessionWatermarkDown == 0)

        let next = ledger.baseline(
            for: endpoint, sessionID: current.sessionID, now: date(2026, 12, 15), calendar: calendar
        )
        #expect(next == ProxyTrafficBaseline(
            proxyID: endpoint.id, periodKey: "2026-12-15", sessionID: current.sessionID,
            sessionWatermarkUp: 13, sessionWatermarkDown: 19, validUntil: date(2027, 1, 15)
        ))
    }

    @Test("Quota bypass requires an unexpired deadline and the policy's current billing period")
    func bypassValidity() {
        var policy = ProxyQuotaPolicy(isEnabled: true, resetDayOfMonth: 15)
        var baseline = ProxyTrafficBaseline(proxyID: UUID(), periodKey: "2026-11-15", isQuotaBypassed: true)
        #expect(!policy.isBypassValid(for: baseline, now: now, calendar: calendar))
        baseline.validUntil = now
        #expect(!policy.isBypassValid(for: baseline, now: now, calendar: calendar))
        baseline.validUntil = date(2026, 12, 15)
        #expect(policy.isBypassValid(for: baseline, now: now, calendar: calendar))

        policy.resetDayOfMonth = 1
        #expect(!policy.isBypassValid(for: baseline, now: now, calendar: calendar))
        policy.resetDayOfMonth = 15
        baseline.validUntil = date(2027, 1, 15)
        #expect(!policy.isBypassValid(for: baseline, now: date(2026, 12, 15), calendar: calendar))
        baseline.isQuotaBypassed = false
        #expect(!policy.isBypassValid(for: baseline, now: now, calendar: calendar))
    }

    @Test("A custom reset day expires the bypass and only bills new traffic to the next period")
    func periodRollover() {
        let endpoint = proxy(ProxyQuotaPolicy(isEnabled: true, monthlyLimitBytes: 10, resetDayOfMonth: 15))
        let session = UUID()
        var ledger = TrafficLedger()
        ledger.setBypassed(true, for: endpoint, now: now, calendar: calendar)
        let first = snapshot(for: endpoint, sessionID: session, up: 10, down: 20, flows: 2)
        let bypassed = ledger.merge(snapshot: first, proxies: [endpoint], now: now, calendar: calendar)
        #expect(bypassed.isEmpty)
        let prior = ledger.summary(for: endpoint, now: now, calendar: calendar)
        #expect(prior.bypassedForPeriodKey == "2026-11-15")
        #expect(prior.quotaExceededAt == nil)
        #expect(prior.totalBytes == 30)

        let midnight = date(2026, 12, 15)
        var next = snapshot(for: endpoint, sessionID: session, up: 14, down: 26, flows: 3)
        next.capturedAt = midnight
        let exceeded = ledger.merge(snapshot: next, proxies: [endpoint], now: midnight, calendar: calendar)
        #expect(exceeded == [endpoint.id])
        let current = ledger.summary(for: endpoint, now: midnight, calendar: calendar)
        #expect(current.periodKey == "2026-12-15")
        #expect(current.bypassedForPeriodKey == nil)
        #expect(current.quotaExceededAt == midnight)
        #expect(current.totalBytes == 10)
        #expect(current.apps["exec:/usr/bin/git"]?.totalBytes == 10)
        #expect(ledger.summary(for: endpoint, now: now, calendar: calendar) == prior)
    }

    @Test("History retains twelve periods per proxy and clears all counters and watermarks on request")
    func periodRetention() {
        let first = proxy()
        let second = proxy()
        var ledger = TrafficLedger()
        for month in 1...13 {
            let instant = month == 13 ? date(2027, 1, 1) : date(2026, month, 1)
            let endpoints = month == 1 ? [first, second] : [first]
            let sample = TrafficUsageSnapshot(
                sessionID: UUID(),
                proxies: endpoints.map { ProxySessionTraffic(proxyID: $0.id, bytesUp: 1) },
                capturedAt: instant
            )
            ledger.merge(snapshot: sample, proxies: endpoints, now: instant, calendar: calendar)
        }
        #expect(ledger.entries.count == 13)
        #expect(ledger.summary(for: first, now: date(2026, 1, 1), calendar: calendar).totalBytes == 0)
        #expect(ledger.summary(for: first, now: date(2026, 2, 1), calendar: calendar).totalBytes == 1)
        #expect(ledger.summary(for: first, now: date(2027, 1, 1), calendar: calendar).totalBytes == 1)
        #expect(ledger.summary(for: second, now: date(2026, 1, 1), calendar: calendar).totalBytes == 1)
        #expect(ledger.sessionWatermarks.count == 1)
        ledger.clearAll()
        #expect(ledger == TrafficLedger())
    }

    @Test("Replaying 65 proxies adds no traffic even after a week without samples in the same session")
    func largeSessionReplay() {
        let endpoints = (0..<65).map { _ in proxy() }
        let sample = TrafficUsageSnapshot(
            sessionID: UUID(),
            proxies: endpoints.map { ProxySessionTraffic(proxyID: $0.id, bytesUp: 10, bytesDown: 20, flowCount: 2) }
        )
        var ledger = TrafficLedger()
        ledger.merge(snapshot: sample, proxies: endpoints, now: now, calendar: calendar)
        let initial = ledger.entries
        #expect(initial.count == 65)
        #expect(initial.values.allSatisfy { $0.totalBytes == 30 })
        ledger.merge(snapshot: sample, proxies: endpoints, now: now, calendar: calendar)
        #expect(ledger.entries == initial)

        let later = date(2026, 12, 22)
        let idle = TrafficUsageSnapshot(sessionID: sample.sessionID)
        ledger.merge(snapshot: idle, proxies: endpoints, now: later, calendar: calendar)
        #expect(ledger.sessionWatermarks.count == 65)
        ledger.merge(snapshot: sample, proxies: endpoints, now: later, calendar: calendar)
        #expect(ledger.entries == initial)
    }

    @Test("The cap scales with the proxy count and only evicts other sessions when the list shrinks")
    func activeSessionRetention() {
        let endpoints = (0..<65).map { _ in proxy() }
        let counters = endpoints.map { ProxySessionTraffic(proxyID: $0.id, bytesUp: 1) }
        let first = TrafficUsageSnapshot(sessionID: UUID(), proxies: counters)
        var ledger = TrafficLedger()
        ledger.merge(snapshot: first, proxies: endpoints, now: now, calendar: calendar)
        let later = now.addingTimeInterval(60)
        for _ in 0..<3 {
            let other = TrafficUsageSnapshot(sessionID: UUID(), proxies: counters)
            ledger.merge(snapshot: other, proxies: endpoints, now: later, calendar: calendar)
        }
        #expect(ledger.sessionWatermarks.count == 260)
        let partial = TrafficUsageSnapshot(sessionID: first.sessionID)
        ledger.merge(snapshot: partial, proxies: [endpoints[0]], now: later, calendar: calendar)
        #expect(ledger.sessionWatermarks.count == 256)
        let initial = ledger.entries
        ledger.merge(snapshot: first, proxies: endpoints, now: later, calendar: calendar)
        #expect(ledger.entries == initial)
    }

    @Test("Past sessions expire after seven days and the newest 256 watermarks are retained")
    func watermarkRetention() {
        let endpoint = proxy()
        var ledger = TrafficLedger()
        let cutoff = now.addingTimeInterval(-7 * 24 * 60 * 60)
        let oldest = snapshot(for: endpoint, sessionID: UUID(), up: 1, down: 1, flows: 1)
        let boundary = snapshot(for: endpoint, sessionID: UUID(), up: 1, down: 1, flows: 1)
        ledger.merge(snapshot: oldest, proxies: [endpoint], now: cutoff.addingTimeInterval(-1), calendar: calendar)
        ledger.merge(snapshot: boundary, proxies: [endpoint], now: cutoff, calendar: calendar)
        ledger.merge(snapshot: TrafficUsageSnapshot(sessionID: UUID()), proxies: [endpoint], now: now, calendar: calendar)
        #expect(ledger.sessionWatermarks.count == 1)
        #expect(ledger.sessionWatermarks.values.first?.updatedAt == cutoff)

        for offset in 0...256 {
            let sample = snapshot(for: endpoint, sessionID: UUID(), up: 1, down: 1, flows: 1)
            ledger.merge(snapshot: sample, proxies: [endpoint], now: now.addingTimeInterval(Double(offset)), calendar: calendar)
        }
        let timestamps = ledger.sessionWatermarks.values.map(\.updatedAt)
        #expect(timestamps.count == 256)
        #expect(timestamps.min() == now.addingTimeInterval(1))
        #expect(timestamps.max() == now.addingTimeInterval(256))
    }
}
