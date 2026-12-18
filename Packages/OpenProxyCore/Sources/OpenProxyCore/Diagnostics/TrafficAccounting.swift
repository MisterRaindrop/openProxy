import Foundation

public struct TrafficBillingPeriod: Sendable, Equatable, Hashable {
    public let periodKey: String
    public let startDate: Date
    public let nextResetDate: Date

    public init(periodKey: String, startDate: Date, nextResetDate: Date) {
        self.periodKey = periodKey
        self.startDate = startDate
        self.nextResetDate = nextResetDate
    }

    public static func current(
        resetDay: Int,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TrafficBillingPeriod {
        let day = min(28, max(1, resetDay))
        let beforeReset = calendar.component(.day, from: now) < day
        var components = calendar.dateComponents([.era, .year, .month], from: now)
        components.day = day
        let thisReset = calendar.date(from: components) ?? now
        let adjacentReset = calendar.date(byAdding: .month, value: beforeReset ? -1 : 1, to: thisReset) ?? thisReset
        let start = calendar.startOfDay(for: beforeReset ? adjacentReset : thisReset)
        let next = calendar.startOfDay(for: beforeReset ? thisReset : adjacentReset)
        let key = String(
            format: "%04d-%02d-%02d",
            calendar.component(.year, from: start),
            calendar.component(.month, from: start),
            calendar.component(.day, from: start)
        )
        return TrafficBillingPeriod(periodKey: key, startDate: start, nextResetDate: next)
    }
}

public struct AppTrafficAttribution: Sendable, Equatable, Hashable {
    public let appKey: String
    public let displayName: String
    public let bundlePath: String?
    public let processPath: String?

    public init(appKey: String, displayName: String, bundlePath: String? = nil, processPath: String? = nil) {
        self.appKey = appKey
        self.displayName = displayName
        self.bundlePath = bundlePath
        self.processPath = processPath
    }

    public static func resolve(from process: ProcessIdentity) -> AppTrafficAttribution {
        let path = PathNormalizer.normalize(process.executablePath ?? "", resolveSymlinks: false)
        if !path.isEmpty {
            // Attribute nested helper bundles to the outer application.
            if let bundle = path.split(separator: "/").first(where: { $0.lowercased().hasSuffix(".app") }) {
                let bundlePath = PathNormalizer.normalize(String(path[..<bundle.endIndex]), resolveSymlinks: false)
                let url = URL(fileURLWithPath: bundlePath, isDirectory: true)
                return AppTrafficAttribution(
                    appKey: "bundle:" + bundlePath.lowercased(),
                    displayName: url.deletingPathExtension().lastPathComponent,
                    bundlePath: bundlePath,
                    processPath: path
                )
            }
            return AppTrafficAttribution(
                appKey: "exec:" + path.lowercased(),
                displayName: URL(fileURLWithPath: path, isDirectory: false).lastPathComponent,
                processPath: path
            )
        }
        if let sig = process.signingIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !sig.isEmpty {
            return AppTrafficAttribution(appKey: "sig:" + sig.lowercased(), displayName: sig)
        }
        return AppTrafficAttribution(appKey: "unknown", displayName: "Unknown")
    }
}

public struct ProxyTrafficPeriodSummary: Codable, Sendable, Equatable {
    public var periodKey: String
    public var proxyID: ProxyID
    public var bytesUp: UInt64
    public var bytesDown: UInt64
    public var flowCount: UInt64
    public var apps: [String: AppTrafficRecord]
    public var quotaExceededAt: Date?
    public var bypassedForPeriodKey: String?

    public init(
        periodKey: String,
        proxyID: ProxyID,
        bytesUp: UInt64 = 0,
        bytesDown: UInt64 = 0,
        flowCount: UInt64 = 0,
        apps: [String: AppTrafficRecord] = [:],
        quotaExceededAt: Date? = nil,
        bypassedForPeriodKey: String? = nil
    ) {
        self.periodKey = periodKey
        self.proxyID = proxyID
        self.bytesUp = bytesUp
        self.bytesDown = bytesDown
        self.flowCount = flowCount
        self.apps = apps
        self.quotaExceededAt = quotaExceededAt
        self.bypassedForPeriodKey = bypassedForPeriodKey
    }

    public var totalBytes: UInt64 { bytesUp &+ bytesDown }
    public var sortedAppsByTotal: [AppTrafficRecord] { sortedApps(by: \.totalBytes) }
    public var sortedAppsByDownload: [AppTrafficRecord] { sortedApps(by: \.bytesDown) }

    private func sortedApps(by metric: KeyPath<AppTrafficRecord, UInt64>) -> [AppTrafficRecord] {
        apps.values.sorted { lhs, rhs in
            let left = lhs[keyPath: metric]
            let right = rhs[keyPath: metric]
            if left != right { return left > right }
            if lhs.displayName != rhs.displayName { return lhs.displayName < rhs.displayName }
            return lhs.id < rhs.id
        }
    }
}

public struct TrafficLedger: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public struct AppWatermark: Codable, Sendable, Equatable {
        public var bytesUp: UInt64
        public var bytesDown: UInt64
        public var flowCount: UInt64

