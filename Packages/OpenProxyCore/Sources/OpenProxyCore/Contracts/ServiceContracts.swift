import Foundation

/// Full macOS System Extension + Transparent Proxy lifecycle state machine consumed by UI.
public enum TunnelState: Sendable, Equatable {
    case notInstalled
    case needsExtensionApproval
    case needsVPNPermission
    case activating
    case needsRestart
    case stopped
    case connected(appliedRevision: UInt64, sessionID: UUID)
    case missingCredentials(proxyIDs: [ProxyID])
    case error(String)

    public var isRunning: Bool {
        switch self {
        case .connected, .missingCredentials:
            return true
        default:
            return false
        }
    }

    public var shortLabel: String {
        switch self {
        case .notInstalled: return "未安装扩展"
        case .needsExtensionApproval: return "待系统批准扩展"
        case .needsVPNPermission: return "待允许网络配置"
        case .activating: return "激活中…"
        case .needsRestart: return "需重启生效"
        case .stopped: return "已暂停"
        case .connected: return "运行中"
        case .missingCredentials: return "缺少代理凭证"
        case .error: return "异常"
        }
    }
}

public protocol TunnelControlling: Sendable {
    var currentState: TunnelState { get async }
    func stateStream() async -> AsyncStream<TunnelState>
    func installAndActivateExtension() async throws
    func startTunnel(config: RoutingConfig) async throws
    func applyConfig(_ config: RoutingConfig) async throws -> ApplyResult
    func stopTunnel() async throws
    /// Does not depend on Extension responsiveness; immediately tears down NE manager session.
    func emergencyStop() async
    func uninstallExtension() async throws
    func fetchHealth() async throws -> ProviderHealthInfo
}

public protocol CredentialStoring: Sendable {
    func savePassword(_ password: String, forKey key: String) throws
    func loadPassword(forKey key: String) throws -> String?
    func deletePassword(forKey key: String) throws
}

public struct DiscoveredApp: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let id: String
    public let displayName: String
    public let bundleIdentifier: String?
    public let signingIdentifier: String?
    public let bundlePath: String?
    public let executablePath: String
    public let isRunning: Bool
    public let runningPID: Int32?
    public let isCustomPath: Bool
    public let isTranslocated: Bool

    public init(
        id: String? = nil,
        displayName: String,
        bundleIdentifier: String?,
        signingIdentifier: String?,
        bundlePath: String?,
        executablePath: String,
        isRunning: Bool,
        runningPID: Int32? = nil,
        isCustomPath: Bool,
        isTranslocated: Bool = false
    ) {
        self.id = id ?? (bundlePath ?? executablePath)
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.signingIdentifier = signingIdentifier
        self.bundlePath = bundlePath
        self.executablePath = executablePath
        self.isRunning = isRunning
        self.runningPID = runningPID
        self.isCustomPath = isCustomPath
        self.isTranslocated = isTranslocated
    }

    public func makeAppTarget() -> AppTarget {
        if isTranslocated, let sig = signingIdentifier, !sig.isEmpty {
            return .signingIdentifier(sig)
        }
        if let bundlePath, !bundlePath.isEmpty {
            return .bundlePrefix(
                bundlePath: PathNormalizer.normalize(bundlePath),
                bundleIdentifier: bundleIdentifier,
                signingIdentifier: signingIdentifier
            )
        }
        return .executablePath(
            path: PathNormalizer.normalize(executablePath),
            signingIdentifier: signingIdentifier
        )
    }
}

public protocol AppDiscovering: Sendable {
    /// Inspects a dropped or selected `.app` bundle or standalone binary URL.
    func inspectApplication(at url: URL) throws -> DiscoveredApp
    /// Lists currently running user-facing and background apps (including outside-/Applications apps).
    func listRunningApplications() async -> [DiscoveredApp]
    /// Lists installed `.app` bundles under `/Applications` and `~/Applications`.
    func listInstalledApplications() async -> [DiscoveredApp]
    /// Politely asks a running application to quit and relaunch so stuck connections pick up new rules.
    func relaunchApplication(bundlePath: String?, bundleIdentifier: String?, runningPID: Int32?) async throws
}

public protocol ProxyProbing: Sendable {
    func probe(endpoint: ProxyEndpoint, credentials: ProxyCredentials?) async -> ProbeReport
}

public protocol ConnectionObserving: Sendable {
    func fetchSnapshot(sinceCursor: UInt64, maxEvents: Int) async throws -> ConnectionSnapshot
    func clearHistory() async throws
}

public protocol TrafficObserving: Sendable {
    func fetchTrafficUsage() async throws -> TrafficUsageSnapshot
    func syncTrafficBaselines(_ baselines: [ProxyTrafficBaseline]) async throws
}

