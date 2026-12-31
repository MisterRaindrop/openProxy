import AppKit
import Foundation
import Observation
import OpenProxyCore

public enum SidebarSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case apps
    case proxies
    case rules
    case connections
    case settings

    public var id: String { rawValue }

    @MainActor
    public var title: String {
        switch self {
        case .apps: return L10n.t("应用", "Apps")
        case .proxies: return L10n.t("代理", "Proxies")
        case .rules: return L10n.t("规则", "Rules")
        case .connections: return L10n.t("连接", "Connections")
        case .settings: return L10n.t("设置", "Settings")
        }
    }

    @MainActor
    public var subtitle: String {
        switch self {
        case .apps:
            return L10n.t(
                "拖入 .app 或添加 CLI 二进制即可分流，支持多代理出口与按应用 TCP / UDP / QUIC 策略",
                "Drop .app bundles or add CLI binaries to route per app with multi-proxy outlets and TCP / UDP / QUIC policies"
            )
        case .proxies:
            return L10n.t(
                "管理 SOCKS5、HTTP CONNECT、SSH、Hysteria 2 和 VLESS+REALITY 代理、默认出口与主备故障转移",
                "Manage SOCKS5, HTTP CONNECT, SSH, Hysteria 2, and VLESS+REALITY proxies, default outlets, and failover"
            )
        case .rules:
            return L10n.t(
                "有序域名 / IP / CIDR / 端口规则与离线试算（支持同浏览器 TLS SNI 零解密分站代理）",
                "Ordered domain / IP / CIDR / port rules & offline dry-run (zero-decryption TLS SNI per-site routing)"
            )
        case .connections:
            return L10n.t(
                "实时观察活跃连接与内存历史事件，支持一键生成应用代理或域名拦截规则",
                "Inspect live active flows and in-memory history events with one-click proxy or block rules"
            )
        case .settings:
            return L10n.t(
                "管理系统透明代理扩展、应用语言、登录自启、配置导入导出、地址绕过与紧急停用",
                "Manage the system extension, language, launch at login, config import/export, bypass scopes, and emergency stop"
            )
        }
    }

    public var systemImage: String {
        switch self {
        case .apps: return "square.grid.2x2"
        case .proxies: return "globe"
        case .rules: return "list.bullet.indent"
        case .connections: return "waveform.path.ecg"
        case .settings: return "gearshape"
        }
    }
}

public enum ConnectionViewTab: String, CaseIterable, Identifiable, Sendable {
    case active
    case history

    public var id: String { rawValue }

    @MainActor
    public var title: String {
        switch self {
        case .active: return L10n.t("活跃连接", "Active")
        case .history: return L10n.t("历史事件", "History")
        }
    }
}

public enum ConnectionEventFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case proxied
    case systemDefault
    case failedOrRejected

    public var id: String { rawValue }

    @MainActor
    public var title: String {
        switch self {
        case .all: return L10n.t("全部", "All")
        case .proxied: return L10n.t("走代理", "Proxied")
        case .systemDefault: return L10n.t("系统默认", "Default")
        case .failedOrRejected: return L10n.t("失败 / 拦截", "Failed")
        }
    }
}

public enum ProxyFormSheetMode: Identifiable, Sendable {
    case add
    case edit(ProxyEndpoint)

    public var id: String {
        switch self {
        case .add: return "add"
        case .edit(let endpoint): return endpoint.id.uuidString
        }
    }
}

public enum ProfileFormSheetMode: Identifiable, Sendable {
    case add
    case edit(RoutingProfile)

    public var id: String {
        switch self {
        case .add: return "add-profile"
        case .edit(let profile): return profile.id.uuidString
        }
    }
}

public enum DomainRuleFormSheetMode: Identifiable, Sendable {
    case add
    case edit(DomainRule)

    public var id: String {
        switch self {
        case .add: return "add-domain-rule"
        case .edit(let rule): return rule.id.uuidString
        }
    }
}

public struct RecentlyAddedRunningApp: Equatable, Identifiable, Sendable {
    public let id: RuleID
    public let displayName: String
    public let bundlePath: String?
    public let bundleIdentifier: String?
    public let runningPID: Int32?

    public init(
        id: RuleID,
        displayName: String,
        bundlePath: String?,
        bundleIdentifier: String?,
        runningPID: Int32?
    ) {
        self.id = id
        self.displayName = displayName
        self.bundlePath = bundlePath
        self.bundleIdentifier = bundleIdentifier
        self.runningPID = runningPID
    }
}

@MainActor
@Observable
public final class AppViewModel {
    // MARK: - Injected Services

    private let tunnel: any TunnelControlling
    private let credentials: any CredentialStoring
    private let appDiscovery: any AppDiscovering
    private let prober: any ProxyProbing
    private let connections: any ConnectionObserving
    private let configEditor: any ConfigEditing
    private let launchAtLogin: any LaunchAtLoginControlling
    private let sshTunnels: any SSHTunnelManaging
    private let singBoxTunnels: any SingBoxTunnelManaging
    private let trafficObserver: (any TrafficObserving)?
    private let trafficLedgerStore: any TrafficLedgerStoring
    private let powerAssertion: any PowerAssertionControlling

    // MARK: - Navigation & Global State

    public var selectedSection: SidebarSection = .apps
    public var isPreviewFakeMode: Bool

    public var config: RoutingConfig = RoutingConfig(ownerUID: getuid())
    public var desiredRevision: UInt64 = 1
    public var appliedRevision: UInt64 = 0
    public var tunnelState: TunnelState = .notInstalled {
        didSet {
            if case .connected(_, let sessionID) = tunnelState {
                currentTrafficSessionID = sessionID
            } else if !tunnelState.isRunning {
                currentTrafficSessionID = nil
            }
        }
    }
    public var healthInfo: ProviderHealthInfo?
    private var pendingConfigSaves = 0
    public var isSyncingConfig: Bool { pendingConfigSaves > 0 }
    public var isLaunchAtLoginEnabled: Bool = false
    public var keepInMenuBarOnClose: Bool = MenuBarPreferences.keepInMenuBarOnClose
    public var keepSystemAwake: Bool = KeepAwakePreferences.keepSystemAwake
    public var keepAwakePauseOnLowBattery: Bool = KeepAwakePreferences.pauseOnLowBattery
    public var powerAssertionStatus: PowerAssertionStatus = PowerAssertionStatus()

    // MARK: - Apps State

    public var appSearchText: String = ""
    public var recentlyAddedRunningApp: RecentlyAddedRunningApp?
    public var isRelaunchingApp: Bool = false
    public var isShowingAppPicker: Bool = false
    public var runningApps: [DiscoveredApp] = []
    public var installedApps: [DiscoveredApp] = []
    public var isLoadingAppCatalog: Bool = false

    // MARK: - Multi-Proxy & Probe State

    public var isSavingProxy: Bool = false
    public var probingProxyIDs: Set<ProxyID> = []
    public var probeReportsByProxyID: [ProxyID: ProbeReport] = [:]
    public var latestProbeReport: ProbeReport?
    public var proxySheetMode: ProxyFormSheetMode?
    public var sshTunnelStatesByProxyID: [ProxyID: SSHTunnelState] = [:]
    public var singBoxTunnelStatesByProxyID: [ProxyID: SSHTunnelState] = [:]
    public var singBoxBinaryPath: String?
    // Both managers share user intent. Quota enforcement never changes it.
    private var manuallyStartedSSHTunnelIDs: Set<ProxyID> = []
    private var manuallyPausedSSHTunnelIDs: Set<ProxyID> = []

    // MARK: - Traffic & Quotas

    private enum TrafficPreferenceKey {
        static let displayMode = "openproxy.traffic.displayMode"
        static let defaultQuotaDirection = "openproxy.traffic.defaultQuotaDirection"
        static let showAppBreakdownInProxyCards = "openproxy.traffic.showAppBreakdownInProxyCards"
        static let enableQuotaWarnings = "openproxy.traffic.enableQuotaWarnings"
    }

    public var trafficDisplayMode: TrafficDisplayMode {
        didSet { UserDefaults.standard.set(trafficDisplayMode.rawValue, forKey: TrafficPreferenceKey.displayMode) }
    }
    public var defaultQuotaDirection: TrafficQuotaDirection {
        didSet { UserDefaults.standard.set(defaultQuotaDirection.rawValue, forKey: TrafficPreferenceKey.defaultQuotaDirection) }
    }
    public var showAppBreakdownInProxyCards: Bool {
        didSet { UserDefaults.standard.set(showAppBreakdownInProxyCards, forKey: TrafficPreferenceKey.showAppBreakdownInProxyCards) }
    }
    public var enableQuotaWarnings: Bool {
        didSet { UserDefaults.standard.set(enableQuotaWarnings, forKey: TrafficPreferenceKey.enableQuotaWarnings) }
    }

    public var trafficLedger: TrafficLedger = TrafficLedger()
    public var exceededProxyIDs: Set<ProxyID> = []
    private var notifiedMilestones: Set<String> = []
    private var syncedTrafficPeriods: [ProxyID: String] = [:]
    private var currentTrafficSessionID: UUID? {
        didSet {
            if currentTrafficSessionID != oldValue { syncedTrafficPeriods.removeAll() }
        }
    }
    private var clearedSessionWatermarks: [String: TrafficLedger.ProxySessionWatermark] = [:]
    private var trafficFetchGeneration: UInt64 = 0
    private var trafficLedgerLoadFailed = false
    private var unreadableLedgerMessage: String {
        L10n.t(
            "读取流量账本失败，已暂停写入并阻止限额代理。请恢复或清空账本。",
            "Unable to load the traffic ledger. Writes are paused and proxies with quotas are blocked until the ledger is restored or cleared."
        )
    }

    // MARK: - Profile & Rules Sheet State

    public var profileSheetMode: ProfileFormSheetMode?
    public var domainRuleSheetMode: DomainRuleFormSheetMode?

    // MARK: - Connections State

    public var activeFlows: [ActiveFlowInfo] = []
    public var connectionEvents: [ConnectionEvent] = []
    public var connectionSessionID: UUID?
    public var connectionCursor: UInt64 = 0
    public var droppedEventCount: UInt64 = 0
    public var isConnectionsViewVisible: Bool = false
    public var isConnectionPollingPaused: Bool = false
    public var connectionTab: ConnectionViewTab = .history
    public var connectionFilter: ConnectionEventFilter = .all
    public var connectionSearchText: String = ""
    public var selectedActiveFlowID: UUID?
    public var selectedEventID: UUID?

    // MARK: - Extension & Feedback State

    public var isBusyWithExtension: Bool = false
    public var toastMessage: String?
    public var bannerErrorMessage: String?

    // MARK: - Internal Tasks

    private var hasStarted = false
    private var isShuttingDown = false
    private let ruleSync = TunnelRuleSyncQueue()
    private var isIntentionallyStoppingTunnel: Bool { isShuttingDown || ruleSync.isStopping }
    private var autoReconnectTask: Task<Void, Never>?
    private var reconnectPolicy = TunnelReconnectPolicy()
    private var syncingTunnelRevision: UInt64?
    private var stateObservationTask: Task<Void, Never>?
    private var sshStateObservationTask: Task<Void, Never>?
    private var singBoxStateObservationTask: Task<Void, Never>?
    private var powerAssertionObservationTask: Task<Void, Never>?
    private var powerAssertionSyncTask: Task<Void, Never>?
    private var powerAssertionDesiredRevision: UInt64 = 0
    private var powerAssertionAppliedRevision: UInt64 = 0
    private var powerAssertionLastSequence: UInt64 = 0
    private var powerAssertionPendingToast = false
    private var isShowingKeepAwakeToast = false
    private var connectionPollingTask: Task<Void, Never>?
    private var trafficPollingTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?

    public init(
        tunnel: any TunnelControlling,
        credentials: any CredentialStoring,
        appDiscovery: any AppDiscovering,
        prober: any ProxyProbing,
        connections: any ConnectionObserving,
        configEditor: any ConfigEditing,
        launchAtLogin: any LaunchAtLoginControlling = FakeLaunchAtLoginController(),
        sshTunnels: any SSHTunnelManaging = FakeSSHTunnelManager(),
        singBoxTunnels: any SingBoxTunnelManaging = FakeSingBoxTunnelManager(),
        trafficObserver: (any TrafficObserving)? = nil,
        trafficLedgerStore: any TrafficLedgerStoring = FakeTrafficLedgerStore(),
        powerAssertion: any PowerAssertionControlling = FakePowerAssertionController(),
        isPreviewFakeMode: Bool = false
    ) {
        self.tunnel = tunnel
        self.credentials = credentials
        self.appDiscovery = appDiscovery
        self.prober = prober
        self.connections = connections
        self.configEditor = configEditor
        self.launchAtLogin = launchAtLogin
        self.sshTunnels = sshTunnels
        self.singBoxTunnels = singBoxTunnels
        self.trafficObserver = trafficObserver
        self.trafficLedgerStore = trafficLedgerStore
        self.powerAssertion = powerAssertion
        let defaults = UserDefaults.standard
        self.trafficDisplayMode = defaults.string(forKey: TrafficPreferenceKey.displayMode)
            .flatMap(TrafficDisplayMode.init(rawValue:)) ?? .both
        self.defaultQuotaDirection = defaults.string(forKey: TrafficPreferenceKey.defaultQuotaDirection)
            .flatMap(TrafficQuotaDirection.init(rawValue:)) ?? .total
        self.showAppBreakdownInProxyCards = defaults.object(forKey: TrafficPreferenceKey.showAppBreakdownInProxyCards) as? Bool ?? true
        self.enableQuotaWarnings = defaults.object(forKey: TrafficPreferenceKey.enableQuotaWarnings) as? Bool ?? true
        self.isPreviewFakeMode = isPreviewFakeMode
        self.isLaunchAtLoginEnabled = launchAtLogin.isEnabled
    }

    // MARK: - Computed Status Properties

    /// True when master switch is ON and tunnel is stopped simply because no enabled app/domain rule routes through a proxy/block yet.
    public var isAwaitingAppProxyAssignment: Bool {
        tunnelState.stopReason(for: config) == .awaitingProxy
    }

    public var isTunnelUnexpectedlyDisconnected: Bool {
        tunnelState.stopReason(for: config) == .disconnected
    }

    public var effectiveStatusLabel: String {
        switch tunnelState.stopReason(for: config) {
        case .paused:
            return L10n.t("已暂停", "Paused")
        case .awaitingProxy:
            return L10n.t("待为应用指定代理", "Awaiting App Proxy")
        case .disconnected, nil:
            return tunnelState.localizedShortLabel
        }
    }

    public var effectiveStatusTone: StatusTone {
        if isTunnelUnexpectedlyDisconnected { return .red }
        if isAwaitingAppProxyAssignment {
            return .amber
        }
        return tunnelState.statusTone
    }

    public var effectiveStatusIsPulsing: Bool {
        tunnelState.isTransitioning
    }

    public var effectiveFooterExtensionText: String {
        if isTunnelUnexpectedlyDisconnected { return L10n.proxyDisconnected }
        if isAwaitingAppProxyAssignment {
            return L10n.t("待为应用指定代理", "Awaiting App Proxy")
        }
        switch tunnelState {
        case .connected:
            return L10n.t("网络扩展正常", "Extension Active")
        case .stopped:
            return L10n.t("网络扩展就绪", "Extension Ready")
        case .activating:
            return L10n.t("正在激活扩展…", "Activating…")
        case .notInstalled:
            return L10n.t("尚未安装扩展", "Not Installed")
        case .needsExtensionApproval:
            return L10n.t("等待系统审批", "Needs Approval")
        case .needsVPNPermission:
            return L10n.t("等待网络授权", "Needs Permission")
        case .needsRestart:
            return L10n.t("需重启生效", "Restart Needed")
        case .missingCredentials:
            return L10n.t("缺少代理凭证", "Missing Credentials")
        case .error:
            return L10n.t("扩展状态异常", "Extension Error")
        }
    }