        public init(bytesUp: UInt64 = 0, bytesDown: UInt64 = 0, flowCount: UInt64 = 0) {
            self.bytesUp = bytesUp
            self.bytesDown = bytesDown
            self.flowCount = flowCount
        }
    }

    public struct ProxySessionWatermark: Codable, Sendable, Equatable {
        public var bytesUp: UInt64
        public var bytesDown: UInt64
        public var flowCount: UInt64
        public var apps: [String: AppWatermark]
        public var updatedAt: Date

        public init(
            bytesUp: UInt64 = 0,
            bytesDown: UInt64 = 0,
            flowCount: UInt64 = 0,
            apps: [String: AppWatermark] = [:],
            updatedAt: Date = Date()
        ) {
            self.bytesUp = bytesUp
            self.bytesDown = bytesDown
            self.flowCount = flowCount
            self.apps = apps
            self.updatedAt = updatedAt
        }
    }

    public var schemaVersion: Int
    /// Keyed by `entryKey(periodKey:proxyID:)` so JSON encodes as an object map.
    public var entries: [String: ProxyTrafficPeriodSummary]
    /// Keyed by `"\(sessionID.uuidString)|\(proxyID.uuidString)"`.
    public var sessionWatermarks: [String: ProxySessionWatermark]

    public init(
        schemaVersion: Int = TrafficLedger.currentSchemaVersion,
        entries: [String: ProxyTrafficPeriodSummary] = [:],
        sessionWatermarks: [String: ProxySessionWatermark] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.entries = entries
        self.sessionWatermarks = sessionWatermarks
    }

    public static func entryKey(periodKey: String, proxyID: ProxyID) -> String {
        "\(periodKey)|\(proxyID.uuidString)"
    }

    private static func watermarkKey(sessionID: UUID, proxyID: ProxyID) -> String {
        "\(sessionID.uuidString)|\(proxyID.uuidString)"
    }