public protocol TrafficLedgerStoring: Sendable {
    func loadLedger() async throws -> TrafficLedger
    func saveLedger(_ ledger: TrafficLedger) async throws
}

public protocol ConfigEditing: Sendable {
    func loadConfig() async throws -> RoutingConfig
    func saveConfig(_ config: RoutingConfig) async throws -> RoutingConfig
}

public protocol LaunchAtLoginControlling: Sendable {
    var isEnabled: Bool { get }
    func setEnabled(_ enabled: Bool) throws
}

public enum SSHTunnelState: Sendable, Equatable {
    case stopped
    case connecting
    case connected(pid: Int32, localPort: UInt16)
    case reconnecting(attempt: Int, lastError: String?)
    case failed(String)

    public var isActive: Bool {
        switch self {
        case .connecting, .connected, .reconnecting:
            return true
        case .stopped, .failed:
            return false
        }
    }

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

public protocol SSHTunnelManaging: Sendable {
    func currentStates() async -> [ProxyID: SSHTunnelState]
    func stateStream() async -> AsyncStream<[ProxyID: SSHTunnelState]>
    func reconcile(activeProxies: [ProxyEndpoint]) async
    func ensureConnected(_ proxy: ProxyEndpoint) async -> SSHTunnelState
    func restart(_ proxy: ProxyEndpoint) async
    func stop(proxyID: ProxyID) async
    func stopAll() async
    nonisolated func terminateAllSynchronously()
}

public protocol SingBoxTunnelManaging: Sendable {
    func state(for proxyID: ProxyID) async -> SSHTunnelState
    func allStates() async -> [ProxyID: SSHTunnelState]
    func stateStream() async -> AsyncStream<[ProxyID: SSHTunnelState]>
    func reconcile(activeProxies: [ProxyEndpoint]) async
    func ensureConnected(_ proxy: ProxyEndpoint) async -> SSHTunnelState
    func restart(_ proxy: ProxyEndpoint) async -> SSHTunnelState
    func stop(proxyID: ProxyID) async
    func stopAll() async
    func terminateAllSynchronously()
    func resolvedBinaryPath() async -> String?
}

public enum PowerAssertionFailure: Sendable, Equatable {
    case acquireFailed(code: Int32)
    case releaseFailed(code: Int32)
}

public struct PowerAssertionStatus: Sendable, Equatable {
    public let isEnabled: Bool
    public let isHoldingAssertion: Bool
    public let pausedForLowBattery: Bool
    public let failure: PowerAssertionFailure?
    public let sequence: UInt64

    public init(
        isEnabled: Bool = false,
        isHoldingAssertion: Bool = false,
        pausedForLowBattery: Bool = false,
        failure: PowerAssertionFailure? = nil,
        sequence: UInt64 = 0
    ) {
        self.isEnabled = isEnabled
        self.isHoldingAssertion = isHoldingAssertion
        self.pausedForLowBattery = pausedForLowBattery
        self.failure = failure
        self.sequence = sequence
    }

    public func hasSameState(as other: PowerAssertionStatus) -> Bool {
        isEnabled == other.isEnabled
            && isHoldingAssertion == other.isHoldingAssertion
            && pausedForLowBattery == other.pausedForLowBattery
            && failure == other.failure
    }
}

public enum PowerAssertionPolicy: Sendable {
    public static let defaultLowBatteryThreshold: Int = 20

    public static func evaluate(
        isEnabled: Bool,
        pauseOnLowBattery: Bool,
        isOnBattery: Bool,
        batteryPercentage: Int?,
        lowBatteryThreshold: Int = defaultLowBatteryThreshold
    ) -> PowerAssertionStatus {
        guard isEnabled else {
            return PowerAssertionStatus(isEnabled: false, isHoldingAssertion: false, pausedForLowBattery: false)
        }
        if pauseOnLowBattery, isOnBattery, let pct = batteryPercentage, pct <= lowBatteryThreshold {
            return PowerAssertionStatus(isEnabled: true, isHoldingAssertion: false, pausedForLowBattery: true)
        }
        return PowerAssertionStatus(isEnabled: true, isHoldingAssertion: true, pausedForLowBattery: false)
    }
}

public protocol PowerAssertionControlling: Sendable {
    func currentStatus() async -> PowerAssertionStatus
    func statusStream() async -> AsyncStream<PowerAssertionStatus>
    func setEnabled(_ enabled: Bool) async
    func setPauseOnLowBattery(_ enabled: Bool) async
    nonisolated func releaseSynchronously()
}
