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
                "管理多个上游 SOCKS5 / HTTP CONNECT 代理、默认出口与主备故障转移，密码存入 Keychain",
                "Manage multiple upstream SOCKS5 / HTTP CONNECT proxies, default outlets, and failover with Keychain-backed passwords"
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

    // MARK: - Navigation & Global State

    public var selectedSection: SidebarSection = .apps
    public var isPreviewFakeMode: Bool

    public var config: RoutingConfig = RoutingConfig(ownerUID: getuid())
    public var desiredRevision: UInt64 = 1
    public var appliedRevision: UInt64 = 0
    public var tunnelState: TunnelState = .notInstalled
    public var healthInfo: ProviderHealthInfo?
    public var isSyncingConfig: Bool = false
    public var isLaunchAtLoginEnabled: Bool = false
    public var keepInMenuBarOnClose: Bool = MenuBarPreferences.keepInMenuBarOnClose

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
    private var stateObservationTask: Task<Void, Never>?
    private var connectionPollingTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?

    public init(
        tunnel: any TunnelControlling,
        credentials: any CredentialStoring,
        appDiscovery: any AppDiscovering,
        prober: any ProxyProbing,
        connections: any ConnectionObserving,
        configEditor: any ConfigEditing,
        launchAtLogin: any LaunchAtLoginControlling = FakeLaunchAtLoginController(),
        isPreviewFakeMode: Bool = false
    ) {
        self.tunnel = tunnel
        self.credentials = credentials
        self.appDiscovery = appDiscovery
        self.prober = prober
        self.connections = connections
        self.configEditor = configEditor
        self.launchAtLogin = launchAtLogin
        self.isPreviewFakeMode = isPreviewFakeMode
        self.isLaunchAtLoginEnabled = launchAtLogin.isEnabled
    }

    // MARK: - Computed Status Properties

    /// True when master switch is ON and tunnel is stopped simply because no enabled app/domain rule routes through a proxy/block yet.
    public var isAwaitingAppProxyAssignment: Bool {
        config.isMasterEnabled && !config.hasAnyEnabledProxyRule && tunnelState == .stopped
    }

    public var effectiveStatusLabel: String {
        if isAwaitingAppProxyAssignment {
            return L10n.t("待为应用指定代理", "Awaiting App Proxy")
        }
        return tunnelState.localizedShortLabel
    }

    public var effectiveStatusTone: StatusTone {
        if isAwaitingAppProxyAssignment {
            return .amber
        }
        return tunnelState.statusTone
    }

    public var effectiveStatusIsPulsing: Bool {
        tunnelState.isTransitioning
    }

    public var effectiveFooterExtensionText: String {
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
        guard !hasStarted else { return }
        hasStarted = true

        isLaunchAtLoginEnabled = launchAtLogin.isEnabled

        do {
            let loaded = try await configEditor.loadConfig()
            config = loaded
            desiredRevision = loaded.revision
        } catch {
            bannerErrorMessage = L10n.t(
                "读取配置失败：\(error.localizedDescription)",
                "Failed to load configuration: \(error.localizedDescription)"
            )
        }

        tunnelState = await tunnel.currentState
        updateAppliedRevision(from: tunnelState)

        stateObservationTask?.cancel()
        stateObservationTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.tunnel.stateStream()
            for await newState in stream {
                if Task.isCancelled { break }
                self.handleTunnelStateUpdate(newState)
            }
        }

        if tunnelState.isRunning {
            await refreshHealthQuietly()
        } else if case .stopped = tunnelState, config.hasAnyEnabledProxyRule {
            await pushConfigToTunnelIfReady()
        }
    }

    public func stopObserving() {
        stateObservationTask?.cancel()
        stateObservationTask = nil
        connectionPollingTask?.cancel()
        connectionPollingTask = nil
        toastDismissTask?.cancel()
        toastDismissTask = nil
    }

    /// Invoked during app termination to enforce the "App exits -> tunnel stops" invariant.
    public func shutdownForTermination() async {
        stopObserving()
        do {
            try await tunnel.stopTunnel()
        } catch {
            await tunnel.emergencyStop()
        }
    }

    private func handleTunnelStateUpdate(_ newState: TunnelState) {
        tunnelState = newState
        updateAppliedRevision(from: newState)
        if case .connected = newState {
            bannerErrorMessage = nil
            Task { await refreshHealthQuietly() }
        }
    }

    private func updateAppliedRevision(from state: TunnelState) {
        if case .connected(let applied, _) = state {
            appliedRevision = applied
        }
    }

    // MARK: - Config Persistence & Reconciliation

    @discardableResult
    private func persistAndApply(
        syncActiveProfile: Bool = true,
        _ mutate: (inout RoutingConfig) -> Void
    ) async -> Bool {
        isSyncingConfig = true
        defer { isSyncingConfig = false }

        var updated = config
        mutate(&updated)
        if syncActiveProfile {
            Self.syncActiveProfileSnapshot(in: &updated)
        }
        updated.ownerUID = getuid()
        updated.revision = max(config.revision + 1, desiredRevision + 1)

        do {
            let saved = try await configEditor.saveConfig(updated)
            config = saved
            desiredRevision = saved.revision
        } catch {
            bannerErrorMessage = L10n.t(
                "保存配置失败：\(error.localizedDescription)",
                "Failed to save configuration: \(error.localizedDescription)"
            )
            return false
        }

        await pushConfigToTunnelIfReady()
        return true
    }

    private func pushConfigToTunnelIfReady() async {
        switch tunnelState {
        case .notInstalled, .needsExtensionApproval, .needsVPNPermission, .needsRestart:
            return
        case .activating:
            return
        case .stopped, .connected, .missingCredentials, .error:
            break
        }

        do {
            if config.hasAnyEnabledProxyRule {
                if tunnelState.isRunning {
                    let result = try await tunnel.applyConfig(config)
                    appliedRevision = result.appliedRevision
                    if !result.accepted, let reason = result.reason {
                        bannerErrorMessage = L10n.t(
                            "配置未生效：\(reason)",
                            "Configuration was not applied: \(reason)"
                        )
                    } else {
                        bannerErrorMessage = nil
                    }
                } else {
                    try await tunnel.startTunnel(config: config)
                    let result = try await tunnel.applyConfig(config)
                    appliedRevision = result.appliedRevision
                    bannerErrorMessage = nil
                }
            } else {
                if tunnelState.isRunning {
                    let result = try await tunnel.applyConfig(config)
                    appliedRevision = result.appliedRevision
                    if (await tunnel.currentState).isRunning {
                        try await tunnel.stopTunnel()
                    }
                }
            }
        } catch {
            bannerErrorMessage = L10n.t(
                "同步规则至系统扩展失败：\(error.localizedDescription)",
                "Failed to sync rules to system extension: \(error.localizedDescription)"
            )
        }
    }

    // MARK: - Master Toggle & Apps Management

    public func setMasterEnabled(_ enabled: Bool) async {
        await persistAndApply { cfg in
            cfg.isMasterEnabled = enabled
        }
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
            // Detach domain rules scoped specifically to the removed app
            for idx in cfg.domainRules.indices where cfg.domainRules[idx].appRuleID == ruleID {
                cfg.domainRules[idx].appRuleID = nil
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
        guard let key = proxy.credentialKey, !key.isEmpty else { return false }
        return (try? credentials.loadPassword(forKey: key)) != nil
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
        fallbackProxyID: ProxyID?
    ) async -> Bool {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            showToast(L10n.t("请填写上游代理主机地址", "Please enter an upstream proxy host"))
            return false
        }
        guard port > 0 else {
            showToast(L10n.t("请填写 1–65535 之间的有效端口号", "Please enter a valid port between 1 and 65535"))
            return false
        }

        let existing = editingID.flatMap { config.proxy(id: $0) }
        let endpointID = existing?.id ?? UUID()
        let key = existing?.credentialKey ?? Self.credentialKey(for: endpointID)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let previouslyStored = existing.map { hasStoredPassword(for: $0) } ?? false
        let endpointChanged: Bool = {
            guard let existing else { return false }
            let oldHost = existing.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return oldHost != trimmedHost.lowercased() || existing.port != port || existing.proto != proto
        }()
        let canReuseStoredPassword = previouslyStored && !clearPassword && !endpointChanged

        let probeDraft = ProxyEndpoint(
            id: endpointID,
            name: name,
            proto: proto,
            host: trimmedHost,
            port: port
        )
        let willHaveAuth = !trimmedUser.isEmpty || !password.isEmpty || canReuseStoredPassword
        if !probeDraft.isLoopbackHost && willHaveAuth && !allowPlaintextRemoteAuth {
            showToast(L10n.t(
                "向非本机代理发送明文认证前，请先勾选风险确认",
                "Confirm the plaintext remote authentication warning before saving"
            ))
            return false
        }

        isSavingProxy = true
        defer { isSavingProxy = false }

        var finalCredentialKey: String? = canReuseStoredPassword ? key : nil
        do {
            if clearPassword || (endpointChanged && password.isEmpty) {
                try? credentials.deletePassword(forKey: key)
                finalCredentialKey = nil
            } else if !password.isEmpty {
                try credentials.savePassword(password, forKey: key)
                finalCredentialKey = key
            } else if trimmedUser.isEmpty && !canReuseStoredPassword {
                try? credentials.deletePassword(forKey: key)
                finalCredentialKey = nil
            }
        } catch {
            bannerErrorMessage = L10n.t(
                "保存代理密码至 Keychain 失败：\(error.localizedDescription)",
                "Failed to save proxy password to Keychain: \(error.localizedDescription)"
            )
            return false
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty
            ? (proto == .socks5 ? "SOCKS5 (\(trimmedHost))" : "HTTP (\(trimmedHost))")
            : trimmedName
        let wasEmptyProxies = config.proxies.isEmpty
        let shouldBeDefault = wasEmptyProxies || makeDefault || (existing?.isDefault == true && config.proxies.count == 1)
        let safeFallbackID = (fallbackProxyID == endpointID) ? nil : fallbackProxyID

        let updatedEndpoint = ProxyEndpoint(
            id: endpointID,
            name: resolvedName,
            proto: proto,
            host: trimmedHost,
            port: port,
            username: trimmedUser.isEmpty ? nil : trimmedUser,
            credentialKey: finalCredentialKey,
            isDefault: shouldBeDefault,
            allowPlaintextRemoteAuth: allowPlaintextRemoteAuth,
            fallbackProxyID: safeFallbackID
        )

        var reboundAppCount = 0

        let didSave = await persistAndApply { cfg in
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
        if let key = target.credentialKey, !key.isEmpty {
            try? credentials.deletePassword(forKey: key)
        }

        var resetRuleCount = 0
        await persistAndApply { cfg in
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

    public func clearStoredProxyPassword(for proxyID: ProxyID) async {
        guard let proxy = config.proxy(id: proxyID), let key = proxy.credentialKey else { return }
        do {
            try credentials.deletePassword(forKey: key)
            await persistAndApply { cfg in
                if let idx = cfg.proxies.firstIndex(where: { $0.id == proxyID }) {
                    cfg.proxies[idx].credentialKey = nil
                }
            }
            showToast(L10n.t(
                "已从 macOS Keychain 清除「\(proxy.name)」密码",
                "Cleared Keychain password for \"\(proxy.name)\""
            ))
        } catch {
            bannerErrorMessage = L10n.t(
                "清除 Keychain 密码失败：\(error.localizedDescription)",
                "Failed to clear Keychain password: \(error.localizedDescription)"
            )
        }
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

        let resolvedUser = (overrideUsername ?? endpoint.username ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPassword: String?
        if let overridePassword, !overridePassword.isEmpty {
            resolvedPassword = overridePassword
        } else if let key = endpoint.credentialKey, !key.isEmpty {
            resolvedPassword = try? credentials.loadPassword(forKey: key)
        } else {
            resolvedPassword = nil
        }

        let probeCredentials: ProxyCredentials?
        if !resolvedUser.isEmpty || (resolvedPassword?.isEmpty == false) {
            probeCredentials = ProxyCredentials(
                proxyID: endpoint.id,
                username: resolvedUser,
                password: resolvedPassword ?? ""
            )
        } else {
            probeCredentials = nil
        }

        let report = await prober.probe(endpoint: endpoint, credentials: probeCredentials)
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
                cfg.activeProfileID = cfg.profiles.first?.id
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
            $0.isEnabled && $0.outlet == .reject && $0.appRuleID == nil && $0.hostPatterns.contains(where: { $0.caseInsensitiveCompare(host) == .orderedSame })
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

    public func copyRedactedDiagnostics(event: ConnectionEvent) {
        let lines: [String] = [
            L10n.t("OpenProxy 连接诊断摘要（已脱敏）", "OpenProxy Connection Diagnostics (Redacted)"),
            L10n.t("时间：\(FormatHelpers.timestampString(event.timestamp))", "Time: \(FormatHelpers.timestampString(event.timestamp))"),
            L10n.t("应用：\(event.appName)", "App: \(event.appName)"),
            L10n.t("进程路径：\(FormatHelpers.redactPath(event.processPath))", "Process Path: \(FormatHelpers.redactPath(event.processPath))"),
            L10n.t("签名标识：\(event.signingIdentifier ?? "无")", "Signing ID: \(event.signingIdentifier ?? "None")"),
            L10n.t("协议：\(event.transport.rawValue.uppercased())", "Protocol: \(event.transport.rawValue.uppercased())"),
            L10n.t("目标地址：\(event.destination)", "Destination: \(event.destination)"),
            L10n.t("目标来源：\(event.destinationSource)", "Destination Source: \(event.destinationSource)"),
            L10n.t("动作 / 出口：\(event.action.displayLabel) · \(event.outletLabel)", "Action / Outlet: \(event.action.displayLabel) · \(event.outletLabel)"),
            L10n.t("命中或失败原因：\(event.reason)", "Match / Failure Reason: \(event.reason)"),
            event.failureReason.map { L10n.t("失败详情：\($0.localizedSummary) (\($0.rawValue))", "Failure Details: \($0.localizedSummary) (\($0.rawValue))") },
            event.latencyMs.map { L10n.t("耗时：\($0) ms", "Latency: \($0) ms") }
        ].compactMap { $0 }

        copyToPasteboard(lines.joined(separator: "\n"))
        showToast(L10n.t("已复制脱敏诊断摘要", "Copied redacted diagnostics"))
    }

    public func copyRedactedDiagnostics(activeFlow: ActiveFlowInfo) {
        let lines: [String] = [
            L10n.t("OpenProxy 活跃连接摘要（已脱敏）", "OpenProxy Active Flow Summary (Redacted)"),
            L10n.t("开始时间：\(FormatHelpers.timestampString(activeFlow.startedAt))", "Started At: \(FormatHelpers.timestampString(activeFlow.startedAt))"),
            L10n.t("应用：\(activeFlow.appName)", "App: \(activeFlow.appName)"),
            L10n.t("进程路径：\(FormatHelpers.redactPath(activeFlow.processPath))", "Process Path: \(FormatHelpers.redactPath(activeFlow.processPath))"),
            L10n.t("协议：\(activeFlow.transport.rawValue.uppercased())", "Protocol: \(activeFlow.transport.rawValue.uppercased())"),
            L10n.t("目标地址：\(activeFlow.destination)", "Destination: \(activeFlow.destination)"),
            L10n.t("出口：\(activeFlow.outletLabel)", "Outlet: \(activeFlow.outletLabel)"),
            L10n.t(
                "流量：上行 \(FormatHelpers.byteString(activeFlow.bytesUp)) / 下行 \(FormatHelpers.byteString(activeFlow.bytesDown))",
                "Traffic: Up \(FormatHelpers.byteString(activeFlow.bytesUp)) / Down \(FormatHelpers.byteString(activeFlow.bytesDown))"
            )
        ]
        copyToPasteboard(lines.joined(separator: "\n"))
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

    private static let maxImportBytes = 2 * 1024 * 1024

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
            let validProxyIDs = Set(decoded.proxies.map(\.id))
            // Security invariant: never allow imported files to bind local Keychain keys
            // or pre-approve remote plaintext authentication.
            for index in decoded.proxies.indices {
                decoded.proxies[index].credentialKey = nil
                decoded.proxies[index].allowPlaintextRemoteAuth = false
                if let fb = decoded.proxies[index].fallbackProxyID,
                   fb == decoded.proxies[index].id || !validProxyIDs.contains(fb) {
                    decoded.proxies[index].fallbackProxyID = nil
                }
            }
            let sanitizedImport = decoded
            let didSave = await persistAndApply(syncActiveProfile: false) { cfg in
                cfg = sanitizedImport
                cfg.ownerUID = getuid()
            }
            guard didSave else { return }
            showToast(L10n.t(
                "已导入配置：\(sanitizedImport.proxies.count) 个代理、\(sanitizedImport.appRules.count) 个应用、\(sanitizedImport.domainRules.count) 条规则（凭据需重新配置）",
                "Imported \(sanitizedImport.proxies.count) proxy/proxies, \(sanitizedImport.appRules.count) app(s), \(sanitizedImport.domainRules.count) rule(s) (re-enter credentials if required)"
            ))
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
                await pushConfigToTunnelIfReady()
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

        tunnelState = await tunnel.currentState
        updateAppliedRevision(from: tunnelState)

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
        await tunnel.emergencyStop()
        healthInfo = nil
        var updated = config
        updated.isMasterEnabled = false
        updated.revision += 1
        Self.syncActiveProfileSnapshot(in: &updated)
        if let saved = try? await configEditor.saveConfig(updated) {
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
        toastMessage = message
        toastDismissTask?.cancel()
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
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