    @discardableResult
    public mutating func merge(
        snapshot: TrafficUsageSnapshot,
        proxies: [ProxyEndpoint],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Set<ProxyID> {
        let byID = Dictionary(proxies.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var exceeded = Set<ProxyID>()
        for traffic in snapshot.proxies {
            guard let proxy = byID[traffic.proxyID] else { continue }
            let periodKey = Self.period(for: proxy, now: now, calendar: calendar).periodKey
            let key = Self.entryKey(periodKey: periodKey, proxyID: proxy.id)
            let sessionKey = Self.watermarkKey(sessionID: snapshot.sessionID, proxyID: proxy.id)
            Self.accumulate(
                traffic,
                into: &entries[key, default: ProxyTrafficPeriodSummary(periodKey: periodKey, proxyID: proxy.id)],
                watermark: &sessionWatermarks[sessionKey, default: ProxySessionWatermark(updatedAt: now)],
                now: now
            )

            guard let policy = proxy.quotaPolicy, policy.isEnabled,
                  let summary = entries[key], summary.bypassedForPeriodKey != periodKey,
                  policy.isExceeded(bytesUp: summary.bytesUp, bytesDown: summary.bytesDown) else { continue }
            if summary.quotaExceededAt == nil {
                entries[key]?.quotaExceededAt = now
            }
            exceeded.insert(proxy.id)
        }
        prune(now: now, activeSessionID: snapshot.sessionID, activeProxyCount: proxies.count)
        return exceeded
    }

    public func summary(
        for proxy: ProxyEndpoint,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ProxyTrafficPeriodSummary {
        let period = Self.period(for: proxy, now: now, calendar: calendar)
        return summary(for: proxy.id, periodKey: period.periodKey)
    }

    private func summary(for proxyID: ProxyID, periodKey: String) -> ProxyTrafficPeriodSummary {
        let key = Self.entryKey(periodKey: periodKey, proxyID: proxyID)
        return entries[key] ?? ProxyTrafficPeriodSummary(periodKey: periodKey, proxyID: proxyID)
    }

    public func baseline(
        for proxy: ProxyEndpoint,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ProxyTrafficBaseline {
        baseline(for: proxy, sessionID: nil, now: now, calendar: calendar)
    }

    public func baseline(
        for proxy: ProxyEndpoint,
        sessionID: UUID?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ProxyTrafficBaseline {
        let period = Self.period(for: proxy, now: now, calendar: calendar)
        let summary = summary(for: proxy.id, periodKey: period.periodKey)
        let watermark = sessionID.flatMap {
            sessionWatermarks[Self.watermarkKey(sessionID: $0, proxyID: proxy.id)]
        }
        return ProxyTrafficBaseline(
            proxyID: proxy.id,
            periodKey: summary.periodKey,
            bytesUp: summary.bytesUp,
            bytesDown: summary.bytesDown,
            flowCount: summary.flowCount,
            isQuotaBypassed: summary.bypassedForPeriodKey == summary.periodKey,
            sessionID: sessionID,
            sessionWatermarkUp: watermark?.bytesUp ?? 0,
            sessionWatermarkDown: watermark?.bytesDown ?? 0,
            validUntil: period.nextResetDate
        )
    }

    public mutating func resetCurrentPeriod(
        for proxy: ProxyEndpoint,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        // Live sessions still report cumulative counters. Keep their watermarks across the reset.
        let periodKey = Self.period(for: proxy, now: now, calendar: calendar).periodKey
        let key = Self.entryKey(periodKey: periodKey, proxyID: proxy.id)
        entries[key] = ProxyTrafficPeriodSummary(periodKey: periodKey, proxyID: proxy.id)
    }

    public mutating func setBypassed(
        _ bypassed: Bool,
        for proxy: ProxyEndpoint,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        let periodKey = Self.period(for: proxy, now: now, calendar: calendar).periodKey
        let key = Self.entryKey(periodKey: periodKey, proxyID: proxy.id)
        entries[key, default: ProxyTrafficPeriodSummary(periodKey: periodKey, proxyID: proxy.id)]
            .bypassedForPeriodKey = bypassed ? periodKey : nil
    }

    public mutating func clearAll() {
        entries.removeAll()
        sessionWatermarks.removeAll()
    }

    private static func period(for proxy: ProxyEndpoint, now: Date, calendar: Calendar) -> TrafficBillingPeriod {
        TrafficBillingPeriod.current(
            resetDay: proxy.quotaPolicy?.resetDayOfMonth ?? 1,
            now: now,
            calendar: calendar
        )
    }

    /// A smaller counter starts a new sequence. Each direction and flow count can reset independently.
    private static func delta(_ current: UInt64, watermark: inout UInt64) -> UInt64 {
        defer { watermark = current }
        return current >= watermark ? current - watermark : current
    }

    private static func accumulate(
        _ traffic: ProxySessionTraffic,
        into summary: inout ProxyTrafficPeriodSummary,
        watermark: inout ProxySessionWatermark,
        now: Date
    ) {
        summary.bytesUp &+= delta(traffic.bytesUp, watermark: &watermark.bytesUp)
        summary.bytesDown &+= delta(traffic.bytesDown, watermark: &watermark.bytesDown)
        summary.flowCount &+= delta(traffic.flowCount, watermark: &watermark.flowCount)
        watermark.updatedAt = now

        for app in traffic.apps {
            var mark = watermark.apps[app.id] ?? AppWatermark()
            let up = delta(app.bytesUp, watermark: &mark.bytesUp)
            let down = delta(app.bytesDown, watermark: &mark.bytesDown)
            let flows = delta(app.flowCount, watermark: &mark.flowCount)
            watermark.apps[app.id] = mark
            // A replay after a reset or a period change must leave the app list empty.
            guard up > 0 || down > 0 || flows > 0 else { continue }

            let previous = summary.apps[app.id]
            var record = app
            if let previous, previous.lastSeenAt > app.lastSeenAt {
                record = previous
            }
            record.bytesUp = (previous?.bytesUp ?? 0) &+ up
            record.bytesDown = (previous?.bytesDown ?? 0) &+ down
            record.flowCount = (previous?.flowCount ?? 0) &+ flows
            summary.apps[app.id] = record
        }
    }

    private mutating func prune(now: Date, activeSessionID: UUID, activeProxyCount: Int) {
        if entries.count > 12 {
            let byProxy = Dictionary(grouping: entries.values, by: \.proxyID)
            for periods in byProxy.values where periods.count > 12 {
                for old in periods.sorted(by: { $0.periodKey > $1.periodKey }).dropFirst(12) {
                    entries.removeValue(forKey: Self.entryKey(periodKey: old.periodKey, proxyID: old.proxyID))
                }
            }
        }

        // The provider may omit an idle proxy and later report its cumulative counters again.
        let activePrefix = "\(activeSessionID.uuidString)|"
        let cutoff = now.addingTimeInterval(-7 * 24 * 60 * 60)
        for (key, mark) in sessionWatermarks where mark.updatedAt < cutoff && !key.hasPrefix(activePrefix) {
            sessionWatermarks.removeValue(forKey: key)
        }
        let limit = max(256, activeProxyCount * 4)
        let excess = sessionWatermarks.count - limit
        if excess > 0 {
            let olderSessions = sessionWatermarks.filter { !$0.key.hasPrefix(activePrefix) }
            let oldestFirst = olderSessions.sorted { lhs, rhs in
                if lhs.value.updatedAt != rhs.value.updatedAt { return lhs.value.updatedAt < rhs.value.updatedAt }
                return lhs.key > rhs.key
            }
            for old in oldestFirst.prefix(excess) {
                sessionWatermarks.removeValue(forKey: old.key)
            }
        }
    }
}