    public var enabledProxiedAppCount: Int {
        guard config.isMasterEnabled else { return 0 }
        return config.appRules.filter { rule in
            guard rule.isEnabled else { return false }
            if case .systemDefault = rule.outlet { return false }
            return true
        }.count
    }

    public var activeProfile: RoutingProfile? {
        guard let activeID = config.activeProfileID else { return nil }
        return config.profiles.first(where: { $0.id == activeID })
    }

    public var filteredAppRules: [AppRule] {
        let query = appSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return config.appRules }
        return config.appRules.filter { rule in
            if rule.displayName.lowercased().contains(query) { return true }
            if rule.displayPath.lowercased().contains(query) { return true }
            if let bid = rule.bundleIdentifier?.lowercased(), bid.contains(query) { return true }
            return false
        }
    }

    public var isConfigOutOfSync: Bool {
        tunnelState.isRunning && desiredRevision > appliedRevision
    }

    public var defaultProxyDisplayName: String {
        config.defaultProxy?.name ?? L10n.t("系统默认路径", "System Default")
    }

    public var filteredConnectionEvents: [ConnectionEvent] {
        let query = connectionSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return connectionEvents.filter { event in
            let matchesFilter: Bool
            switch connectionFilter {
            case .all:
                matchesFilter = true
            case .proxied:
                matchesFilter = event.action == .proxied
            case .systemDefault:
                matchesFilter = event.action == .systemDefault
            case .failedOrRejected:
                matchesFilter = event.action == .failed || event.action == .rejected
            }
            guard matchesFilter else { return false }
            guard !query.isEmpty else { return true }
            return event.appName.lowercased().contains(query)
                || event.destination.lowercased().contains(query)
                || event.outletLabel.lowercased().contains(query)
                || event.reason.lowercased().contains(query)
        }
    }

    public var selectedConnectionEvent: ConnectionEvent? {
        if let id = selectedEventID, let hit = filteredConnectionEvents.first(where: { $0.id == id }) {
            return hit
        }
        return filteredConnectionEvents.first
    }

    public var selectedActiveFlow: ActiveFlowInfo? {
        if let id = selectedActiveFlowID, let hit = activeFlows.first(where: { $0.id == id }) {
            return hit
        }
        return activeFlows.first
    }

    // MARK: - Lifecycle

    public func start() async {
        guard !hasStarted, !isShuttingDown else { return }
        hasStarted = true

        isLaunchAtLoginEnabled = launchAtLogin.isEnabled
        singBoxBinaryPath = await singBoxTunnels.resolvedBinaryPath()

        var migrationError: String?
        do {
            config = try await configEditor.loadConfig()
            if config.proxies.contains(where: { $0.isSingBoxTunnel && $0.hasEmbeddedManagedSecrets }) {
                do {
                    config = try await saveConfigWithCredentials(config)
                } catch {
                    // Keep the original draft for a retry. All later saves also run migration.
                    migrationError = L10n.t(
                        "隧道凭据迁移失败，原配置仍含明文凭据：\(error.localizedDescription)",
                        "Tunnel credential migration failed. The original configuration still contains plaintext credentials: \(error.localizedDescription)"
                    )
                }
            }
            desiredRevision = config.revision
        } catch {
            bannerErrorMessage = L10n.t(
                "读取配置失败：\(error.localizedDescription)",
                "Failed to load configuration: \(error.localizedDescription)"
            )
        }

        do {
            trafficLedger = try await trafficLedgerStore.loadLedger()
        } catch {
            // Never replace an unreadable or newer ledger with an empty one on the next poll.
            trafficLedgerLoadFailed = true
            bannerErrorMessage = unreadableLedgerMessage
        }
        recomputeExceededProxyIDs()

        tunnelState = await tunnel.currentState
        updateAppliedRevision(from: tunnelState)
        if tunnelState.isRunning {
            await refreshTrafficUsageNow()
            if syncedTrafficPeriods.isEmpty {
                await syncTrafficBaselinesToExtension()
            }
        }

        guard !isShuttingDown else { return }
        stateObservationTask?.cancel()
        stateObservationTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.tunnel.stateStream()
            for await newState in stream {
                if Task.isCancelled { break }
                await self.handleTunnelStateUpdate(newState)
            }
        }

        sshStateObservationTask?.cancel()
        sshStateObservationTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.sshTunnels.stateStream()
            for await newStates in stream {
                if Task.isCancelled { break }
                self.sshTunnelStatesByProxyID = newStates
            }
        }

        singBoxStateObservationTask?.cancel()
        singBoxStateObservationTask = Task { [weak self] in
            guard let stream = await self?.singBoxTunnels.stateStream() else { return }
            for await newStates in stream {
                guard let self, !Task.isCancelled else { break }
                self.singBoxTunnelStatesByProxyID = newStates
            }
        }

        powerAssertionObservationTask?.cancel()
        powerAssertionObservationTask = Task { [weak self] in
            guard let stream = await self?.powerAssertion.statusStream() else { return }
            for await status in stream {
                guard let self, !Task.isCancelled else { break }
                self.acceptPowerAssertionStatus(status)
            }
        }

        schedulePowerAssertionSync(showResultToast: false)
        await powerAssertionSyncTask?.value

        if tunnelState.isRunning { await refreshHealthQuietly() }
        if isTunnelUnexpectedlyDisconnected || needsRuleSync {
            _ = await requestTunnelSync().value
        } else {
            await reconcileManagedTunnels()
        }
        if let migrationError { bannerErrorMessage = migrationError }
        if trafficLedgerLoadFailed, bannerErrorMessage == nil { bannerErrorMessage = unreadableLedgerMessage }

        if !isShuttingDown, trafficObserver != nil {
            trafficPollingTask = Task { [weak self] in
                while !Task.isCancelled && self != nil {
                    if let self, self.tunnelState.isRunning {
                        await self.refreshTrafficUsageNow()
                    }
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        }
    }

    public func stopObserving() {
        isShuttingDown = true
        ruleSync.cancel()
        reconnectPolicy.endSession()
        cancelAutoReconnect()
        stateObservationTask?.cancel()
        stateObservationTask = nil
        sshStateObservationTask?.cancel()
        sshStateObservationTask = nil
        singBoxStateObservationTask?.cancel()
        singBoxStateObservationTask = nil
        powerAssertionObservationTask?.cancel()
        powerAssertionObservationTask = nil
        powerAssertionSyncTask?.cancel()
        powerAssertionSyncTask = nil
        powerAssertionPendingToast = false
        isShowingKeepAwakeToast = false
        connectionPollingTask?.cancel()
        connectionPollingTask = nil
        trafficPollingTask?.cancel()
        trafficPollingTask = nil
        toastDismissTask?.cancel()
        toastDismissTask = nil
    }

    /// Invoked during app termination to enforce the "App exits -> tunnel stops" invariant.
    public func shutdownForTermination() async {
        stopObserving()
        await refreshTrafficUsageNow()
        await stopAllTunnels()
    }

    private func stopAllTunnels() async {
        beginIntentionalStop()
        defer { ruleSync.endStop() }
        await sshTunnels.stopAll()
        await singBoxTunnels.stopAll()
        do {
            try await tunnel.stopTunnel()
        } catch {
            await tunnel.emergencyStop()
        }
        healthInfo = nil
    }

    private func beginIntentionalStop() {
        ruleSync.beginStop()
        reconnectPolicy.endSession()
        cancelAutoReconnect()
    }

    private func cancelAutoReconnect() {
        autoReconnectTask?.cancel()
        autoReconnectTask = nil
        reconnectPolicy.resetDeferrals()
    }

    private var isReconnectBusy: Bool {
        isBusyWithExtension || isSyncingConfig || ruleSync.isSyncing
    }

    private func scheduleAutoReconnect() {
        guard autoReconnectTask == nil else { return }
        autoReconnectTask = Task { [weak self, tunnel] in
            do {
                try await Task.sleep(for: TunnelReconnectPolicy.delay)
            } catch { return }
            let liveState = await tunnel.currentState
            guard let self, !Task.isCancelled else { return }
            self.autoReconnectTask = nil
            guard liveState == .stopped, self.isTunnelUnexpectedlyDisconnected,
                  !self.isIntentionallyStoppingTunnel else { return }
            switch self.reconnectPolicy.nextAction(isBusy: self.isReconnectBusy) {
            case .wait: self.scheduleAutoReconnect()
            case .reconnect: await self.reconnectTunnel()
            case .exhausted: break
            }
        }
    }

    private func refreshTunnelState() async {
        let liveState = await tunnel.currentState
        if liveState != tunnelState { await handleTunnelStateUpdate(liveState) }
    }

    private func handleTunnelStateUpdate(_ newState: TunnelState) async {
        let previous = tunnelState
        tunnelState = newState
        updateAppliedRevision(from: newState)
        let disconnected = reconnectPolicy.didDisconnect(
            from: previous, to: newState, config: config, intentionallyStopping: isIntentionallyStoppingTunnel
        )
        if !isTunnelUnexpectedlyDisconnected {
            cancelAutoReconnect()
        } else if disconnected {
            scheduleAutoReconnect()
        }
        if case .connected(_, let sessionID) = newState {
            // Same-session config changes sync after applyConfig returns.
            if case .connected(_, sessionID) = previous { return }
            if !trafficLedgerLoadFailed { bannerErrorMessage = nil }
            syncedTrafficPeriods.removeAll()
            await refreshTrafficUsageNow()
            if syncedTrafficPeriods.isEmpty {
                await syncTrafficBaselinesToExtension()
            }
            await refreshHealthQuietly()
        } else if !newState.isRunning {
            healthInfo = nil
            syncedTrafficPeriods.removeAll()
        }
        guard newState == tunnelState, !isIntentionallyStoppingTunnel else { return }
        if disconnected {
            await reconcileManagedTunnels()
        } else if newState.isRunning, newState != previous, syncingTunnelRevision != config.revision {
            if needsRuleSync {
                // A refresh inside the worker can deliver this event.
                requestTunnelSync()
            } else if !previous.isRunning {
                await reconcileManagedTunnels()
            }
        }
    }

    private var needsRuleSync: Bool {
        tunnelState.needsRuleSync(for: config, appliedRevision: appliedRevision == 0 ? nil : appliedRevision)
    }

    private func updateAppliedRevision(from state: TunnelState) {
        if case .connected(let applied, _) = state {
            appliedRevision = applied
        } else if !state.isRunning {
            // A previous session cannot confirm the next session's rules.
            appliedRevision = 0
        }
    }

    // MARK: - Monthly Traffic Accounting

    public func trafficSummary(for proxy: ProxyEndpoint) -> ProxyTrafficPeriodSummary {
        trafficLedger.summary(for: proxy)
    }

    public func isProxyQuotaBypassed(_ proxy: ProxyEndpoint) -> Bool {
        let summary = trafficSummary(for: proxy)
        return summary.bypassedForPeriodKey == summary.periodKey
    }

    public func isProxyQuotaExceeded(_ proxy: ProxyEndpoint) -> Bool {
        guard let policy = proxy.quotaPolicy, policy.isEnabled else { return false }
        guard !trafficLedgerLoadFailed else { return true }
        let summary = trafficSummary(for: proxy)
        return summary.bypassedForPeriodKey != summary.periodKey
            && policy.isExceeded(bytesUp: summary.bytesUp, bytesDown: summary.bytesDown)
    }

    public func trafficQuotaProgress(
        for proxy: ProxyEndpoint
    ) -> (countedBytes: UInt64, limitBytes: UInt64, ratio: Double, tone: StatusTone)? {
        guard let policy = proxy.quotaPolicy, policy.isEnabled, policy.monthlyLimitBytes > 0 else { return nil }
        let summary = trafficSummary(for: proxy)
        let counted = policy.countedBytes(bytesUp: summary.bytesUp, bytesDown: summary.bytesDown)
        let ratio = policy.usageRatio(bytesUp: summary.bytesUp, bytesDown: summary.bytesDown)
        let tone: StatusTone = ratio >= 0.95 ? .red : (ratio >= 0.8 ? .amber : .green)
        return (counted, policy.monthlyLimitBytes, ratio, tone)
    }

    private func recomputeExceededProxyIDs() {
        exceededProxyIDs = Set(config.proxies.filter { isProxyQuotaExceeded($0) }.map(\.id))
    }

    private func syncTrafficBaselinesToExtension() async {
        guard let trafficObserver else { return }
        let now = Date()
        // Clearing the file must still discount bytes already seen in this live session.
        var ledger = trafficLedger
        if !clearedSessionWatermarks.isEmpty { ledger.sessionWatermarks = clearedSessionWatermarks }
        let sessionID = currentTrafficSessionID
        let baselines = config.proxies.compactMap { proxy -> ProxyTrafficBaseline? in
            // A missing baseline blocks the proxy, even if the extension previously had a bypass.
            if trafficLedgerLoadFailed && proxy.quotaPolicy?.isEnabled == true { return nil }
            return ledger.baseline(for: proxy, sessionID: sessionID, now: now)
        }
        do {
            try await trafficObserver.syncTrafficBaselines(baselines)
            guard sessionID == currentTrafficSessionID else { return }
            syncedTrafficPeriods = Dictionary(
                baselines.map { ($0.proxyID, $0.periodKey) }, uniquingKeysWith: { first, _ in first }
            )
        } catch {
            // Retry on the next successful poll, including a failed same-period reset or bypass.
            syncedTrafficPeriods.removeAll()
        }
    }

    @discardableResult
    public func refreshTrafficUsageNow() async -> Bool {
        guard tunnelState.isRunning, let trafficObserver else { return true }
        trafficFetchGeneration &+= 1
        let generation = trafficFetchGeneration
        guard let snapshot = try? await trafficObserver.fetchTrafficUsage(),
              !Task.isCancelled, generation == trafficFetchGeneration else { return false }
        currentTrafficSessionID = snapshot.sessionID

        // Clearing the file must not turn a cumulative session replay into new usage.
        if !clearedSessionWatermarks.isEmpty {
            let prefix = snapshot.sessionID.uuidString + "|"
            trafficLedger.sessionWatermarks = clearedSessionWatermarks.filter { $0.key.hasPrefix(prefix) }
            clearedSessionWatermarks.removeAll()
        }
        let previouslyExceeded = exceededProxyIDs
        let exceeded = trafficLedger.merge(snapshot: snapshot, proxies: config.proxies)
        exceededProxyIDs = exceeded
        // A partial snapshot only reports exceedances for the proxies it contains.
        if trafficLedgerLoadFailed || snapshot.proxies.count < config.proxies.count {
            recomputeExceededProxyIDs()
        }
        if !trafficLedgerLoadFailed {
            try? await trafficLedgerStore.saveLedger(trafficLedger)
        }

        for proxy in config.proxies where exceededProxyIDs.contains(proxy.id) && quotaBlocksManagedTunnel(proxy) {
            // The first over-limit snapshot can arrive before the manager's state stream.
            if !previouslyExceeded.contains(proxy.id) || managedTunnelState(for: proxy).isActive {
                await stopManagedTunnel(proxy)
            }
        }
        if enableQuotaWarnings { notifyQuotaMilestones() }
        if config.proxies.contains(where: { syncedTrafficPeriods[$0.id] != trafficSummary(for: $0).periodKey }) {
            await syncTrafficBaselinesToExtension()
        }
        if !isSyncingConfig, !previouslyExceeded.isSubset(of: exceededProxyIDs) {
            await reconcileManagedTunnels()
        }
        return true
    }

    private func notifyQuotaMilestones() {
        var messages: [String] = []
        for proxy in config.proxies {
            guard let progress = trafficQuotaProgress(for: proxy), progress.ratio >= 0.8 else { continue }
            let periodKey = trafficSummary(for: proxy).periodKey
            var reached: [String] = []
            for milestone in [80, 95, 100] where progress.ratio >= Double(milestone) / 100 {
                let key = "\(proxy.id.uuidString)|\(periodKey)|\(milestone)"
                if notifiedMilestones.insert(key).inserted { reached.append("\(milestone)%") }
            }
            guard !reached.isEmpty else { continue }
            let percentages = reached.joined(separator: " / ")
            var message = L10n.t(
                "「\(proxy.name)」本期流量已达到配额的 \(percentages)",
                "\"\(proxy.name)\" reached \(percentages) of its traffic quota for this period."
            )
            if isProxyQuotaExceeded(proxy) {
                message += L10n.t("，已暂停代理", " Proxy blocked.")
            }
            messages.append(message)
        }
        if !messages.isEmpty { showToast(messages.joined(separator: "\n")) }
    }

    private func prepareTrafficReset() async -> Bool {
        let refreshed = await refreshTrafficUsageNow()
        if !refreshed {
            showToast(L10n.t(
                "无法同步系统扩展实时流量，请稍后重试重置",
                "Could not sync live traffic from the system extension; reset cancelled"
            ))
        }
        return refreshed
    }

    public func resetProxyTraffic(for proxyID: ProxyID) async {
        guard !trafficLedgerLoadFailed else {
            bannerErrorMessage = unreadableLedgerMessage
            return
        }
        guard let proxy = config.proxy(id: proxyID), await prepareTrafficReset() else { return }
        trafficLedger.resetCurrentPeriod(for: proxy)
        await applyTrafficChange(L10n.t(
            "已重置「\(proxy.name)」本期流量", "Reset traffic for \"\(proxy.name)\" for this period"
        ))
    }

    public func setProxyQuotaBypassed(_ bypassed: Bool, for proxyID: ProxyID) async {
        guard !trafficLedgerLoadFailed else {
            bannerErrorMessage = unreadableLedgerMessage
            return
        }
        guard let proxy = config.proxy(id: proxyID) else { return }
        if tunnelState.isRunning { await refreshTrafficUsageNow() }
        trafficLedger.setBypassed(bypassed, for: proxy)
        await applyTrafficChange(
            bypassed
                ? L10n.t("本期已忽略「\(proxy.name)」的流量限制", "Bypassed the quota for \"\(proxy.name)\" for this period")
                : L10n.t("已恢复「\(proxy.name)」的流量限制", "Restored quota enforcement for \"\(proxy.name)\"")
        )
    }

    public func clearAllTrafficLedger() async {
        guard await prepareTrafficReset() else { return }
        if !trafficLedger.sessionWatermarks.isEmpty {
            clearedSessionWatermarks = trafficLedger.sessionWatermarks
        }
        trafficLedger.clearAll()
        await applyTrafficChange(L10n.t("已清空全部流量统计", "Cleared all traffic statistics"), clearing: true)
    }

    private func applyTrafficChange(_ message: String, clearing: Bool = false) async {
        trafficFetchGeneration &+= 1
        if !trafficLedgerLoadFailed || clearing, (try? await trafficLedgerStore.saveLedger(trafficLedger)) != nil {
            if clearing {
                trafficLedgerLoadFailed = false
                if bannerErrorMessage == unreadableLedgerMessage { bannerErrorMessage = nil }
            }
            showToast(message)
        } else if trafficLedgerLoadFailed {
            bannerErrorMessage = unreadableLedgerMessage
        } else {
            bannerErrorMessage = L10n.t(
                "流量变更仅在本次运行中生效，未能写入账本",
                "Traffic changes apply to this session only. The ledger could not be saved."
            )
        }
        recomputeExceededProxyIDs()
        await syncTrafficBaselinesToExtension()
        await reconcileManagedTunnels()
    }

    // MARK: - Config Persistence & Reconciliation

    /// All writes, including retries after a failed startup migration, pass through here.
    private func saveConfigWithCredentials(
        _ draft: RoutingConfig,
        proxyPassword: (key: String, value: String)? = nil
    ) async throws -> RoutingConfig {
        var updated = draft
        var writes: [String: String] = [:]
        if let proxyPassword { writes[proxyPassword.key] = proxyPassword.value }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for index in updated.proxies.indices {
            let proxy = updated.proxies[index]
            guard proxy.isSingBoxTunnel, proxy.hasEmbeddedManagedSecrets else { continue }
            let key = proxy.credentialKey ?? Self.credentialKey(for: proxy.id)
            let secrets = ManagedTunnelSecrets(
                hysteria2Password: proxy.hysteria2?.password,
                vlessUUID: proxy.vlessReality?.uuid,
                vlessPublicKey: proxy.vlessReality?.publicKey,
                vlessShortID: proxy.vlessReality?.shortID
            )
            writes[key] = String(decoding: try encoder.encode(secrets), as: UTF8.self)
            updated.proxies[index] = proxy.strippingSingBoxSecrets()
            updated.proxies[index].credentialKey = key
        }

        // An import can change several entries. Undo earlier writes if any write or the disk save fails.
        var previous: [(key: String, value: String?)] = []
        do {
            for (key, value) in writes {
                let oldValue = try credentials.loadPassword(forKey: key)
                guard oldValue != value else { continue }
                try credentials.savePassword(value, forKey: key)
                previous.append((key, oldValue))
            }
            return try await configEditor.saveConfig(updated)
        } catch {
            for (key, oldValue) in previous {
                if let oldValue {
                    try? credentials.savePassword(oldValue, forKey: key)
                } else {
                    try? credentials.deletePassword(forKey: key)
                }
            }
            throw error
        }
    }

    @discardableResult
    private func persistAndApply(
        syncActiveProfile: Bool = true,
        proxyPassword: (key: String, value: String)? = nil,
        pausing: Bool = false,
        afterSave: () async -> Void = {},
        _ mutate: (inout RoutingConfig) -> Void
    ) async -> Bool {
        pendingConfigSaves += 1
        defer { pendingConfigSaves -= 1 }

        var updated = config
        mutate(&updated)
        if syncActiveProfile {
            Self.syncActiveProfileSnapshot(in: &updated)
        }
        updated.ownerUID = getuid()
        updated.revision = max(config.revision + 1, desiredRevision + 1)
        if !updated.hasAnyEnabledProxyRule { cancelAutoReconnect() }

        do {
            let saved = try await saveConfigWithCredentials(updated, proxyPassword: proxyPassword)
            config = saved
            desiredRevision = saved.revision
        } catch {
            bannerErrorMessage = L10n.t(
                "保存配置失败：\(error.localizedDescription)",
                "Failed to save configuration: \(error.localizedDescription)"
            )
            return false
        }

        recomputeExceededProxyIDs()
        await afterSave()
        if pausing {
            if tunnelState.isRunning { await refreshTrafficUsageNow() }
            await stopAllTunnels()
            return true
        }
        _ = await requestTunnelSync().value
        return true
    }

    // MARK: - Managed Tunnel Lifecycle

    public func sshTunnelState(for proxyID: ProxyID) -> SSHTunnelState {
        sshTunnelStatesByProxyID[proxyID] ?? .stopped
    }

    public func managedTunnelState(for proxy: ProxyEndpoint) -> SSHTunnelState {
        if proxy.isSSHTunnel { return sshTunnelState(for: proxy.id) }
        if proxy.isSingBoxTunnel { return singBoxTunnelStatesByProxyID[proxy.id] ?? .stopped }
        return .stopped
    }

    private func quotaBlocksManagedTunnel(_ proxy: ProxyEndpoint) -> Bool {
        proxy.isManagedTunnel && proxy.quotaPolicy?.exceededAction == .blockAndStopSSH && isProxyQuotaExceeded(proxy)
    }

    private func canStartManagedTunnel(_ proxy: ProxyEndpoint) -> Bool {
        guard proxy.isManagedTunnel else { return false }
        guard quotaBlocksManagedTunnel(config.proxy(id: proxy.id) ?? proxy) else { return true }
        showToast(L10n.t(
            "「\(proxy.name)」已达到流量上限，解除限制后才能连接隧道",
            "\"\(proxy.name)\" reached its quota. Lift the limit to connect the tunnel."
        ))
        return false
    }

    private func desiredActiveManagedTunnelProxies(matching kind: (ProxyEndpoint) -> Bool) -> [ProxyEndpoint] {
        // Keep manual connections independent. Resume automatic upstreams once
        // the provider has installed the bypass targets for the active rules.
        let automatic = config.isMasterEnabled && (!config.hasAnyEnabledProxyRule || tunnelState.isRunning)
        return config.proxies.filter { proxy in
            guard kind(proxy) else { return false }
            if manuallyPausedSSHTunnelIDs.contains(proxy.id) || quotaBlocksManagedTunnel(proxy) {
                return false
            }
            return automatic || manuallyStartedSSHTunnelIDs.contains(proxy.id)
        }
    }

    private func reconcileManagedTunnels() async {
        guard !isIntentionallyStoppingTunnel, !Task.isCancelled else { return }
        let revision = config.revision
        let validManagedIDs = Set(config.proxies.filter(\.isManagedTunnel).map(\.id))
        manuallyStartedSSHTunnelIDs.formIntersection(validManagedIDs)
        manuallyPausedSSHTunnelIDs.formIntersection(validManagedIDs)

        let activeSSH = desiredActiveManagedTunnelProxies(matching: \.isSSHTunnel)
        await sshTunnels.reconcile(activeProxies: activeSSH)
        // A newer save must publish its own bypass targets first.
        guard revision == config.revision, !isIntentionallyStoppingTunnel, !Task.isCancelled else { return }
        // Quota or manual intent may have changed while awaiting the SSH manager.
        let activeSingBox = desiredActiveManagedTunnelProxies(matching: \.isSingBoxTunnel)
        await singBoxTunnels.reconcile(activeProxies: activeSingBox)
    }

    private func markManagedTunnelStarted(_ id: ProxyID) {
        manuallyPausedSSHTunnelIDs.remove(id)
        manuallyStartedSSHTunnelIDs.insert(id)
    }

    private func ensureManagedTunnelConnected(_ proxy: ProxyEndpoint) async -> SSHTunnelState? {
        guard canStartManagedTunnel(proxy) else { return nil }
        markManagedTunnelStarted(proxy.id)
        if proxy.isSSHTunnel { return await sshTunnels.ensureConnected(proxy) }
        return await singBoxTunnels.ensureConnected(proxy)
    }

    private func stopManagedTunnel(_ proxy: ProxyEndpoint) async {
        if proxy.isSSHTunnel {
            await sshTunnels.stop(proxyID: proxy.id)
        } else if proxy.isSingBoxTunnel {
            await singBoxTunnels.stop(proxyID: proxy.id)
        }
    }

    public func connectManagedTunnel(_ proxy: ProxyEndpoint) async {
        guard let state = await ensureManagedTunnelConnected(proxy) else { return }
        showManagedTunnelResult(state, for: proxy)
    }

    private func showManagedTunnelResult(_ state: SSHTunnelState, for proxy: ProxyEndpoint) {
        switch state {
        case .connected(_, let port):
            showToast(L10n.t(
                "隧道「\(proxy.name)」已连接（127.0.0.1:\(port)）",
                "Tunnel \"\(proxy.name)\" connected (127.0.0.1:\(port))"
            ))
        case .failed(let reason):
            showToast(L10n.t("隧道「\(proxy.name)」连接失败：\(reason)", "Tunnel \"\(proxy.name)\" failed: \(reason)"))
        case .reconnecting(_, let reason):
            showToast(L10n.t(
                "隧道「\(proxy.name)」正在重连：\(reason ?? "等待远端响应")",
                "Tunnel \"\(proxy.name)\" reconnecting: \(reason ?? "waiting for remote")"
            ))
        case .connecting, .stopped:
            break
        }
    }

    public func disconnectManagedTunnel(_ proxy: ProxyEndpoint) async {
        guard proxy.isManagedTunnel else { return }
        manuallyStartedSSHTunnelIDs.remove(proxy.id)
        manuallyPausedSSHTunnelIDs.insert(proxy.id)
        await stopManagedTunnel(proxy)
        showToast(L10n.t("已断开隧道「\(proxy.name)」", "Disconnected tunnel \"\(proxy.name)\""))
    }

    public func restartManagedTunnel(_ proxy: ProxyEndpoint) async {
        guard canStartManagedTunnel(proxy) else { return }
        markManagedTunnelStarted(proxy.id)
        if proxy.isSSHTunnel {
            await sshTunnels.restart(proxy)
            showToast(L10n.t("正在重连 SSH 隧道「\(proxy.name)」…", "Reconnecting SSH tunnel \"\(proxy.name)\"…"))
        } else {
            let state = await singBoxTunnels.restart(proxy)
            showManagedTunnelResult(state, for: proxy)
        }
    }

    public func connectSSHTunnel(_ proxy: ProxyEndpoint) async {
        guard proxy.isSSHTunnel else { return }
        await connectManagedTunnel(proxy)
    }

    public func disconnectSSHTunnel(_ proxy: ProxyEndpoint) async {
        guard proxy.isSSHTunnel else { return }
        await disconnectManagedTunnel(proxy)
    }

    public func restartSSHTunnel(_ proxy: ProxyEndpoint) async {
        guard proxy.isSSHTunnel else { return }
        await restartManagedTunnel(proxy)
    }

    @discardableResult
    private func requestTunnelSync() -> Task<Bool, Never> {
        ruleSync.request { [weak self] in
            guard let self, await self.pushConfigToTunnelIfReady() else { return false }
            // Publish bypass targets before launching the latest managed upstreams.
            await self.reconcileManagedTunnels()
            return true
        }
    }

    private func pushConfigToTunnelIfReady() async -> Bool {
        let pending = config
        func isCurrent() -> Bool {
            !Task.isCancelled && !isIntentionallyStoppingTunnel && pending.revision == config.revision
        }
        func finishDeferredSync() -> Bool {
            // The stream can deliver a running session while a live read is
            // still returning .activating. Its same-revision callback was suppressed.
            if needsRuleSync {
                requestTunnelSync()
                return false
            }
            return !tunnelState.isTransitioning && !isTunnelUnexpectedlyDisconnected
        }

        guard isCurrent() else { return false }
        syncingTunnelRevision = pending.revision
        defer { syncingTunnelRevision = nil }

        guard pending.hasAnyEnabledProxyRule else {
            cancelAutoReconnect()
            let liveState = await tunnel.currentState
            guard isCurrent() else { return false }
            if liveState.isRunning {
                beginIntentionalStop()
                defer { ruleSync.endStop() }
                await refreshTrafficUsageNow()
                guard pending.revision == config.revision else { return false }
                if let result = try? await tunnel.applyConfig(pending) {
                    appliedRevision = result.appliedRevision
                }
                guard pending.revision == config.revision else { return false }
                do {
                    try await tunnel.stopTunnel()
                } catch {
                    await tunnel.emergencyStop()
                }
                healthInfo = nil
            } else {
                // Let the first running update consume a change made during startup.
                syncingTunnelRevision = nil
            }
            await refreshTunnelState()
            guard isCurrent() else { return false }
            bannerErrorMessage = trafficLedgerLoadFailed ? unreadableLedgerMessage : nil
            return liveState.isRunning ? !tunnelState.isTransitioning : finishDeferredSync()
        }

        do {
            let result = try await tunnel.synchronizeEnabledRules(pending) {
                isCurrent() && self.config.hasAnyEnabledProxyRule
            }
            if result == nil, isCurrent() { syncingTunnelRevision = nil }
            await refreshTunnelState()
            guard isCurrent() else { return false }
            // Installation, approval and restart prompts own their own guidance.
            guard let result else { return finishDeferredSync() }
            guard result.accepted, result.appliedRevision >= pending.revision else {
                bannerErrorMessage = result.reason ?? L10n.t("配置未生效", "Configuration was not applied")
                return false
            }
            guard tunnelState.isRunning else { return false }
            if case .missingCredentials = tunnelState { appliedRevision = result.appliedRevision }
            bannerErrorMessage = trafficLedgerLoadFailed ? unreadableLedgerMessage : nil
            await refreshTrafficUsageNow()
            await syncTrafficBaselinesToExtension()
            return isCurrent() && tunnelState.isRunning
        } catch {
            await refreshTunnelState()
            guard isCurrent(), config.hasAnyEnabledProxyRule else { return false }
            if error as? TunnelControlError == .disconnectedDuringStartup {
                bannerErrorMessage = L10n.t(
                    "透明代理在启动时断开，请检查网络扩展权限后重新连接。",
                    "The proxy disconnected during startup. Check network extension permissions and reconnect."
                )
            } else if error as? TunnelControlError == .stopped {
                bannerErrorMessage = L10n.t(
                    "同步规则时透明代理已断开，请重新连接以应用规则。",
                    "The proxy disconnected while syncing rules. Reconnect to apply them."
                )
            } else if isTunnelUnexpectedlyDisconnected {
                bannerErrorMessage = L10n.t(
                    "无法连接透明代理，请重新连接。\(error.localizedDescription)",
                    "Could not connect to the proxy. Try reconnecting. \(error.localizedDescription)"
                )
            } else {
                bannerErrorMessage = L10n.t(
                    "同步规则至系统扩展失败：\(error.localizedDescription)",
                    "Failed to sync rules to system extension: \(error.localizedDescription)"
                )
            }
            return false
        }
    }

    public func reconnectTunnel() async {
        guard !isIntentionallyStoppingTunnel, !isReconnectBusy, config.hasAnyEnabledProxyRule else { return }
        cancelAutoReconnect()
        isBusyWithExtension = true
        defer { isBusyWithExtension = false }
        bannerErrorMessage = trafficLedgerLoadFailed ? unreadableLedgerMessage : nil
        let revision = config.revision
        let ready = await requestTunnelSync().value
        guard !isIntentionallyStoppingTunnel, !Task.isCancelled, revision == config.revision else { return }
        if !ready && isTunnelUnexpectedlyDisconnected { await reconcileManagedTunnels() }
        guard !isIntentionallyStoppingTunnel, revision == config.revision else { return }
        if ready, case .connected = tunnelState {
            showToast(L10n.t("透明代理已重新连接", "Proxy reconnected"))
        } else if bannerErrorMessage == nil {
            showToast(L10n.t("当前状态：\(effectiveStatusLabel)", "Current status: \(effectiveStatusLabel)"))
        }
    }

    // MARK: - Master Toggle & Apps Management

    public func setMasterEnabled(_ enabled: Bool) async {
        if !enabled {
            beginIntentionalStop()
            manuallyStartedSSHTunnelIDs.removeAll()
        }
        defer { if !enabled { ruleSync.endStop() } }
        let didSave = await persistAndApply(pausing: !enabled, afterSave: {
            if enabled { manuallyPausedSSHTunnelIDs.removeAll() }
        }) { cfg in
            cfg.isMasterEnabled = enabled
        }
        guard didSave else {
            if !enabled {
                // A failed write must never leave routing active or be reported as a saved pause.
                config.isMasterEnabled = false
                Self.syncActiveProfileSnapshot(in: &config)
                await stopAllTunnels()
            }
            return
        }
        if enabled && config.hasAnyEnabledProxyRule && bannerErrorMessage != nil { return }
        if enabled && !config.hasAnyEnabledProxyRule {
            showToast(L10n.t(
                "总开关已开启，请为至少一个应用或域名规则指定代理",
                "Master switch enabled. Assign a proxy to at least one app or domain rule."
            ))
        } else {
            showToast(enabled ? L10n.t("OpenProxy 已开启", "OpenProxy enabled") : L10n.t("OpenProxy 已暂停", "OpenProxy paused"))
        }
    }

    public func importApplications(from urls: [URL]) async {
        guard !urls.isEmpty else { return }
        var addedNames: [String] = []
        var latestRunningApp: RecentlyAddedRunningApp?

        for url in urls {
            do {
                let discovered = try appDiscovery.inspectApplication(at: url)
                let (rule, wasExisting) = await upsertDiscoveredApp(discovered)
                addedNames.append(wasExisting ? L10n.t("\(rule.displayName)（已启用）", "\(rule.displayName) (Enabled)") : rule.displayName)
                if discovered.isRunning {
                    latestRunningApp = RecentlyAddedRunningApp(
                        id: rule.id,
                        displayName: rule.displayName,
                        bundlePath: discovered.bundlePath,
                        bundleIdentifier: discovered.bundleIdentifier,
                        runningPID: discovered.runningPID
                    )
                }
            } catch {
                showToast(L10n.t(
                    "无法添加 \(url.lastPathComponent)：\(error.localizedDescription)",
                    "Unable to add \(url.lastPathComponent): \(error.localizedDescription)"
                ))
            }
        }

        if let latestRunningApp {
            recentlyAddedRunningApp = latestRunningApp
        }

        if !addedNames.isEmpty {
            selectedSection = .apps
            let outletText = config.defaultProxy?.name ?? L10n.t("系统默认路径", "System Default")
            if addedNames.count == 1, let first = addedNames.first {
                showToast(L10n.t(
                    "已添加「\(first)」，新连接将通过「\(outletText)」分流",
                    "Added \"\(first)\"; new connections will route via \"\(outletText)\""
                ))
            } else {
                showToast(L10n.t(
                    "已添加 \(addedNames.count) 个应用至「\(outletText)」",
                    "Added \(addedNames.count) apps to \"\(outletText)\""
                ))
            }
        }
    }

    public func addDiscoveredApp(_ app: DiscoveredApp) async {
        let (rule, wasExisting) = await upsertDiscoveredApp(app)
        if app.isRunning {
            recentlyAddedRunningApp = RecentlyAddedRunningApp(
                id: rule.id,
                displayName: rule.displayName,
                bundlePath: app.bundlePath,
                bundleIdentifier: app.bundleIdentifier,
                runningPID: app.runningPID
            )
        }
        selectedSection = .apps
        let outletText = config.defaultProxy?.name ?? L10n.t("系统默认路径", "System Default")
        showToast(
            wasExisting
                ? L10n.t("「\(rule.displayName)」已启用分流", "Routing enabled for \"\(rule.displayName)\"")
                : L10n.t("已添加「\(rule.displayName)」→ \(outletText)", "Added \"\(rule.displayName)\" → \(outletText)")
        )
    }

    @discardableResult
    private func upsertDiscoveredApp(_ app: DiscoveredApp) async -> (AppRule, Bool) {
        let target = app.makeAppTarget()
        let defaultOutlet: Outlet = config.defaultProxy.map { .proxy($0.id) } ?? .systemDefault
        var resultRule = AppRule(
            displayName: app.displayName,
            target: target,
            outlet: defaultOutlet,
            protocolPolicy: .tcpOnly,
            isEnabled: true,
            isCustomPath: app.isCustomPath
        )
        var existed = false

        await persistAndApply { cfg in
            if let existingIndex = cfg.appRules.firstIndex(where: { Self.targetsMatch($0.target, target) }) {
                existed = true
                cfg.appRules[existingIndex].isEnabled = true
                if case .systemDefault = cfg.appRules[existingIndex].outlet {
                    cfg.appRules[existingIndex].outlet = defaultOutlet
                }
                resultRule = cfg.appRules[existingIndex]
            } else {
                cfg.appRules.insert(resultRule, at: 0)
            }
            if !cfg.isMasterEnabled && defaultOutlet != .systemDefault {
                cfg.isMasterEnabled = true
            }
        }

        return (resultRule, existed)
    }

    public func setRuleEnabled(_ ruleID: RuleID, enabled: Bool) async {
        guard let rule = config.appRules.first(where: { $0.id == ruleID }) else { return }
        await persistAndApply { cfg in
            if let idx = cfg.appRules.firstIndex(where: { $0.id == ruleID }) {
                cfg.appRules[idx].isEnabled = enabled
            }
        }
        showToast(
            enabled
                ? L10n.t("「\(rule.displayName)」已开启分流", "Routing enabled for \"\(rule.displayName)\"")
                : L10n.t("「\(rule.displayName)」已暂停分流", "Routing paused for \"\(rule.displayName)\"")
        )
        if enabled {
            await checkAndNotifyIfRuleAppIsRunning(rule)
        }
    }

    public func setRuleOutlet(_ ruleID: RuleID, outlet: Outlet) async {
        guard let rule = config.appRules.first(where: { $0.id == ruleID }) else { return }
        await persistAndApply { cfg in
            if let idx = cfg.appRules.firstIndex(where: { $0.id == ruleID }) {
                cfg.appRules[idx].outlet = outlet
            }
        }
        let label = outletLabel(for: outlet)
        showToast(L10n.t(
            "「\(rule.displayName)」出口已切换为「\(label)」",
            "\"\(rule.displayName)\" outlet switched to \"\(label)\""
        ))
        if rule.isEnabled {
            await checkAndNotifyIfRuleAppIsRunning(rule)
        }
    }

    public func setRuleProtocolPolicy(_ ruleID: RuleID, policy: ProtocolPolicy) async {
        guard let rule = config.appRules.first(where: { $0.id == ruleID }) else { return }
        await persistAndApply { cfg in
            if let idx = cfg.appRules.firstIndex(where: { $0.id == ruleID }) {
                cfg.appRules[idx].protocolPolicy = policy
            }
        }
        showToast(L10n.t(
            "「\(rule.displayName)」协议策略已设为「\(policy.displayName)」",
            "\"\(rule.displayName)\" protocol policy set to \"\(policy.displayName)\""
        ))
    }

    public func removeRule(_ ruleID: RuleID) async {
        guard let rule = config.appRules.first(where: { $0.id == ruleID }) else { return }
        await persistAndApply { cfg in
            cfg.appRules.removeAll(where: { $0.id == ruleID })
            // Detach removed app from any domain rules referencing it
            for idx in cfg.domainRules.indices where cfg.domainRules[idx].appRuleIDs.contains(ruleID) {
                cfg.domainRules[idx].appRuleIDs.removeAll(where: { $0 == ruleID })
            }
        }
        if recentlyAddedRunningApp?.id == ruleID {
            recentlyAddedRunningApp = nil
        }
        showToast(L10n.t("已移除「\(rule.displayName)」", "Removed \"\(rule.displayName)\""))
    }

    public func openAppPicker() {
        isShowingAppPicker = true
        Task { await refreshAppCatalog() }
    }

    public func refreshAppCatalog() async {
        isLoadingAppCatalog = true
        defer { isLoadingAppCatalog = false }

        async let running = appDiscovery.listRunningApplications()
        async let installed = appDiscovery.listInstalledApplications()
        runningApps = await running
        installedApps = await installed
    }

    public func isAlreadyConfigured(_ app: DiscoveredApp) -> Bool {
        let target = app.makeAppTarget()
        return config.appRules.contains(where: { Self.targetsMatch($0.target, target) })
    }

    public func relaunchRecentlyAddedApp() async {
        guard let app = recentlyAddedRunningApp else { return }
        isRelaunchingApp = true
        defer { isRelaunchingApp = false }

        do {
            try await appDiscovery.relaunchApplication(
                bundlePath: app.bundlePath,
                bundleIdentifier: app.bundleIdentifier,
                runningPID: app.runningPID
            )
            recentlyAddedRunningApp = nil
            showToast(L10n.t("已重新打开「\(app.displayName)」", "Relaunched \"\(app.displayName)\""))
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func dismissRecentlyAddedBanner() {
        recentlyAddedRunningApp = nil
    }

    private func checkAndNotifyIfRuleAppIsRunning(_ rule: AppRule) async {
        let running = await appDiscovery.listRunningApplications()
        if let match = running.first(where: { Self.targetsMatch($0.makeAppTarget(), rule.target) }) {
            recentlyAddedRunningApp = RecentlyAddedRunningApp(
                id: rule.id,
                displayName: rule.displayName,
                bundlePath: match.bundlePath,
                bundleIdentifier: match.bundleIdentifier,
                runningPID: match.runningPID
            )
        }
    }

    public func outletLabel(for outlet: Outlet) -> String {
        switch outlet {
        case .proxy(let id):
            return config.proxy(id: id)?.name ?? L10n.t("已删除代理", "Deleted Proxy")
        case .systemDefault:
            return L10n.t("系统默认路径", "System Default")
        case .reject:
            return L10n.t("拦截 (Block)", "Block")
        }
    }

    public func selectedProxy(for outlet: Outlet) -> ProxyEndpoint? {
        guard case .proxy(let id) = outlet else { return nil }
        return config.proxy(id: id)
    }

    // MARK: - Multi-Proxy Management & Probing

    public func hasStoredPassword(for proxy: ProxyEndpoint) -> Bool {
        guard !proxy.isManagedTunnel, let key = proxy.credentialKey, !key.isEmpty else { return false }
        return (try? credentials.loadPassword(forKey: key)) != nil
    }

    public func hasStoredManagedSecrets(for proxy: ProxyEndpoint) -> Bool {
        guard proxy.isSingBoxTunnel else { return false }
        if proxy.hasEmbeddedManagedSecrets { return true }
        guard let key = proxy.credentialKey, !key.isEmpty,
              let value = try? credentials.loadPassword(forKey: key) else { return false }
        return !value.isEmpty
    }

    private func loadManagedSecrets(for proxy: ProxyEndpoint) -> ManagedTunnelSecrets? {
        guard proxy.isSingBoxTunnel, let key = proxy.credentialKey, !key.isEmpty,
              let value = try? credentials.loadPassword(forKey: key) else { return nil }
        return try? JSONDecoder().decode(ManagedTunnelSecrets.self, from: Data(value.utf8))
    }

    private static func needsManagedSecrets(hysteria2: Hysteria2Config?, vlessReality: VLESSRealityConfig?) -> Bool {
        if let hysteria2 {
            return hysteria2.password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if let vlessReality {
            return vlessReality.uuid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || vlessReality.publicKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return false
    }

    @discardableResult
    public func saveProxy(
        editingID: ProxyID?,
        name: String,
        proto: ProxyProtocol,
        host: String,
        port: UInt16,
        username: String,
        password: String,
        clearPassword: Bool,
        makeDefault: Bool,
        allowPlaintextRemoteAuth: Bool,
        fallbackProxyID: ProxyID?,
        sshTunnel: SSHTunnelConfig? = nil,
        quotaPolicy: ProxyQuotaPolicy? = nil,
        hysteria2: Hysteria2Config? = nil,
        vlessReality: VLESSRealityConfig? = nil
    ) async -> Bool {
        let tunnelCount = [sshTunnel != nil, hysteria2 != nil, vlessReality != nil].filter { $0 }.count
        guard tunnelCount <= 1 else {
            showToast(L10n.t(
                "SSH、Hysteria 2 和 VLESS+REALITY 只能选择一种隧道类型",
                "Choose only one tunnel type: SSH, Hysteria 2, or VLESS+REALITY"
            ))
            return false
        }
        let isManagedTunnel = tunnelCount == 1
        let effectiveProto: ProxyProtocol = isManagedTunnel ? .socks5 : proto
        let trimmedHost = isManagedTunnel ? "127.0.0.1" : host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            showToast(L10n.t("请填写上游代理主机地址", "Please enter an upstream proxy host"))
            return false
        }
        guard port > 0 else {
            showToast(L10n.t("请填写 1–65535 之间的有效端口号", "Please enter a valid port between 1 and 65535"))
            return false
        }
        if isManagedTunnel, config.proxies.contains(where: { $0.id != editingID && $0.isManagedTunnel && $0.port == port }) {
            showToast(L10n.t(
                "本地端口 \(port) 已被其他托管隧道占用，请更换端口",
                "Local port \(port) is already assigned to another managed tunnel"
            ))
            return false
        }

        var normalizedSSH: SSHTunnelConfig?
        if let ssh = sshTunnel {
            let remoteHost = ssh.remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
            let sshUser = ssh.username.trimmingCharacters(in: .whitespacesAndNewlines)
            let keyPath = ssh.identityFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !remoteHost.isEmpty, ssh.remotePort > 0, !sshUser.isEmpty else {
                showToast(L10n.t(
                    "请填写完整的 SSH 远端主机、端口与用户名",
                    "Please enter valid SSH remote host, port, and username"
                ))
                return false
            }
            normalizedSSH = SSHTunnelConfig(
                remoteHost: remoteHost,
                remotePort: ssh.remotePort,
                username: sshUser,
                identityFilePath: keyPath,
                serverAliveInterval: max(5, ssh.serverAliveInterval)
            )
        }
        let existing = editingID.flatMap { config.proxy(id: $0) }
        var hysteria2 = hysteria2
        var vlessReality = vlessReality
        let suppliedSecrets = !(hysteria2?.password ?? "").isEmpty || !(vlessReality?.uuid ?? "").isEmpty
            || !(vlessReality?.publicKey ?? "").isEmpty || !(vlessReality?.shortID ?? "").isEmpty

        // The loopback listener can stay the same while the remote server or tunnel type changes.
        func normalizedHost(_ host: String?) -> String? {
            host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let managedEndpointChanged: Bool
        if let hy2 = hysteria2 {
            let previous = existing?.hysteria2
            managedEndpointChanged = normalizedHost(previous?.serverHost) != normalizedHost(hy2.serverHost)
                || previous?.serverPort != hy2.serverPort
        } else if let vless = vlessReality {
            let previous = existing?.vlessReality
            managedEndpointChanged = normalizedHost(previous?.serverHost) != normalizedHost(vless.serverHost)
                || previous?.serverPort != vless.serverPort
        } else {
            managedEndpointChanged = false
        }
        if managedEndpointChanged {
            guard !Self.needsManagedSecrets(hysteria2: hysteria2, vlessReality: vlessReality) else {
                showToast(L10n.t(
                    "更换服务器地址或端口后，请重新输入认证密钥",
                    "Re-enter authentication secrets after changing server host or port"
                ))
                return false
            }
        } else if let existing, existing.isHysteria2, hysteria2?.password.isEmpty == true {
            hysteria2?.password = loadManagedSecrets(for: existing)?.hysteria2Password
                ?? existing.hysteria2?.password ?? ""
        } else if let existing, let previous = existing.vlessReality, var reality = vlessReality {
            let stored = loadManagedSecrets(for: existing)
            if reality.uuid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                reality.uuid = stored?.vlessUUID ?? previous.uuid
            }
            if reality.publicKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                reality.publicKey = stored?.vlessPublicKey ?? previous.publicKey
            }
            if reality.shortID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                reality.shortID = stored?.vlessShortID ?? previous.shortID
            }
            vlessReality = reality
        }
        if let hysteria2 {
            guard !hysteria2.serverHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  hysteria2.serverPort > 0,
                  !hysteria2.password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                showToast(L10n.t(
                    "请填写 Hysteria 2 服务器地址、有效端口和密码",
                    "Enter the Hysteria 2 server host, a valid port, and a password"
                ))
                return false
            }
        }
        if let vlessReality {
            let required = [vlessReality.serverHost, vlessReality.uuid, vlessReality.publicKey, vlessReality.sni]
            guard vlessReality.serverPort > 0,
                  required.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                showToast(L10n.t(
                    "请填写 VLESS+REALITY 服务器地址、有效端口、UUID、公钥和 SNI",
                    "Enter the VLESS+REALITY server host, a valid port, UUID, public key, and SNI"
                ))
                return false
            }
        }

        let endpointID = existing?.id ?? UUID()
        let key = existing?.credentialKey ?? Self.credentialKey(for: endpointID)
        let trimmedUser = isManagedTunnel ? "" : username.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectivePassword = isManagedTunnel || clearPassword ? "" : password
        let effectiveClearPassword = isManagedTunnel || clearPassword
        let effectivePlaintextConsent = !isManagedTunnel && allowPlaintextRemoteAuth
        let previouslyStored = existing.map { hasStoredPassword(for: $0) } ?? false
        let endpointChanged: Bool = {
            guard let existing else { return false }
            let oldHost = existing.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return oldHost != trimmedHost.lowercased() || existing.port != port || existing.proto != effectiveProto
        }()
        let canReuseStoredPassword = previouslyStored && !effectiveClearPassword && !endpointChanged

        let probeDraft = ProxyEndpoint(
            id: endpointID,
            name: name,
            proto: effectiveProto,
            host: trimmedHost,
            port: port
        )
        let willHaveAuth = !trimmedUser.isEmpty || !effectivePassword.isEmpty || canReuseStoredPassword
        if !probeDraft.isLoopbackHost && willHaveAuth && !effectivePlaintextConsent {
            showToast(L10n.t(
                "向非本机代理发送明文认证前，请先勾选风险确认",
                "Confirm the plaintext remote authentication warning before saving"
            ))
            return false
        }

        isSavingProxy = true
        defer { isSavingProxy = false }

        let usesKeychain = hysteria2 != nil || vlessReality != nil || canReuseStoredPassword || !effectivePassword.isEmpty

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName: String = {
            if !trimmedName.isEmpty { return trimmedName }
            if let normalizedSSH { return "SSH (\(normalizedSSH.remoteHost))" }
            if let hysteria2 { return "Hysteria 2 (\(hysteria2.serverHost))" }
            if let vlessReality { return "VLESS+REALITY (\(vlessReality.serverHost))" }
            return effectiveProto == .socks5 ? "SOCKS5 (\(trimmedHost))" : "HTTP (\(trimmedHost))"
        }()
        let wasEmptyProxies = config.proxies.isEmpty
        let shouldBeDefault = wasEmptyProxies || makeDefault || (existing?.isDefault == true && config.proxies.count == 1)
        let safeFallbackID = (fallbackProxyID == endpointID) ? nil : fallbackProxyID

        let updatedEndpoint = ProxyEndpoint(
            id: endpointID,
            name: resolvedName,
            proto: effectiveProto,
            host: trimmedHost,
            port: port,
            username: trimmedUser.isEmpty ? nil : trimmedUser,
            credentialKey: usesKeychain ? key : nil,
            isDefault: shouldBeDefault,
            allowPlaintextRemoteAuth: effectivePlaintextConsent,
            fallbackProxyID: safeFallbackID,
            sshTunnel: normalizedSSH,
            quotaPolicy: quotaPolicy,
            hysteria2: hysteria2,
            vlessReality: vlessReality
        )

        var reboundAppCount = 0

        let proxyPassword = effectivePassword.isEmpty ? nil : (key: key, value: effectivePassword)
        let didSave = await persistAndApply(proxyPassword: proxyPassword, afterSave: {
            // A quota edit alone must not undo an explicit disconnect.
            let keepPaused = manuallyPausedSSHTunnelIDs.contains(endpointID)
                && existing?.quotaPolicy != quotaPolicy && existing?.port == port
                && !suppliedSecrets && existing?.sshTunnel == normalizedSSH
                && existing?.hysteria2 == config.proxy(id: endpointID)?.hysteria2
                && existing?.vlessReality == config.proxy(id: endpointID)?.vlessReality
            if updatedEndpoint.isManagedTunnel && !keepPaused {
                markManagedTunnelStarted(endpointID)
            }
            // A Keychain-only rotation is invisible to the manager's endpoint comparison.
            if let existing, existing.isManagedTunnel,
               !updatedEndpoint.isManagedTunnel || existing.isSSHTunnel != updatedEndpoint.isSSHTunnel
                || (existing.isSingBoxTunnel && suppliedSecrets) {
                await stopManagedTunnel(existing)
            }
        }) { cfg in
            if shouldBeDefault {
                for i in cfg.proxies.indices {
                    cfg.proxies[i].isDefault = false
                }
            }

            if let idx = cfg.proxies.firstIndex(where: { $0.id == endpointID }) {
                cfg.proxies[idx] = updatedEndpoint
            } else {
                cfg.proxies.append(updatedEndpoint)
            }

            if !cfg.proxies.contains(where: { $0.isDefault }), !cfg.proxies.isEmpty {
                cfg.proxies[0].isDefault = true
            }

            // UX fix: when creating the very first proxy, automatically bind enabled apps
            // that were stuck on `.systemDefault` so the user doesn't see a confusing "paused" state.
            if wasEmptyProxies {
                for i in cfg.appRules.indices {
                    if cfg.appRules[i].isEnabled, case .systemDefault = cfg.appRules[i].outlet {
                        cfg.appRules[i].outlet = .proxy(endpointID)
                        reboundAppCount += 1
                    }
                }
                if reboundAppCount > 0 && !cfg.isMasterEnabled {
                    cfg.isMasterEnabled = true
                }
            }
        }
        guard didSave else { return false }
        if !usesKeychain, let oldKey = existing?.credentialKey {
            deleteUnusedCredential(oldKey)
        }
        // A connected tunnel already received the baselines after applying the config.
        if !tunnelState.isRunning || !config.hasAnyEnabledProxyRule {
            await syncTrafficBaselinesToExtension()
        }

        if reboundAppCount > 0 {
            showToast(L10n.t(
                "已添加默认代理「\(updatedEndpoint.name)」，并自动切换 \(reboundAppCount) 个已启用应用走该代理",
                "Added default proxy \"\(updatedEndpoint.name)\" and bound \(reboundAppCount) enabled app(s)"
            ))
        } else {
            showToast(
                existing == nil
                    ? L10n.t("已添加代理「\(updatedEndpoint.name)」", "Added proxy \"\(updatedEndpoint.name)\"")
                    : L10n.t("已更新代理「\(updatedEndpoint.name)」", "Updated proxy \"\(updatedEndpoint.name)\"")
            )
        }
        return true
    }

    public func setDefaultProxy(_ proxyID: ProxyID) async {
        guard let target = config.proxy(id: proxyID) else { return }
        await persistAndApply { cfg in
            for i in cfg.proxies.indices {
                cfg.proxies[i].isDefault = (cfg.proxies[i].id == proxyID)
            }
        }
        showToast(L10n.t(
            "已将「\(target.name)」设为默认出口",
            "Set \"\(target.name)\" as default outlet"
        ))
    }

    public func setFallbackProxy(for proxyID: ProxyID, fallbackID: ProxyID?) async {
        guard let target = config.proxy(id: proxyID) else { return }
        let safeFallback = (fallbackID == proxyID) ? nil : fallbackID
        await persistAndApply { cfg in
            if let idx = cfg.proxies.firstIndex(where: { $0.id == proxyID }) {
                cfg.proxies[idx].fallbackProxyID = safeFallback
            }
        }
        if let safeFallback, let fbName = config.proxy(id: safeFallback)?.name {
            showToast(L10n.t(
                "「\(target.name)」备用代理已设为「\(fbName)」",
                "Failover proxy for \"\(target.name)\" set to \"\(fbName)\""
            ))
        } else {
            showToast(L10n.t(
                "已清除「\(target.name)」的备用代理",
                "Cleared failover proxy for \"\(target.name)\""
            ))
        }
    }

    public func deleteProxy(_ proxyID: ProxyID) async {
        guard let target = config.proxy(id: proxyID) else { return }

        var resetRuleCount = 0
        let didSave = await persistAndApply(afterSave: {
            await stopManagedTunnel(target)
        }) { cfg in
            let wasDefault = target.isDefault
            cfg.proxies.removeAll(where: { $0.id == proxyID })

            if wasDefault, !cfg.proxies.isEmpty, !cfg.proxies.contains(where: { $0.isDefault }) {
                cfg.proxies[0].isDefault = true
            }

            // Clear failover references pointing to deleted proxy
            for i in cfg.proxies.indices where cfg.proxies[i].fallbackProxyID == proxyID {
                cfg.proxies[i].fallbackProxyID = nil
            }

            // Fall back app rules & domain rules referencing this proxy to `.systemDefault`
            for i in cfg.appRules.indices {
                if case .proxy(let refID) = cfg.appRules[i].outlet, refID == proxyID {
                    cfg.appRules[i].outlet = .systemDefault
                    resetRuleCount += 1
                }
            }
            for i in cfg.domainRules.indices {
                if case .proxy(let refID) = cfg.domainRules[i].outlet, refID == proxyID {
                    cfg.domainRules[i].outlet = .systemDefault
                    resetRuleCount += 1
                }
            }

            // Clean up saved profiles referencing the deleted proxy
            for pIdx in cfg.profiles.indices {
                if cfg.profiles[pIdx].defaultProxyID == proxyID {
                    cfg.profiles[pIdx].defaultProxyID = cfg.defaultProxy?.id
                }
                for rIdx in cfg.profiles[pIdx].appRules.indices {
                    if case .proxy(let refID) = cfg.profiles[pIdx].appRules[rIdx].outlet, refID == proxyID {
                        cfg.profiles[pIdx].appRules[rIdx].outlet = .systemDefault
                    }
                }
                for dIdx in cfg.profiles[pIdx].domainRules.indices {
                    if case .proxy(let refID) = cfg.profiles[pIdx].domainRules[dIdx].outlet, refID == proxyID {
                        cfg.profiles[pIdx].domainRules[dIdx].outlet = .systemDefault
                    }
                }
            }
        }

        guard didSave else { return }
        if let key = target.credentialKey { deleteUnusedCredential(key) }
        probeReportsByProxyID.removeValue(forKey: proxyID)
        if resetRuleCount > 0 {
            showToast(L10n.t(
                "已删除代理「\(target.name)」，\(resetRuleCount) 条引用规则已回退为系统默认路径",
                "Deleted proxy \"\(target.name)\"; \(resetRuleCount) referencing rule(s) reverted to System Default"
            ))
        } else {
            showToast(L10n.t("已删除代理「\(target.name)」", "Deleted proxy \"\(target.name)\""))
        }
    }

    @discardableResult
    private func deleteUnusedCredential(_ key: String) -> Bool {
        guard !key.isEmpty, !config.proxies.contains(where: { $0.credentialKey == key }) else { return false }
        do {
            try credentials.deletePassword(forKey: key)
            return true
        } catch {
            bannerErrorMessage = L10n.t(
                "清除 Keychain 密码失败：\(error.localizedDescription)",
                "Failed to clear Keychain password: \(error.localizedDescription)"
            )
            return false
        }
    }

    public func clearStoredProxyPassword(for proxyID: ProxyID) async {
        guard let proxy = config.proxy(id: proxyID), let key = proxy.credentialKey else { return }
        let didSave = await persistAndApply { cfg in
            if let idx = cfg.proxies.firstIndex(where: { $0.id == proxyID }) {
                cfg.proxies[idx].credentialKey = nil
            }
        }
        guard didSave, deleteUnusedCredential(key) else { return }
        showToast(L10n.t(
            "已从 macOS Keychain 清除「\(proxy.name)」密码",
            "Cleared Keychain password for \"\(proxy.name)\""
        ))
    }

    public func probeProxy(
        _ endpoint: ProxyEndpoint,
        overrideUsername: String? = nil,
        overridePassword: String? = nil
    ) async {
        guard !endpoint.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, endpoint.port > 0 else {
            showToast(L10n.t("请先填写有效的主机地址和端口", "Please enter a valid host and port first"))
            return
        }

        probingProxyIDs.insert(endpoint.id)
        defer { probingProxyIDs.remove(endpoint.id) }

        if endpoint.isManagedTunnel {
            guard let state = await ensureManagedTunnelConnected(endpoint) else { return }
            if case .failed(let reason) = state {
                let failStage = ProbeStageResult(
                    name: L10n.t("托管隧道", "Managed Tunnel"),
                    status: .failed,
                    detail: reason
                )
                let skipped = ProbeStageResult(
                    name: L10n.t("跳过", "Skipped"),
                    status: .skipped,
                    detail: L10n.t("请先修复隧道连接", "Resolve the tunnel connection first")
                )
                let report = ProbeReport(
                    executor: .appProcess,
                    proxyName: endpoint.name,
                    tcpConnect: failStage,
                    tcpTunnel: skipped,
                    udpAssociate: skipped,
                    udpEcho: skipped
                )
                probeReportsByProxyID[endpoint.id] = report
                latestProbeReport = report
                showToast(L10n.t("隧道未能建立：\(reason)", "Tunnel failed: \(reason)"))
                return
            }
        }

        let resolvedUser = (overrideUsername ?? endpoint.username ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPassword: String?
        if endpoint.isManagedTunnel {
            resolvedPassword = nil
        } else if let overridePassword, !overridePassword.isEmpty {
            resolvedPassword = overridePassword
        } else if let key = endpoint.credentialKey, !key.isEmpty {
            resolvedPassword = try? credentials.loadPassword(forKey: key)
        } else {
            resolvedPassword = nil
        }

        let probeCredentials: ProxyCredentials?
        if !endpoint.isManagedTunnel && (!resolvedUser.isEmpty || resolvedPassword?.isEmpty == false) {
            probeCredentials = ProxyCredentials(
                proxyID: endpoint.id,
                username: resolvedUser,
                password: resolvedPassword ?? ""
            )
        } else {
            probeCredentials = nil
        }

        let report = await prober.probe(endpoint: endpoint.redactedForExtension(), credentials: probeCredentials)
        probeReportsByProxyID[endpoint.id] = report
        latestProbeReport = report
        showToast(L10n.t(
            "已完成「\(endpoint.name)」连通性探测（\(report.executor.displayLabel)）",
            "Completed connectivity probe for \"\(endpoint.name)\" (\(report.executor.displayLabel))"
        ))
    }

    // MARK: - Routing Profiles (Scenarios)

    public func createPresetProfilesIfNeeded() async {
        guard config.profiles.isEmpty else { return }
        let officeName = L10n.t("办公", "Office")
        let homeName = L10n.t("家里", "Home")
        let travelName = L10n.t("出差", "Travel")
        await persistAndApply(syncActiveProfile: false) { cfg in
            let currentDefaultID = cfg.defaultProxy?.id
            let office = RoutingProfile(
                name: officeName,
                ssidTriggers: [],
                isMasterEnabled: cfg.isMasterEnabled,
                appRules: cfg.appRules,
                domainRules: cfg.domainRules,
                defaultProxyID: currentDefaultID
            )
            let home = RoutingProfile(
                name: homeName,
                ssidTriggers: [],
                isMasterEnabled: cfg.isMasterEnabled,
                appRules: cfg.appRules,
                domainRules: cfg.domainRules,
                defaultProxyID: currentDefaultID
            )
            let travel = RoutingProfile(
                name: travelName,
                ssidTriggers: [],
                isMasterEnabled: cfg.isMasterEnabled,
                appRules: cfg.appRules,
                domainRules: cfg.domainRules,
                defaultProxyID: currentDefaultID
            )
            cfg.profiles = [office, home, travel]
            cfg.activeProfileID = office.id
        }
        showToast(L10n.t(
            "已创建预设场景：办公 / 家里 / 出差",
            "Created preset profiles: Office / Home / Travel"
        ))
    }

    public func createProfile(name: String, ssidTriggers: [String]) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showToast(L10n.t("请填写场景名称", "Please enter a profile name"))
            return
        }
        let cleanedSSIDs = Self.cleanSSIDList(ssidTriggers)
        await persistAndApply(syncActiveProfile: false) { cfg in
            Self.syncActiveProfileSnapshot(in: &cfg)
            let newProfile = RoutingProfile(
                name: trimmed,
                ssidTriggers: cleanedSSIDs,
                isMasterEnabled: cfg.isMasterEnabled,
                appRules: cfg.appRules,
                domainRules: cfg.domainRules,
                defaultProxyID: cfg.defaultProxy?.id
            )
            cfg.profiles.append(newProfile)
            cfg.activeProfileID = newProfile.id
        }
        showToast(L10n.t("已创建并切换至场景「\(trimmed)」", "Created and switched to profile \"\(trimmed)\""))
    }

    public func updateProfile(_ profileID: UUID, name: String, ssidTriggers: [String]) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showToast(L10n.t("请填写场景名称", "Please enter a profile name"))
            return
        }
        let cleanedSSIDs = Self.cleanSSIDList(ssidTriggers)
        await persistAndApply { cfg in
            if let idx = cfg.profiles.firstIndex(where: { $0.id == profileID }) {
                cfg.profiles[idx].name = trimmed
                cfg.profiles[idx].ssidTriggers = cleanedSSIDs
            }
        }
        showToast(L10n.t("已更新场景「\(trimmed)」", "Updated profile \"\(trimmed)\""))
    }

    public func switchProfile(to profileID: UUID) async {
        guard let target = config.profiles.first(where: { $0.id == profileID }) else { return }
        guard config.activeProfileID != profileID else { return }

        await persistAndApply(syncActiveProfile: false) { cfg in
            // Save current live state back to previously active profile first
            Self.syncActiveProfileSnapshot(in: &cfg)

            guard let idx = cfg.profiles.firstIndex(where: { $0.id == profileID }) else { return }
            let next = cfg.profiles[idx]
            let validProxyIDs = Set(cfg.proxies.map(\.id))

            cfg.activeProfileID = next.id
            cfg.isMasterEnabled = next.isMasterEnabled
            cfg.appRules = next.appRules.map { rule in
                var copy = rule
                if case .proxy(let pid) = copy.outlet, !validProxyIDs.contains(pid) {
                    copy.outlet = .systemDefault
                }
                return copy
            }
            cfg.domainRules = next.domainRules.map { rule in
                var copy = rule
                if case .proxy(let pid) = copy.outlet, !validProxyIDs.contains(pid) {
                    copy.outlet = .systemDefault
                }
                return copy
            }

            if let defaultID = next.defaultProxyID, validProxyIDs.contains(defaultID) {
                for pIdx in cfg.proxies.indices {
                    cfg.proxies[pIdx].isDefault = (cfg.proxies[pIdx].id == defaultID)
                }
            }
        }

        showToast(L10n.t("已切换至场景「\(target.name)」", "Switched to profile \"\(target.name)\""))
    }

    public func deleteProfile(_ profileID: UUID) async {
        guard let target = config.profiles.first(where: { $0.id == profileID }) else { return }
        await persistAndApply(syncActiveProfile: false) { cfg in
            cfg.profiles.removeAll(where: { $0.id == profileID })
            if cfg.activeProfileID == profileID {
                if let next = cfg.profiles.first {
                    cfg.activeProfileID = next.id
                    cfg.isMasterEnabled = next.isMasterEnabled
                    cfg.appRules = next.appRules
                    cfg.domainRules = next.domainRules
                    let validProxyIDs = Set(cfg.proxies.map(\.id))
                    if let defaultID = next.defaultProxyID, validProxyIDs.contains(defaultID) {
                        for pIdx in cfg.proxies.indices {
                            cfg.proxies[pIdx].isDefault = (cfg.proxies[pIdx].id == defaultID)
                        }
                    }
                } else {
                    cfg.activeProfileID = nil
                }
            }
        }
        showToast(L10n.t("已删除场景「\(target.name)」", "Deleted profile \"\(target.name)\""))
    }

    private static func syncActiveProfileSnapshot(in cfg: inout RoutingConfig) {
        guard let activeID = cfg.activeProfileID,
              let idx = cfg.profiles.firstIndex(where: { $0.id == activeID }) else {
            return
        }
        cfg.profiles[idx].isMasterEnabled = cfg.isMasterEnabled
        cfg.profiles[idx].appRules = cfg.appRules
        cfg.profiles[idx].domainRules = cfg.domainRules
        cfg.profiles[idx].defaultProxyID = cfg.defaultProxy?.id
    }

    private static func cleanSSIDList(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    // MARK: - Domain Rules & Offline Dry-Run

    public func saveDomainRule(_ rule: DomainRule) async {
        let isEdit = config.domainRules.contains(where: { $0.id == rule.id })
        await persistAndApply { cfg in
            if let idx = cfg.domainRules.firstIndex(where: { $0.id == rule.id }) {
                cfg.domainRules[idx] = rule
            } else {
                cfg.domainRules.insert(rule, at: 0)
            }
            if rule.isEnabled && rule.outlet != .systemDefault && !cfg.isMasterEnabled {
                cfg.isMasterEnabled = true
            }
        }
        showToast(
            isEdit
                ? L10n.t("已更新规则「\(rule.name)」", "Updated rule \"\(rule.name)\"")
                : L10n.t("已添加规则「\(rule.name)」", "Added rule \"\(rule.name)\"")
        )
    }

    public enum DomainRuleImportOutcome: Sendable, Equatable {
        case applied(added: Int, merged: Int, replaced: Int, masterPaused: Bool)
        case savedPendingSync(added: Int, merged: Int, replaced: Int, reason: String)
        case failed(reason: String)
    }

    @discardableResult
    public func importDomainRules(
        _ items: [DomainRuleImportPlanItem],
        conflictMode: DomainRuleImportConflictMode = .addAsNew,
        expectedRevision: UInt64? = nil,
        expectedActiveProfileID: UUID? = nil
    ) async -> DomainRuleImportOutcome {
        guard !items.isEmpty else {
            return .failed(reason: L10n.t("未选择任何待导入规则", "No rules selected to import"))
        }
        if let expectedRevision, expectedRevision != config.revision {
            return .failed(reason: L10n.t(
                "配置在预览期间已发生变化，请重新核对预览后再导入",
                "Configuration changed while previewing. Refresh the preview before importing."
            ))
        }
        if expectedRevision != nil && expectedActiveProfileID != config.activeProfileID {
            return .failed(reason: L10n.t(
                "当前场景已切换，请重新核对预览后再导入",
                "Active profile changed. Refresh the preview before importing."
            ))
        }

        let validProxyIDs = Set(config.proxies.map(\.id))
        let validAppIDs = Set(config.appRules.map(\.id))
        for item in items {
            if case .proxy(let pid) = item.outlet, !validProxyIDs.contains(pid) {
                return .failed(reason: L10n.t(
                    "规则「\(item.entry.name)」绑定的代理已不存在，请重新选择出口",
                    "The proxy bound to \"\(item.entry.name)\" no longer exists. Choose a valid outlet."
                ))
            }
            for appID in item.appRuleIDs where !validAppIDs.contains(appID) {
                return .failed(reason: L10n.t(
                    "规则「\(item.entry.name)」绑定的应用已不存在，请重新选择作用域",
                    "An app scope bound to \"\(item.entry.name)\" no longer exists. Choose valid app scopes."
                ))
            }
        }

        let plan = DomainRuleMergePlanner.plan(
            existing: config.domainRules,
            incoming: items,
            conflictMode: conflictMode
        )

        // Ensure merged rules remain within rule-pack pattern bounds and well under the 2 MiB extension IPC cap.
        if let oversizedRule = plan.resultingRules.first(where: { $0.hostPatterns.count > DomainRulePackCodec.maxPatternsPerRule }) {
            return .failed(reason: L10n.t(
                "合并后规则「\(oversizedRule.name)」的域名数量超过上限（最多 \(DomainRulePackCodec.maxPatternsPerRule) 项），请拆分为多条规则",
                "Merged rule \"\(oversizedRule.name)\" exceeds the maximum of \(DomainRulePackCodec.maxPatternsPerRule) patterns. Split it into separate rules."
            ))
        }

        var candidate = config
        candidate.domainRules = plan.resultingRules
        Self.syncActiveProfileSnapshot(in: &candidate)
        if let encoded = try? ConfigCodec.encode(candidate), encoded.count > 1_500_000 {
            return .failed(reason: L10n.t(
                "合并后的配置超过系统扩展同步上限（1.5 MB），请精简或拆分规则后再导入",
                "Merged configuration exceeds the 1.5 MB extension sync limit. Trim or split rules before importing."
            ))
        }

        let wasMasterEnabled = config.isMasterEnabled
        let saved = await persistAndApply { cfg in
            cfg.domainRules = plan.resultingRules
        }
        guard saved else {
            let reason = bannerErrorMessage ?? L10n.t("保存配置失败", "Failed to save configuration")
            return .failed(reason: reason)
        }

        let summaryParts: [String] = [
            plan.addedCount > 0 ? L10n.t("新增 \(plan.addedCount) 条", "\(plan.addedCount) added") : nil,
            plan.mergedCount > 0 ? L10n.t("合并 \(plan.mergedCount) 条", "\(plan.mergedCount) merged") : nil,
            plan.replacedCount > 0 ? L10n.t("替换 \(plan.replacedCount) 条", "\(plan.replacedCount) replaced") : nil,
        ].compactMap { $0 }
        let summaryText = summaryParts.joined(separator: "，")

        if !wasMasterEnabled {
            showToast(L10n.t(
                "已保存规则（\(summaryText)）；当前总开关处于暂停状态，开启后生效",
                "Saved rules (\(summaryText)). Master switch remains paused."
            ))
            return .applied(
                added: plan.addedCount,
                merged: plan.mergedCount,
                replaced: plan.replacedCount,
                masterPaused: true
            )
        }

        let extensionNeedsAttention = config.hasAnyEnabledProxyRule && (!tunnelState.isRunning || appliedRevision < desiredRevision)
        if extensionNeedsAttention {
            let syncReason = bannerErrorMessage ?? L10n.t(
                "规则已保存（\(summaryText)），但系统扩展当前状态为「\(effectiveStatusLabel)」，尚未实时生效",
                "Rules saved (\(summaryText)), but the system extension is currently \"\(effectiveStatusLabel)\" and has not applied them yet"
            )
            showToast(L10n.t("规则已保存（\(summaryText)），待系统扩展就绪后生效", "Rules saved (\(summaryText)), pending extension activation"))
            return .savedPendingSync(
                added: plan.addedCount,
                merged: plan.mergedCount,
                replaced: plan.replacedCount,
                reason: syncReason
            )
        }

        showToast(L10n.t(
            "已导入并应用规则（\(summaryText)）",
            "Imported & applied rules (\(summaryText))"
        ))
        return .applied(
            added: plan.addedCount,
            merged: plan.mergedCount,
            replaced: plan.replacedCount,
            masterPaused: false
        )
    }

    public func exportDomainRulesJSON() throws -> Data {
        try DomainRulePackCodec.encode(
            rules: config.domainRules,
            proxies: config.proxies,
            appRules: config.appRules
        )
    }

    public func setDomainRuleEnabled(_ ruleID: RuleID, enabled: Bool) async {
        guard let rule = config.domainRules.first(where: { $0.id == ruleID }) else { return }
        await persistAndApply { cfg in
            if let idx = cfg.domainRules.firstIndex(where: { $0.id == ruleID }) {
                cfg.domainRules[idx].isEnabled = enabled
            }
        }
        showToast(
            enabled
                ? L10n.t("规则「\(rule.name)」已启用", "Enabled rule \"\(rule.name)\"")
                : L10n.t("规则「\(rule.name)」已停用", "Disabled rule \"\(rule.name)\"")
        )
    }

    public func moveDomainRule(id: RuleID, direction: Int) async {
        guard let idx = config.domainRules.firstIndex(where: { $0.id == id }) else { return }
        let targetIdx = idx + direction
        guard cfgIndexInBounds(targetIdx, count: config.domainRules.count) else { return }

        await persistAndApply { cfg in
            guard let cur = cfg.domainRules.firstIndex(where: { $0.id == id }) else { return }
            let dst = cur + direction
            guard dst >= 0 && dst < cfg.domainRules.count else { return }
            cfg.domainRules.swapAt(cur, dst)
        }
    }

    public func deleteDomainRule(_ ruleID: RuleID) async {
        guard let rule = config.domainRules.first(where: { $0.id == ruleID }) else { return }
        await persistAndApply { cfg in
            cfg.domainRules.removeAll(where: { $0.id == ruleID })
        }
        showToast(L10n.t("已删除规则「\(rule.name)」", "Deleted rule \"\(rule.name)\""))
    }

    public func evaluateDryRun(request: DryRunRequest) -> DryRunResult {
        DryRunEvaluator.evaluate(config: config, request: request)
    }

    public func appRuleName(for appRuleID: RuleID?) -> String {
        guard let appRuleID else { return L10n.t("所有应用", "All Apps") }
        return config.appRules.first(where: { $0.id == appRuleID })?.displayName ?? L10n.t("指定应用", "Specific App")
    }

    public func appRuleNames(for appRuleIDs: [RuleID]) -> [String] {
        appRuleIDs.map { id in
            config.appRules.first(where: { $0.id == id })?.displayName ?? L10n.t("已删除应用", "Removed App")
        }
    }

    public func appScopeLabel(for appRuleIDs: [RuleID]) -> String {
        guard !appRuleIDs.isEmpty else { return L10n.t("所有应用", "All Apps") }
        let names = appRuleNames(for: appRuleIDs)
        if names.count == 1 { return names[0] }
        return L10n.t("\(names[0]) 等 \(names.count) 个应用", "\(names[0]) +\(names.count - 1)")
    }

    private func cfgIndexInBounds(_ idx: Int, count: Int) -> Bool {
        idx >= 0 && idx < count
    }

    // MARK: - Quick Rule Creation from Connections Inspector

    public func quickRouteAppToDefaultProxy(
        appName: String,
        processPath: String?,
        signingIdentifier: String?
    ) async {
        guard let defaultProxy = config.defaultProxy else {
            selectedSection = .proxies
            showToast(L10n.t(
                "请先添加一个上游代理，再为「\(appName)」指定出口",
                "Add an upstream proxy before routing \"\(appName)\""
            ))
            return
        }

        // 1. Check if an existing app rule already matches
        if let existingRule = findMatchingAppRule(appName: appName, processPath: processPath, signingIdentifier: signingIdentifier) {
            await persistAndApply { cfg in
                if let idx = cfg.appRules.firstIndex(where: { $0.id == existingRule.id }) {
                    cfg.appRules[idx].outlet = .proxy(defaultProxy.id)
                    cfg.appRules[idx].isEnabled = true
                }
                if !cfg.isMasterEnabled {
                    cfg.isMasterEnabled = true
                }
            }
            showToast(L10n.t(
                "已将「\(existingRule.displayName)」出口切换至默认代理「\(defaultProxy.name)」",
                "Switched \"\(existingRule.displayName)\" to default proxy \"\(defaultProxy.name)\""
            ))
            return
        }

        // 2. Try to derive a `.app` bundle or standalone binary target from processPath
        let target: AppTarget
        var displayName = appName
        var isCustomPath = true

        if let rawPath = processPath, !rawPath.isEmpty {
            let normalized = PathNormalizer.normalize(rawPath, resolveSymlinks: false)
            if let bundleURL = Self.enclosingAppBundleURL(for: normalized),
               let discovered = try? appDiscovery.inspectApplication(at: bundleURL) {
                target = discovered.makeAppTarget()
                displayName = discovered.displayName
                isCustomPath = discovered.isCustomPath
            } else if let bundleURL = Self.enclosingAppBundleURL(for: normalized) {
                let normBundle = PathNormalizer.normalize(bundleURL.path, resolveSymlinks: false)
                target = .bundlePrefix(bundlePath: normBundle, bundleIdentifier: nil, signingIdentifier: signingIdentifier)
                isCustomPath = !normBundle.hasPrefix("/Applications/")
            } else {
                target = .executablePath(path: normalized, signingIdentifier: signingIdentifier)
            }
        } else if let sig = signingIdentifier, !sig.isEmpty {
            target = .signingIdentifier(sig)
        } else {
            showToast(L10n.t(
                "缺少「\(appName)」的路径或签名信息，请在「应用」页手动添加",
                "Missing path or signing info for \"\(appName)\". Add it manually in the Apps tab."
            ))
            return
        }

        let newRule = AppRule(
            displayName: displayName,
            target: target,
            outlet: .proxy(defaultProxy.id),
            protocolPolicy: .tcpOnly,
            isEnabled: true,
            isCustomPath: isCustomPath
        )

        await persistAndApply { cfg in
            cfg.appRules.insert(newRule, at: 0)
            if !cfg.isMasterEnabled {
                cfg.isMasterEnabled = true
            }
        }
        showToast(L10n.t(
            "已新增「\(displayName)」→ 默认代理「\(defaultProxy.name)」并立即生效",
            "Added \"\(displayName)\" → default proxy \"\(defaultProxy.name)\""
        ))
    }

    public func quickBlockDestination(destination: String) async {
        let host = Self.extractHost(from: destination)
        guard !host.isEmpty else {
            showToast(L10n.t("无法从目标地址解析域名或 IP", "Unable to parse domain or IP from destination"))
            return
        }

        if config.domainRules.contains(where: {
            $0.isEnabled && $0.outlet == .reject && $0.isGlobalScope && $0.hostPatterns.contains(where: { $0.caseInsensitiveCompare(host) == .orderedSame })
        }) {
            showToast(L10n.t("已存在针对「\(host)」的拦截规则", "A block rule for \"\(host)\" already exists"))
            return
        }

        let blockRule = DomainRule(
            name: L10n.t("拦截 \(host)", "Block \(host)"),
            appRuleID: nil,
            hostPatterns: [host],
            ports: [],
            transport: .any,
            outlet: .reject,
            isEnabled: true
        )

        await persistAndApply { cfg in
            cfg.domainRules.insert(blockRule, at: 0)
            if !cfg.isMasterEnabled {
                cfg.isMasterEnabled = true
            }
        }
        showToast(L10n.t("已添加规则拦截「\(host)」并立即生效", "Added rule to block \"\(host)\""))
    }

    private func findMatchingAppRule(appName: String, processPath: String?, signingIdentifier: String?) -> AppRule? {
        for rule in config.appRules {
            switch rule.target {
            case .bundlePrefix(let bundlePath, _, let ruleSig):
                if let processPath, !processPath.isEmpty, PathNormalizer.isExecutable(processPath, insideBundle: bundlePath) {
                    return rule
                }
                if let signingIdentifier, let ruleSig, !signingIdentifier.isEmpty, signingIdentifier == ruleSig {
                    return rule
                }
            case .executablePath(let path, let ruleSig):
                if let processPath, !processPath.isEmpty, PathNormalizer.pathsEqual(processPath, path) {
                    return rule
                }
                if let signingIdentifier, let ruleSig, !signingIdentifier.isEmpty, signingIdentifier == ruleSig {
                    return rule
                }
            case .signingIdentifier(let ruleSig):
                if let signingIdentifier, !signingIdentifier.isEmpty, signingIdentifier == ruleSig {
                    return rule
                }
            }
            if rule.displayName.caseInsensitiveCompare(appName) == .orderedSame {
                return rule
            }
        }
        return nil
    }

    private static func enclosingAppBundleURL(for path: String) -> URL? {
        guard let range = path.range(of: ".app/", options: .caseInsensitive) else {
            if path.lowercased().hasSuffix(".app") {
                return URL(fileURLWithPath: path)
            }
            return nil
        }
        let bundlePath = String(path[..<range.upperBound].dropLast())
        return URL(fileURLWithPath: bundlePath)
    }

    public static func extractHost(from destination: String) -> String {
        let trimmed = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("[") {
            if let closeIdx = trimmed.firstIndex(of: "]") {
                let start = trimmed.index(after: trimmed.startIndex)
                return String(trimmed[start..<closeIdx])
            }
        }
        // Single colon -> host:port; multiple colons without brackets -> bare IPv6
        let colonCount = trimmed.filter { $0 == ":" }.count
        if colonCount == 1, let lastColon = trimmed.lastIndex(of: ":") {
            return String(trimmed[..<lastColon])
        }
        return trimmed
    }

    // MARK: - Connections Cursor Polling

    public func setConnectionsViewVisible(_ visible: Bool) {
        isConnectionsViewVisible = visible
        if visible {
            startConnectionPollingIfNeeded()
        } else {
            connectionPollingTask?.cancel()
            connectionPollingTask = nil
        }
    }

    public func toggleConnectionPollingPaused() {
        isConnectionPollingPaused.toggle()
        if isConnectionPollingPaused {
            connectionPollingTask?.cancel()
            connectionPollingTask = nil
        } else if isConnectionsViewVisible {
            startConnectionPollingIfNeeded()
        }
    }

    public func refreshConnectionsNow() async {
        await pollConnectionsOnce()
    }

    public func clearConnectionHistory() async {
        do {
            try await connections.clearHistory()
            connectionEvents.removeAll()
            connectionCursor = 0
            droppedEventCount = 0
            selectedEventID = nil
            showToast(L10n.t("已清空历史事件", "Connection history cleared"))
        } catch {
            showToast(L10n.t("清空历史失败：\(error.localizedDescription)", "Failed to clear history: \(error.localizedDescription)"))
        }
    }

    private func startConnectionPollingIfNeeded() {
        guard isConnectionsViewVisible, !isConnectionPollingPaused else { return }
        connectionPollingTask?.cancel()
        connectionPollingTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.isConnectionsViewVisible && !self.isConnectionPollingPaused {
                await self.pollConnectionsOnce()
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            }
        }
    }

    private func pollConnectionsOnce() async {
        do {
            let snapshot = try await connections.fetchSnapshot(sinceCursor: connectionCursor, maxEvents: 100)
            if connectionSessionID != snapshot.sessionID {
                connectionSessionID = snapshot.sessionID
                connectionEvents = []
                connectionCursor = 0
                if snapshot.events.isEmpty && snapshot.nextCursor > 0 {
                    let fullSnapshot = try await connections.fetchSnapshot(sinceCursor: 0, maxEvents: 200)
                    applySnapshot(fullSnapshot)
                    return
                }
            }
            applySnapshot(snapshot)
        } catch {
            // Avoid spamming toast during background polling if extension is stopped
        }
    }

    private func applySnapshot(_ snapshot: ConnectionSnapshot) {
        activeFlows = snapshot.activeFlows
        droppedEventCount = snapshot.droppedEventCount
        connectionCursor = max(connectionCursor, snapshot.nextCursor)

        if !snapshot.events.isEmpty {
            let existingIDs = Set(connectionEvents.map(\.id))
            let newEvents = snapshot.events.filter { !existingIDs.contains($0.id) }
            if !newEvents.isEmpty {
                connectionEvents.insert(contentsOf: newEvents.sorted(by: { $0.sequence > $1.sequence }), at: 0)
                if connectionEvents.count > 500 {
                    connectionEvents.removeLast(connectionEvents.count - 500)
                }
            }
        }

        if selectedEventID == nil {
            selectedEventID = connectionEvents.first?.id
        }
        if selectedActiveFlowID == nil {
            selectedActiveFlowID = activeFlows.first?.id
        }
    }

    // Only emit a parsed port. An unbracketed IPv6 address can end in a numeric hextet.
    private static func redactedDestination(_ destination: String) -> String {
        guard let match = destination.wholeMatch(of: /(?:\[[^\]\s]+\]|[^:\[\]\s]+):([0-9]{1,5})/),
              let port = UInt16(match.1), port > 0 else {
            return "<redacted-destination>"
        }
        return "<redacted-host>:\(port)"
    }

    // App names, labels, paths and free-form reasons may all contain private routing data.
    func formattedDiagnosticSummary(for event: ConnectionEvent) -> String {
        let destination = Self.redactedDestination(event.destination)
        return [
            L10n.t("OpenProxy 连接诊断摘要（已脱敏）", "OpenProxy Connection Diagnostics (Redacted)"),
            L10n.t("时间：\(FormatHelpers.timestampString(event.timestamp))", "Time: \(FormatHelpers.timestampString(event.timestamp))"),
            L10n.t("应用：<redacted-app>", "App: <redacted-app>"),
            L10n.t("协议：\(event.transport.rawValue.uppercased())", "Protocol: \(event.transport.rawValue.uppercased())"),
            L10n.t("目标地址：\(destination)", "Destination: \(destination)"),
            L10n.t("动作：\(event.action.displayLabel)", "Action: \(event.action.displayLabel)"),
            event.failureReason.map { L10n.t("失败类别：\($0.rawValue)", "Failure category: \($0.rawValue)") }
        ].compactMap { $0 }.joined(separator: "\n")
    }

    public func copyRedactedDiagnostics(event: ConnectionEvent) {
        copyToPasteboard(formattedDiagnosticSummary(for: event))
        showToast(L10n.t("已复制脱敏诊断摘要", "Copied redacted diagnostics"))
    }

    func formattedDiagnosticSummary(for activeFlow: ActiveFlowInfo) -> String {
        let destination = Self.redactedDestination(activeFlow.destination)
        return [
            L10n.t("OpenProxy 活跃连接摘要（已脱敏）", "OpenProxy Active Flow Summary (Redacted)"),
            L10n.t("开始时间：\(FormatHelpers.timestampString(activeFlow.startedAt))", "Started At: \(FormatHelpers.timestampString(activeFlow.startedAt))"),
            L10n.t("应用：<redacted-app>", "App: <redacted-app>"),
            L10n.t("协议：\(activeFlow.transport.rawValue.uppercased())", "Protocol: \(activeFlow.transport.rawValue.uppercased())"),
            L10n.t("目标地址：\(destination)", "Destination: \(destination)")
        ].joined(separator: "\n")
    }

    public func copyRedactedDiagnostics(activeFlow: ActiveFlowInfo) {
        copyToPasteboard(formattedDiagnosticSummary(for: activeFlow))
        showToast(L10n.t("已复制脱敏连接摘要", "Copied redacted flow summary"))
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - Settings, Launch at Login, JSON Import/Export & Extension

    public func setKeepInMenuBarOnClose(_ enabled: Bool) {
        keepInMenuBarOnClose = enabled
        MenuBarPreferences.keepInMenuBarOnClose = enabled
        showToast(
            enabled
                ? L10n.t("关闭窗口时将驻留在顶部菜单栏", "Closing the window will keep OpenProxy in the Menu Bar")
                : L10n.t("关闭最后一个窗口时将退出 OpenProxy", "Closing the last window will quit OpenProxy")
        )
    }

    public func setKeepSystemAwake(_ enabled: Bool) {
        keepSystemAwake = enabled
        KeepAwakePreferences.keepSystemAwake = enabled
        schedulePowerAssertionSync(showResultToast: true)
    }

    public func setKeepAwakePauseOnLowBattery(_ enabled: Bool) {
        keepAwakePauseOnLowBattery = enabled
        KeepAwakePreferences.pauseOnLowBattery = enabled
        schedulePowerAssertionSync(showResultToast: false)
    }

    private func schedulePowerAssertionSync(showResultToast: Bool) {
        powerAssertionDesiredRevision &+= 1
        if showResultToast {
            powerAssertionPendingToast = true
        }
        guard powerAssertionSyncTask == nil else { return }
        powerAssertionSyncTask = Task { [weak self] in
            guard let self else { return }
            await self.drainPowerAssertionSyncQueue()
        }
    }

    private func drainPowerAssertionSyncQueue() async {
        defer { powerAssertionSyncTask = nil }
        while !Task.isCancelled, powerAssertionAppliedRevision != powerAssertionDesiredRevision {
            let revision = powerAssertionDesiredRevision
            let desiredEnabled = keepSystemAwake
            let desiredPauseOnLowBattery = keepAwakePauseOnLowBattery
            let shouldToast = powerAssertionPendingToast
            powerAssertionPendingToast = false

            await powerAssertion.setPauseOnLowBattery(desiredPauseOnLowBattery)
            if Task.isCancelled { return }
            await powerAssertion.setEnabled(desiredEnabled)
            if Task.isCancelled { return }

            let latestStatus = await powerAssertion.currentStatus()
            if Task.isCancelled { return }
            powerAssertionAppliedRevision = revision

            guard powerAssertionDesiredRevision == revision else { continue }
            guard acceptPowerAssertionStatus(latestStatus) else { continue }

            if let failure = latestStatus.failure {
                presentKeepAwakeFailureToast(failure)
            } else if shouldToast {
                presentKeepAwakeSuccessToast(for: latestStatus, requestedEnabled: desiredEnabled)
            }
        }
    }

    @discardableResult
    private func acceptPowerAssertionStatus(_ status: PowerAssertionStatus) -> Bool {
        if status.sequence < powerAssertionLastSequence {
            return false
        }
        let previous = powerAssertionStatus
        powerAssertionLastSequence = status.sequence
        powerAssertionStatus = status

        if let failure = status.failure {
            if failure != previous.failure || !isShowingKeepAwakeToast {
                presentKeepAwakeFailureToast(failure)
            }
        } else if isShowingKeepAwakeToast, !status.hasSameState(as: previous) {
            clearKeepAwakeToast()
        }
        return true
    }

    private func presentKeepAwakeFailureToast(_ failure: PowerAssertionFailure) {
        switch failure {
        case .acquireFailed(let code):
            showKeepAwakeToast(L10n.t(
                "无法开启防止系统休眠（系统错误码 \(code)）",
                "Failed to enable Keep Mac Awake (system code \(code))"
            ))
        case .releaseFailed(let code):
            showKeepAwakeToast(L10n.t(
                "释放系统防休眠断言失败（系统错误码 \(code)），将自动重试",
                "Failed to release sleep assertion (system code \(code)); will retry automatically"
            ))
        }
    }

    private func presentKeepAwakeSuccessToast(for status: PowerAssertionStatus, requestedEnabled: Bool) {
        if requestedEnabled {
            if status.pausedForLowBattery {
                showKeepAwakeToast(L10n.t(
                    "已开启防止系统休眠（当前电量 ≤ 20%，自动暂停中）",
                    "Keep Mac Awake enabled (paused on battery ≤ 20%)"
                ))
            } else if status.isHoldingAssertion {
                showKeepAwakeToast(L10n.t(
                    "已开启防止系统休眠（屏幕仍可自动熄灭）",
                    "Keep Mac Awake enabled (display can still sleep)"
                ))
            }
        } else {
            showKeepAwakeToast(L10n.t("已关闭防止系统休眠", "Keep Mac Awake disabled"))
        }
    }

    private func showKeepAwakeToast(_ message: String) {
        showToast(message)
        isShowingKeepAwakeToast = true
    }

    private func clearKeepAwakeToast() {
        isShowingKeepAwakeToast = false
        toastDismissTask?.cancel()
        toastDismissTask = nil
        toastMessage = nil
    }

    public func copyClamshellCommand(enable: Bool) {
        copyToPasteboard(enable ? "sudo pmset -a disablesleep 1" : "sudo pmset -a disablesleep 0")
        showToast(
            enable
                ? L10n.t("已复制开启合盖不休眠命令", "Copied enable lid-closed command")
                : L10n.t("已复制恢复默认休眠命令", "Copied restore sleep command")
        )
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try launchAtLogin.setEnabled(enabled)
            isLaunchAtLoginEnabled = launchAtLogin.isEnabled
            showToast(
                isLaunchAtLoginEnabled
                    ? L10n.t("已开启登录后自动启动 OpenProxy", "Enabled Launch at Login for OpenProxy")
                    : L10n.t("已关闭登录自动启动", "Disabled Launch at Login")
            )
        } catch {
            isLaunchAtLoginEnabled = launchAtLogin.isEnabled
            bannerErrorMessage = L10n.t(
                "更新登录自启设置失败：\(error.localizedDescription)",
                "Failed to update Launch at Login: \(error.localizedDescription)"
            )
        }
    }

    public func exportSanitizedConfigData() throws -> Data {
        try ConfigCodec.exportSanitizedJSON(config)
    }

    public func exportPrivacyRedactedConfigData() throws -> Data {
        try ConfigCodec.exportPrivacyRedactedJSON(config)
    }

    private static let maxImportBytes = 2 * 1024 * 1024

    private static func importValidationError(_ config: RoutingConfig) -> String? {
        var proxyIDs = Set<ProxyID>()
        var localPorts = Set<UInt16>()
        let invalidPort = L10n.t("导入失败：端口必须为 1–65535", "Import failed: ports must be in 1–65535")
        for proxy in config.proxies {
            guard proxyIDs.insert(proxy.id).inserted else {
                return L10n.t("导入失败：代理 ID 重复", "Import failed: duplicate proxy ID")
            }
            let kinds = [proxy.isSSHTunnel, proxy.isHysteria2, proxy.isVLESSReality]
            guard kinds.filter({ $0 }).count <= 1 else {
                return L10n.t(
                    "导入失败：每个代理只能选择一种托管隧道类型",
                    "Import failed: a proxy can have only one managed tunnel type"
                )
            }
            // Decoding as UInt16 already enforces the upper bound.
            guard proxy.port > 0, proxy.managedRemotePort != 0 else { return invalidPort }
            if let host = proxy.managedRemoteHost, host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return L10n.t("导入失败：托管隧道的服务器地址不能为空", "Import failed: managed tunnels require a server host")
            }
            if proxy.isManagedTunnel, !localPorts.insert(proxy.port).inserted {
                return L10n.t(
                    "导入失败：多个托管隧道使用本地端口 \(proxy.port)",
                    "Import failed: multiple managed tunnels use local port \(proxy.port)"
                )
            }
        }
        if config.domainRules.contains(where: { $0.ports.contains(0) })
            || config.profiles.contains(where: { $0.domainRules.contains(where: { $0.ports.contains(0) }) }) {
            return invalidPort
        }
        return nil
    }

    public func importConfig(from data: Data) async {
        guard data.count <= Self.maxImportBytes else {
            bannerErrorMessage = L10n.t(
                "导入配置 JSON 过大（上限 2 MiB）",
                "Config JSON exceeds the 2 MiB import limit"
            )
            return
        }
        do {
            var decoded = try ConfigCodec.decode(data)
            if let error = Self.importValidationError(decoded) {
                bannerErrorMessage = error
                return
            }
            let validProxyIDs = Set(decoded.proxies.map(\.id))
            // Security invariant: never allow imported files to bind local Keychain keys
            // or pre-approve remote plaintext authentication.
            for index in decoded.proxies.indices {
                decoded.proxies[index].credentialKey = nil
                decoded.proxies[index].allowPlaintextRemoteAuth = false
                if decoded.proxies[index].isManagedTunnel {
                    decoded.proxies[index].proto = .socks5
                    decoded.proxies[index].host = "127.0.0.1"
                    decoded.proxies[index].username = nil
                }
                if let fb = decoded.proxies[index].fallbackProxyID,
                   fb == decoded.proxies[index].id || !validProxyIDs.contains(fb) {
                    decoded.proxies[index].fallbackProxyID = nil
                }
            }
            let sanitizedImport = decoded
            // Check before persistence moves any supplied secrets into Keychain.
            let missingSecretsCount = sanitizedImport.proxies.count { proxy in
                if let ssh = proxy.sshTunnel, ssh.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return true
                }
                return Self.needsManagedSecrets(hysteria2: proxy.hysteria2, vlessReality: proxy.vlessReality)
            }
            let didSave = await persistAndApply(syncActiveProfile: false, afterSave: {
                // An imported endpoint may reuse a local ID with new or missing credentials.
                await singBoxTunnels.stopAll()
            }) { cfg in
                cfg = sanitizedImport
                cfg.ownerUID = getuid()
            }
            guard didSave else { return }
            if missingSecretsCount > 0 {
                showToast(L10n.t(
                    "配置已导入。请为 \(missingSecretsCount) 个缺少凭据的托管隧道重新输入认证密钥",
                    "Configuration imported. Re-enter authentication secrets for \(missingSecretsCount) managed tunnel(s) missing credentials."
                ))
            } else {
                showToast(L10n.t(
                    "已导入配置：\(sanitizedImport.proxies.count) 个代理、\(sanitizedImport.appRules.count) 个应用、\(sanitizedImport.domainRules.count) 条规则（如需认证，请重新配置凭据）",
                    "Imported \(sanitizedImport.proxies.count) proxy/proxies, \(sanitizedImport.appRules.count) app(s), \(sanitizedImport.domainRules.count) rule(s) (re-enter credentials if required)"
                ))
            }
        } catch is DecodingError {
            bannerErrorMessage = L10n.t(
                "导入失败：请检查 JSON 格式及端口范围（1–65535）",
                "Import failed: check the JSON format and port range (1–65535)"
            )
        } catch {
            bannerErrorMessage = L10n.t(
                "导入配置 JSON 失败：\(error.localizedDescription)",
                "Failed to import config JSON: \(error.localizedDescription)"
            )
        }
    }

    public func installAndActivateExtension() async {
        isBusyWithExtension = true
        defer { isBusyWithExtension = false }
        bannerErrorMessage = nil

        do {
            try await tunnel.installAndActivateExtension()
            showToast(L10n.t("已提交系统扩展激活请求", "Submitted system extension activation request"))
            if config.hasAnyEnabledProxyRule {
                _ = await requestTunnelSync().value
            }
        } catch {
            bannerErrorMessage = L10n.t(
                "安装/激活系统扩展失败：\(error.localizedDescription)",
                "Failed to install/activate system extension: \(error.localizedDescription)"
            )
        }
    }

    public func checkExtensionHealth() async {
        isBusyWithExtension = true
        defer { isBusyWithExtension = false }

        await refreshTunnelState()

        do {
            let info = try await tunnel.fetchHealth()
            healthInfo = info
            appliedRevision = info.appliedRevision
            if !info.missingCredentialProxyIDs.isEmpty {
                showToast(L10n.t(
                    "检测到 \(info.missingCredentialProxyIDs.count) 个代理缺少内存凭证，请重新保存代理",
                    "Detected \(info.missingCredentialProxyIDs.count) proxy/proxies missing in-memory credentials; please re-save"
                ))
            } else {
                showToast(L10n.t(
                    "扩展运行正常（已应用版本 r\(info.appliedRevision)，活跃流 \(info.activeFlowCount)）",
                    "Extension healthy (revision r\(info.appliedRevision), \(info.activeFlowCount) active flows)"
                ))
            }
        } catch {
            if tunnelState.isRunning {
                bannerErrorMessage = L10n.t(
                    "健康检查失败：\(error.localizedDescription)",
                    "Health check failed: \(error.localizedDescription)"
                )
            } else {
                showToast(L10n.t("当前状态：\(effectiveStatusLabel)", "Current status: \(effectiveStatusLabel)"))
            }
        }
    }

    public func uninstallExtension() async {
        beginIntentionalStop()
        defer { ruleSync.endStop() }
        isBusyWithExtension = true
        defer { isBusyWithExtension = false }

        do {
            try await tunnel.uninstallExtension()
            healthInfo = nil
            appliedRevision = 0
            showToast(L10n.t("已提交系统扩展卸载请求", "Submitted system extension uninstall request"))
        } catch {
            bannerErrorMessage = L10n.t(
                "卸载扩展失败：\(error.localizedDescription)",
                "Failed to uninstall extension: \(error.localizedDescription)"
            )
        }
    }

    /// Emergency stop does NOT depend on extension responsiveness; immediately tears down tunnel
    /// and restores macOS system default network path.
    public func emergencyStop() async {
        beginIntentionalStop()
        defer { ruleSync.endStop() }
        manuallyStartedSSHTunnelIDs.removeAll()
        manuallyPausedSSHTunnelIDs.removeAll()
        await sshTunnels.stopAll()
        await singBoxTunnels.stopAll()
        await tunnel.emergencyStop()
        healthInfo = nil
        var updated = config
        updated.isMasterEnabled = false
        updated.revision += 1
        Self.syncActiveProfileSnapshot(in: &updated)
        if let saved = try? await saveConfigWithCredentials(updated) {
            config = saved
            desiredRevision = saved.revision
        } else {
            config = updated
            desiredRevision = updated.revision
        }
        bannerErrorMessage = nil
        showToast(L10n.t(
            "已紧急停用透明代理，全部流量恢复系统默认路径",
            "Emergency stop complete. All traffic restored to system default path."
        ))
    }

    public func updateDestinationScopePolicy(_ mutate: (inout DestinationScopePolicy) -> Void) async {
        await persistAndApply { cfg in
            mutate(&cfg.destinationScopePolicy)
        }
        showToast(L10n.t("已更新地址绕过策略", "Updated address bypass policy"))
    }

    public func openSystemSettingsNetworkExtensions() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        } else if let fallback = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") {
            NSWorkspace.shared.open(fallback)
        }
    }

    private func refreshHealthQuietly() async {
        if let info = try? await tunnel.fetchHealth() {
            healthInfo = info
            appliedRevision = info.appliedRevision
        }
    }

    // MARK: - Helpers

    public func showToast(_ message: String) {
        isShowingKeepAwakeToast = false
        toastMessage = message
        toastDismissTask?.cancel()
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
            self?.isShowingKeepAwakeToast = false
        }
    }

    public static func credentialKey(for proxyID: ProxyID) -> String {
        "openproxy.proxy.\(proxyID.uuidString)"
    }

    private static func targetsMatch(_ lhs: AppTarget, _ rhs: AppTarget) -> Bool {
        switch (lhs, rhs) {
        case let (.bundlePrefix(lp, lbid, _), .bundlePrefix(rp, rbid, _)):
            if PathNormalizer.pathsEqual(lp, rp) { return true }
            if let lbid, let rbid, !lbid.isEmpty, lbid == rbid { return true }
            return false
        case let (.executablePath(lp, _), .executablePath(rp, _)):
            return PathNormalizer.pathsEqual(lp, rp)
        case let (.signingIdentifier(ls), .signingIdentifier(rs)):
            return ls == rs
        default:
            return false
        }
    }
}
