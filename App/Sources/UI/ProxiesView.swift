import AppKit
import OpenProxyCore
import SwiftUI

public struct ProxiesView: View {
    @Bindable public var viewModel: AppViewModel
    @State private var deletingProxy: ProxyEndpoint?

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if viewModel.config.proxies.isEmpty {
                        emptyProxiesCard
                    } else {
                        ForEach(viewModel.config.proxies) { proxy in
                            ProxyEndpointCard(
                                proxy: proxy,
                                viewModel: viewModel,
                                onEdit: { viewModel.proxySheetMode = .edit(proxy) },
                                onDelete: { deletingProxy = proxy }
                            )
                        }
                    }

                    keychainSecurityNoteStrip
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
        }
        .sheet(item: $viewModel.proxySheetMode) { mode in
            ProxyEditorSheet(mode: mode, viewModel: viewModel)
        }
        .alert(
            L10n.t("确认删除上游代理？", "Delete Upstream Proxy?"),
            isPresented: Binding(
                get: { deletingProxy != nil },
                set: { if !$0 { deletingProxy = nil } }
            ),
            presenting: deletingProxy
        ) { proxy in
            Button(L10n.t("取消", "Cancel"), role: .cancel) { deletingProxy = nil }
            Button(L10n.t("删除代理", "Delete Proxy"), role: .destructive) {
                let targetID = proxy.id
                deletingProxy = nil
                Task { await viewModel.deleteProxy(targetID) }
            }
        } message: { proxy in
            Text(L10n.t(
                "删除「\(proxy.name)」将同时清除其在 Keychain 中的密码，并将引用该代理的应用与域名规则安全回退为「系统默认路径」。",
                "Deleting \"\(proxy.name)\" also clears its Keychain password and safely reverts any referencing app or domain rules to System Default."
            ))
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(SidebarSection.proxies.title)
                        .font(.system(size: 15, weight: .semibold))
                    StatusPill(
                        L10n.t("多代理 · \(viewModel.config.proxies.count) 个上游", "Multi-Proxy · \(viewModel.config.proxies.count)"),
                        tone: .blue,
                        compact: true
                    )
                    if !viewModel.exceededProxyIDs.isEmpty {
                        StatusPill(
                            L10n.t("\(viewModel.exceededProxyIDs.count) 个代理已熔断", "\(viewModel.exceededProxyIDs.count) Quota Blocked"),
                            tone: .red,
                            systemImage: "hand.raised.fill",
                            compact: true
                        )
                    }
                    if viewModel.config.proxies.contains(where: \.isSingBoxTunnel) && viewModel.singBoxBinaryPath == nil {
                        StatusPill(
                            L10n.t("未检测到 sing-box", "sing-box Missing"),
                            tone: .amber,
                            systemImage: "exclamationmark.triangle.fill",
                            compact: true
                        )
                    }
                }
                Text(SidebarSection.proxies.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                viewModel.selectedSection = .settings
            } label: {
                Label(L10n.t("显示设置", "Display Settings"), systemImage: "slider.horizontal.3")
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .help(L10n.t("调整流量展示方式（总流量 / 上下行）与默认限额口径", "Configure traffic display mode (total / up-down) and default quota direction"))

            Button {
                viewModel.proxySheetMode = .add
            } label: {
                Label(L10n.t("添加代理", "Add Proxy"), systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: - Empty State

    private var emptyProxiesCard: some View {
        SectionCard {
            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.accentColor.opacity(0.12))
                    Image(systemName: "globe.badge.chevron.backward")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .frame(width: 52, height: 52)

                Text(L10n.t("尚未配置任何上游代理", "No Upstream Proxies Configured"))
                    .font(.system(size: 14, weight: .semibold))

                Text(L10n.t(
                    "添加 SOCKS5、HTTP CONNECT、托管 SSH、Hysteria 2（UDP 抗高丢包）或 VLESS + REALITY（TCP 防探测）代理后，可按应用或域名精准分流，并支持故障转移与月度限额熔断。",
                    "Add SOCKS5, HTTP CONNECT, managed SSH, Hysteria 2 (UDP), or VLESS + REALITY (TCP) upstreams for per-app/per-domain routing with failover and monthly quota circuit breaking."
                ))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)

                Button {
                    viewModel.proxySheetMode = .add
                } label: {
                    Label(L10n.t("添加第一个代理", "Add First Proxy"), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 34)
            .padding(.horizontal, 20)
        }
    }

    // MARK: - Keychain Note

    private var keychainSecurityNoteStrip: some View {
        HStack(spacing: 10) {
            Image(systemName: "key.shield.fill")
                .font(.system(size: 14))
                .foregroundStyle(Color(nsColor: .systemGreen))
            Text(L10n.t(
                "安全与隐私说明：所有代理密码及 Hysteria 2 / VLESS 密钥均仅存放于 macOS Keychain，绝不写入配置文件或系统扩展；月度流量账本（traffic-ledger.json）仅保存聚合字节数及脱敏应用归因，绝不记录域名、URL 或远端 IP。",
                "Security & Privacy: All proxy passwords and Hysteria 2 / VLESS secrets are stored strictly in macOS Keychain — never in config files or system extension preferences. The traffic ledger (traffic-ledger.json) stores only aggregated byte counts and redacted app attribution, never domains, URLs, or remote IPs."
            ))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
        )
    }
}

// MARK: - Individual Proxy Endpoint Card

private struct ProxyEndpointCard: View {
    let proxy: ProxyEndpoint
    let viewModel: AppViewModel
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var isProbeExpanded = true
    @State private var isAppBreakdownExpanded = false
    @State private var sortAppsByDownload = false
    @State private var confirmResetTraffic = false

    private var trafficSummary: ProxyTrafficPeriodSummary {
        viewModel.trafficSummary(for: proxy)
    }

    private var isQuotaExceeded: Bool {
        viewModel.isProxyQuotaExceeded(proxy)
    }

    private var isQuotaBypassed: Bool {
        viewModel.isProxyQuotaBypassed(proxy)
    }

    private var quotaProgress: (countedBytes: UInt64, limitBytes: UInt64, ratio: Double, tone: StatusTone)? {
        viewModel.trafficQuotaProgress(for: proxy)
    }

    private var billingPeriod: TrafficBillingPeriod {
        TrafficBillingPeriod.current(resetDay: proxy.quotaPolicy?.resetDayOfMonth ?? 1)
    }

    private var sortedAppRecords: [AppTrafficRecord] {
        sortAppsByDownload ? trafficSummary.sortedAppsByDownload : trafficSummary.sortedAppsByTotal
    }

    private var isProbing: Bool {
        viewModel.probingProxyIDs.contains(proxy.id)
    }

    private var probeReport: ProbeReport? {
        viewModel.probeReportsByProxyID[proxy.id]
    }

    private var hasStoredPassword: Bool {
        viewModel.hasStoredPassword(for: proxy)
    }

    private var candidateFallbacks: [ProxyEndpoint] {
        viewModel.config.proxies.filter { $0.id != proxy.id }
    }

    private var referencedAppCount: Int {
        viewModel.config.appRules.filter { rule in
            if case .proxy(let id) = rule.outlet, id == proxy.id { return true }
            return false
        }.count
    }

    private var managedState: SSHTunnelState {
        viewModel.managedTunnelState(for: proxy)
    }

    private var managedStatusBadge: (label: String, tone: StatusTone, icon: String) {
        switch managedState {
        case .connected:
            return (L10n.t("隧道已连接", "Tunnel Connected"), .green, "checkmark.circle.fill")
        case .connecting:
            return (L10n.t("连接中…", "Connecting…"), .amber, "arrow.triangle.2.circlepath")
        case .reconnecting(let attempt, _):
            return (L10n.t("重连中 (#\(attempt))", "Reconnecting (#\(attempt))"), .amber, "arrow.triangle.2.circlepath")
        case .failed:
            return (L10n.t("隧道异常", "Tunnel Failed"), .red, "exclamationmark.triangle.fill")
        case .stopped:
            return (L10n.t("未连接", "Disconnected"), .gray, "pause.circle")
        }
    }

    private var managedErrorMessage: String? {
        switch managedState {
        case .failed(let reason):
            return reason
        case .reconnecting(_, let lastError):
            return lastError
        case .stopped, .connecting, .connected:
            return nil
        }
    }

    private var cardIconName: String {
        if isQuotaExceeded { return "hand.raised.fill" }
        if proxy.isHysteria2 { return "bolt.horizontal.circle.fill" }
        if proxy.isVLESSReality { return "shield.lefthalf.filled" }
        if proxy.isSSHTunnel { return "lock.shield" }
        return proxy.proto == .socks5 ? "network" : "arrow.left.arrow.right.square"
    }

    private var cardIconColor: Color {
        if isQuotaExceeded { return Color(nsColor: .systemRed) }
        if proxy.isHysteria2 { return Color(nsColor: .systemPurple) }
        if proxy.isVLESSReality { return Color(nsColor: .systemTeal) }
        return proxy.isDefault ? Color.accentColor : Color.secondary
    }

    private func candidateTag(for candidate: ProxyEndpoint) -> String {
        if candidate.isHysteria2 { return "Hysteria 2" }
        if candidate.isVLESSReality { return "VLESS" }
        if candidate.isSSHTunnel { return "SSH" }
        return candidate.proto.shortName
    }

    var body: some View {
        SectionCard {
            VStack(spacing: 0) {
                // Top Row: Identity + Badges + Actions
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(
                                isQuotaExceeded
                                    ? Color(nsColor: .systemRed).opacity(0.14)
                                    : (proxy.isHysteria2
                                        ? Color(nsColor: .systemPurple).opacity(0.14)
                                        : (proxy.isVLESSReality
                                            ? Color(nsColor: .systemTeal).opacity(0.14)
                                            : (proxy.isDefault ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.1))))
                            )
                        Image(systemName: cardIconName)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(cardIconColor)
                    }
                    .frame(width: 36, height: 36)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(proxy.name)
                                .font(.system(size: 13.5, weight: .semibold))
                                .lineLimit(1)

                            if isQuotaExceeded {
                                StatusPill(L10n.t("超额已熔断", "Quota Blocked"), tone: .red, systemImage: "hand.raised.fill", compact: true)
                            } else if isQuotaBypassed {
                                StatusPill(L10n.t("本期临时放行中", "Period Bypassed"), tone: .amber, systemImage: "bolt.shield.fill", compact: true)
                            }

                            if proxy.isDefault {
                                StatusPill(L10n.t("默认出口", "Default"), tone: .green, systemImage: "star.fill", compact: true)
                            }

                            if proxy.isHysteria2 {
                                StatusPill("Hysteria 2 · UDP", tone: .purple, systemImage: "bolt.fill", compact: true)
                                StatusPill(
                                    managedStatusBadge.label,
                                    tone: managedStatusBadge.tone,
                                    systemImage: managedStatusBadge.icon,
                                    compact: true
                                )
                                if viewModel.hasStoredManagedSecrets(for: proxy) {
                                    StatusPill(L10n.t("Keychain 密钥", "Keychain Secret"), tone: .green, systemImage: "key.fill", compact: true)
                                }
                            } else if proxy.isVLESSReality {
                                StatusPill("VLESS + REALITY", tone: .blue, systemImage: "shield.lefthalf.filled", compact: true)
                                StatusPill(
                                    managedStatusBadge.label,
                                    tone: managedStatusBadge.tone,
                                    systemImage: managedStatusBadge.icon,
                                    compact: true
                                )
                                if viewModel.hasStoredManagedSecrets(for: proxy) {
                                    StatusPill(L10n.t("Keychain 密钥", "Keychain Secret"), tone: .green, systemImage: "key.fill", compact: true)
                                }
                            } else if proxy.isSSHTunnel {
                                StatusPill(L10n.t("SSH 隧道", "SSH Tunnel"), tone: .blue, systemImage: "terminal", compact: true)
                                StatusPill(
                                    managedStatusBadge.label,
                                    tone: managedStatusBadge.tone,
                                    systemImage: managedStatusBadge.icon,
                                    compact: true
                                )
                            } else {
                                StatusPill(proxy.proto.displayName, tone: proxy.proto == .socks5 ? .blue : .purple, compact: true)

                                if proxy.isLoopbackHost {
                                    StatusPill(L10n.t("本机回环", "Loopback"), tone: .gray, compact: true)
                                } else {
                                    StatusPill(L10n.t("远端/内网", "Remote / LAN"), tone: .gray, compact: true)
                                }

                                if hasStoredPassword || proxy.requiresAuth {
                                    StatusPill(L10n.t("Keychain 认证", "Keychain Auth"), tone: .green, systemImage: "key.fill", compact: true)
                                }
                            }
                        }

                        HStack(spacing: 10) {
                            if let target = proxy.managedDisplayTarget {
                                Text(verbatim: "127.0.0.1:\(proxy.port) → \(target)")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(verbatim: "\(proxy.host):\(proxy.port)")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }

                            if let hy2 = proxy.hysteria2 {
                                Text(verbatim: "↑\(hy2.upMbps) / ↓\(hy2.downMbps) Mbps")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            } else if let vless = proxy.vlessReality, !vless.sni.isEmpty {
                                Text(verbatim: "SNI \(vless.sni)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }

                            if let username = proxy.username, !username.isEmpty {
                                Text(L10n.t("用户：\(username)", "User: \(username)"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }

                            if referencedAppCount > 0 {
                                Text(L10n.t("\(referencedAppCount) 个应用正在使用", "Used by \(referencedAppCount) app(s)"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 7) {
                        if proxy.isManagedTunnel {
                            if managedState.isActive {
                                Button {
                                    Task { await viewModel.disconnectManagedTunnel(proxy) }
                                } label: {
                                    Label(L10n.t("断开", "Disconnect"), systemImage: "stop.circle")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button {
                                    Task { await viewModel.restartManagedTunnel(proxy) }
                                } label: {
                                    Image(systemName: "arrow.clockwise")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help(L10n.t("重新连接托管隧道", "Reconnect managed tunnel"))
                            } else {
                                Button {
                                    Task { await viewModel.connectManagedTunnel(proxy) }
                                } label: {
                                    Label(L10n.t("连接", "Connect"), systemImage: "play.circle")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        Button {
                            Task {
                                await viewModel.probeProxy(proxy)
                                isProbeExpanded = true
                            }
                        } label: {
                            if isProbing {
                                HStack(spacing: 5) {
                                    ProgressView()
                                        .controlSize(.mini)
                                    Text(L10n.t("探测中…", "Probing…"))
                                }
                            } else {
                                Label(L10n.t("测试连通性", "Test"), systemImage: "stethoscope")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isProbing)

                        if !proxy.isDefault {
                            Button(L10n.t("设为默认", "Set Default")) {
                                Task { await viewModel.setDefaultProxy(proxy.id) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Button(L10n.t("编辑", "Edit"), action: onEdit)
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                        Button(role: .destructive, action: onDelete) {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(L10n.t("删除代理「\(proxy.name)」", "Delete proxy \"\(proxy.name)\""))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                if isQuotaExceeded {
                    Divider()
                    quotaExceededBanner
                } else if isQuotaBypassed, proxy.quotaPolicy?.isEnabled == true {
                    Divider()
                    quotaBypassedBanner
                }

                if proxy.isManagedTunnel, let errorMsg = managedErrorMessage, !errorMsg.isEmpty {
                    Divider()
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(managedState.isActive ? Color(nsColor: .systemOrange) : Color(nsColor: .systemRed))
                        Text(errorMsg)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background((managedState.isActive ? Color(nsColor: .systemOrange) : Color(nsColor: .systemRed)).opacity(0.08))
                }

                Divider()

                // Monthly Traffic Accounting & Per-App Breakdown
                monthlyTrafficSection

                Divider()

                // Middle Row: Failover Selector
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.swap")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Text(L10n.t("备用代理（Failover）", "Failover Proxy"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)

                    Picker(
                        "",
                        selection: Binding<ProxyID?>(
                            get: {
                                if let fb = proxy.fallbackProxyID,
                                   candidateFallbacks.contains(where: { $0.id == fb }) {
                                    return fb
                                }
                                return nil
                            },
                            set: { newFallback in
                                Task { await viewModel.setFallbackProxy(for: proxy.id, fallbackID: newFallback) }
                            }
                        )
                    ) {
                        Text(L10n.t("无备用代理（故障即报错）", "None (fail closed)")).tag(ProxyID?.none)
                        ForEach(candidateFallbacks) { candidate in
                            Text(verbatim: "\(candidate.name) (\(candidateTag(for: candidate)) · \(candidate.host):\(candidate.port))")
                                .tag(Optional(candidate.id))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 280)
                    .disabled(candidateFallbacks.isEmpty)

                    Spacer()

                    Text(L10n.t("仅在建连/握手失败时尝试一次（流量熔断不触发备用）", "Tried once on connect/handshake failure (never on quota block)"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.45))

                // Bottom Section: 4-Stage Probe Result (when available)
                if let report = probeReport {
                    Divider()

                    VStack(spacing: 0) {
                        HStack(spacing: 8) {
                            Button {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    isProbeExpanded.toggle()
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isProbeExpanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                    Text(L10n.t("4 阶段连通性探测结果", "4-Stage Connectivity Probe"))
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            StatusPill(
                                L10n.t("执行方：\(report.executor.displayLabel)", "Executor: \(report.executor.displayLabel)"),
                                tone: report.executor == .systemExtension ? .green : .blue,
                                systemImage: report.executor == .systemExtension ? "puzzlepiece.extension" : "macwindow",
                                compact: true
                            )
                            Text(FormatHelpers.timestampString(report.timestamp))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color(nsColor: .windowBackgroundColor).opacity(0.3))

                        if isProbeExpanded {
                            Divider()
                            probeStageRow(index: 1, stage: report.tcpConnect)
                            Divider().padding(.leading, 40)
                            probeStageRow(index: 2, stage: report.tcpTunnel)
                            Divider().padding(.leading, 40)
                            probeStageRow(index: 3, stage: report.udpAssociate)
                            Divider().padding(.leading, 40)
                            probeStageRow(index: 4, stage: report.udpEcho)
                        }
                    }
                }
            }
        }
        .alert(
            L10n.t("重置「\(proxy.name)」本周期流量？", "Reset Period Traffic for \"\(proxy.name)\"?"),
            isPresented: $confirmResetTraffic
        ) {
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
            Button(L10n.t("确认重置", "Reset Counters"), role: .destructive) {
                Task { await viewModel.resetProxyTraffic(for: proxy.id) }
            }
        } message: {
            Text(L10n.t(
                "将清零该代理当前计费周期（\(billingPeriod.periodKey)）的累计流量与应用明细。若该代理正处于超额熔断状态，重置后将立即解除熔断并恢复连接。",
                "This zeroes the current billing period (\(billingPeriod.periodKey)) counters and per-app breakdown for this proxy. If currently quota-blocked, connectivity will resume immediately."
            ))
        }
    }

    // MARK: - Quota Banners

    private var quotaExceededBanner: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(nsColor: .systemRed))

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("已达到本月流量限额，代理已硬熔断", "Monthly Traffic Limit Reached — Proxy Blocked"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .systemRed))
                Text(
                    proxy.isManagedTunnel && proxy.quotaPolicy?.exceededAction == .blockAndStopSSH
                        ? L10n.t("严格 Fail-Closed：不会触发备用代理，也不会回退直连；托管隧道已自动断开。", "Strict Fail-Closed: no failover and no direct fallback. The managed tunnel has been stopped automatically.")
                        : L10n.t("严格 Fail-Closed：所有流向此代理的连接均被拒绝，不会触发备用代理，也不会回退直连。", "Strict Fail-Closed: all connections to this proxy are rejected without failover or direct fallback.")
                )
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Button(L10n.t("调高限额…", "Raise Limit…"), action: onEdit)
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                Button(L10n.t("重置计数", "Reset")) {
                    confirmResetTraffic = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(L10n.t("本期临时放行", "Bypass Period")) {
                    Task { await viewModel.setProxyQuotaBypassed(true, for: proxy.id) }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(nsColor: .systemOrange))
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(nsColor: .systemRed).opacity(0.08))
    }

    private var quotaBypassedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "bolt.shield.fill")
                .font(.system(size: 13))
                .foregroundStyle(Color(nsColor: .systemOrange))

            Text(L10n.t(
                "已开启「本期临时放行」：当前周期（\(billingPeriod.periodKey)）内不再触发限额熔断，下个计费周期自动恢复保护。",
                "Period bypass active: quota blocking is suspended for \(billingPeriod.periodKey) and will re-engage automatically next billing cycle."
            ))
            .font(.system(size: 11))
            .foregroundStyle(.secondary)

            Spacer()

            Button(L10n.t("恢复限额保护", "Restore Limit")) {
                Task { await viewModel.setProxyQuotaBypassed(false, for: proxy.id) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(nsColor: .systemOrange).opacity(0.08))
    }

    // MARK: - Monthly Traffic Section

    private var monthlyTrafficSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Top bar: label + period + quota direction + actions
            HStack(spacing: 8) {
                Image(systemName: "chart.bar.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                Text(L10n.t("本月流量", "Monthly Traffic"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                StatusPill(
                    L10n.t("周期 \(billingPeriod.periodKey)", "Period \(billingPeriod.periodKey)"),
                    tone: .gray,
                    compact: true
                )

                if let policy = proxy.quotaPolicy, policy.isEnabled {
                    StatusPill(
                        policy.direction.shortBadgeLabel,
                        tone: isQuotaExceeded ? .red : .blue,
                        compact: true
                    )
                    Text(L10n.t("每月 \(policy.resetDayOfMonth) 日重置", "Resets day \(policy.resetDayOfMonth)"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                if trafficSummary.totalBytes > 0 {
                    Button {
                        confirmResetTraffic = true
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help(L10n.t("重置该代理当前计费周期的流量计数", "Reset current period traffic counters for this proxy"))
                }

                if viewModel.showAppBreakdownInProxyCards {
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            isAppBreakdownExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(L10n.t("应用明细 (\(trafficSummary.apps.count))", "Apps (\(trafficSummary.apps.count))"))
                                .font(.system(size: 11, weight: .medium))
                            Image(systemName: isAppBreakdownExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            // Metrics row respecting viewModel.trafficDisplayMode
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                trafficMetricsView(
                    bytesUp: trafficSummary.bytesUp,
                    bytesDown: trafficSummary.bytesDown,
                    prominent: true
                )

                Spacer()

                if let progress = quotaProgress {
                    let percent = Int((progress.ratio * 100).rounded())
                    HStack(spacing: 6) {
                        Text(verbatim: "\(FormatHelpers.decimalByteString(progress.countedBytes)) / \(FormatHelpers.decimalByteString(progress.limitBytes))")
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text("\(percent)%")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(progress.tone.foregroundColor)
                    }
                } else {
                    HStack(spacing: 8) {
                        Text(L10n.t("\(trafficSummary.flowCount) 条流", "\(trafficSummary.flowCount) flows"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                        Button(L10n.t("设置月度限额", "Set Quota"), action: onEdit)
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                    }
                }
            }

            // Quota Progress Bar
            if let progress = quotaProgress {
                GeometryReader { geo in
                    let clamped = min(max(progress.ratio, 0), 1)
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color(nsColor: .separatorColor).opacity(0.35))
                        Capsule()
                            .fill(progress.tone.foregroundColor)
                            .frame(width: max(clamped > 0 ? 4 : 0, geo.size.width * clamped))
                    }
                }
                .frame(height: 6)
            }

            // Expandable Per-App Traffic Breakdown
            if viewModel.showAppBreakdownInProxyCards && isAppBreakdownExpanded {
                Divider()
                    .padding(.top, 2)
                appTrafficBreakdownSection
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.24))
    }

    @ViewBuilder
    private func trafficMetricsView(bytesUp: UInt64, bytesDown: UInt64, prominent: Bool) -> some View {
        let total = bytesUp &+ bytesDown
        let primaryFont: Font = prominent
            ? .system(size: 13, weight: .semibold, design: .monospaced)
            : .system(size: 11.5, weight: .semibold, design: .monospaced)
        let secondaryFont: Font = prominent
            ? .system(size: 11.5, design: .monospaced)
            : .system(size: 10.5, design: .monospaced)

        switch viewModel.trafficDisplayMode {
        case .both:
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                HStack(spacing: 4) {
                    if prominent {
                        Text(L10n.t("总计", "Total"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Text(FormatHelpers.decimalByteString(total))
                        .font(primaryFont)
                }
                Text(verbatim: "↑ \(FormatHelpers.decimalByteString(bytesUp))  ↓ \(FormatHelpers.decimalByteString(bytesDown))")
                    .font(secondaryFont)
                    .foregroundStyle(.secondary)
            }
        case .totalOnly:
            HStack(spacing: 4) {
                if prominent {
                    Text(L10n.t("总计", "Total"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Text(FormatHelpers.decimalByteString(total))
                    .font(primaryFont)
            }
        case .splitOnly:
            HStack(spacing: 10) {
                Text(verbatim: "↑ \(FormatHelpers.decimalByteString(bytesUp))")
                    .font(primaryFont)
                Text(verbatim: "↓ \(FormatHelpers.decimalByteString(bytesDown))")
                    .font(primaryFont)
            }
        }
    }

    private var appTrafficBreakdownSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.t("本周期各应用流量明细", "Per-App Traffic Breakdown"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Picker("", selection: $sortAppsByDownload) {
                    Text(L10n.t("按总流量 ↓", "By Total ↓")).tag(false)
                    Text(L10n.t("按下行 ↓", "By Download ↓")).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 170)
            }

            if sortedAppRecords.isEmpty {
                Text(L10n.t("当前计费周期暂无经过该代理的应用流量记录。", "No app traffic has been recorded through this proxy in the current billing period."))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 6)
            } else {
                let denominator: Double = {
                    let raw = sortAppsByDownload ? trafficSummary.bytesDown : trafficSummary.totalBytes
                    return raw > 0 ? Double(raw) : 1.0
                }()

                VStack(spacing: 6) {
                    ForEach(sortedAppRecords) { app in
                        let numerator = Double(sortAppsByDownload ? app.bytesDown : app.totalBytes)
                        let share = min(max(numerator / denominator, 0), 1)
                        let sharePct = Int((share * 100).rounded())

                        HStack(spacing: 10) {
                            AppIconView(filePath: app.bundlePath ?? app.processPath, fallbackLabel: app.displayName, size: 22)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(app.displayName)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)
                                if let rawPath = app.bundlePath ?? app.processPath, !rawPath.isEmpty {
                                    Text(FormatHelpers.redactPath(rawPath))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            .frame(minWidth: 130, alignment: .leading)

                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color(nsColor: .separatorColor).opacity(0.28))
                                    Capsule()
                                        .fill(Color.accentColor.opacity(0.75))
                                        .frame(width: max(share > 0 ? 3 : 0, geo.size.width * share))
                                }
                            }
                            .frame(width: 72, height: 5)

                            Text("\(sharePct)%")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .trailing)

                            Spacer(minLength: 4)

                            trafficMetricsView(
                                bytesUp: app.bytesUp,
                                bytesDown: app.bytesDown,
                                prominent: false
                            )

                            Text(L10n.t("\(app.flowCount) 流", "\(app.flowCount)f"))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .frame(width: 44, alignment: .trailing)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    private func probeStageRow(index: Int, stage: ProbeStageResult) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: stage.status.systemImage)
                .font(.system(size: 14))
                .foregroundStyle(stage.status.statusTone.foregroundColor)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("\(index). \(stage.name)")
                        .font(.system(size: 12, weight: .semibold))
                    StatusPill(stage.status.displayLabel, tone: stage.status.statusTone, compact: true)
                }
                Text(stage.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let ms = stage.latencyMs {
                Text("\(ms) ms")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

// MARK: - Add / Edit Proxy Sheet

private struct ProxyEditorSheet: View {
    private enum EditorMode: String, CaseIterable, Hashable {
        case socks5
        case httpConnect
        case sshTunnel
        case hysteria2
        case vlessReality

        var isManagedTunnel: Bool {
            self == .sshTunnel || self == .hysteria2 || self == .vlessReality
        }
    }

    private enum QuotaUnit: String, CaseIterable, Hashable {
        case mb = "MB"
        case gb = "GB"

        var multiplier: Double {
            switch self {
            case .mb: return 1_000_000
            case .gb: return 1_000_000_000
            }
        }
    }

    let mode: ProxyFormSheetMode
    @Bindable var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var editorMode: EditorMode = .socks5
    @State private var host: String = "127.0.0.1"
    @State private var portText: String = "1080"
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var hasStoredPassword: Bool = false
    @State private var clearStoredPassword: Bool = false
    @State private var makeDefault: Bool = false
    @State private var allowPlaintextRemoteAuth: Bool = false
    @State private var fallbackProxyID: ProxyID?

    // Managed SSH tunnel fields
    @State private var sshRemoteHost: String = ""
    @State private var sshRemotePortText: String = "22"
    @State private var sshUsername: String = NSUserName()
    @State private var sshIdentityFilePath: String = ""
    @State private var sshKeepaliveText: String = "20"

    // Managed Hysteria 2 fields
    @State private var hy2ServerHost: String = ""
    @State private var hy2ServerPortText: String = "443"
    @State private var hy2Password: String = ""
    @State private var hy2SNI: String = ""
    @State private var hy2InsecureSkipVerify: Bool = false
    @State private var hy2UpMbpsText: String = "50"
    @State private var hy2DownMbpsText: String = "200"

    // Managed VLESS + REALITY fields
    @State private var vlessServerHost: String = ""
    @State private var vlessServerPortText: String = "443"
    @State private var vlessUUID: String = ""
    @State private var vlessSNI: String = "www.microsoft.com"
    @State private var vlessPublicKey: String = ""
    @State private var vlessShortID: String = ""
    @State private var vlessFingerprint: String = "chrome"
    @State private var vlessFlow: String = "xtls-rprx-vision"
    @State private var hasStoredManagedSecrets: Bool = false

    // Monthly traffic quota fields
    @State private var quotaEnabled: Bool = false
    @State private var quotaAmountText: String = "4.5"
    @State private var quotaUnit: QuotaUnit = .gb
    @State private var initialQuotaBytes: UInt64?
    @State private var initialQuotaText: String = ""
    @State private var initialQuotaUnit: QuotaUnit = .gb
    @State private var quotaDirection: TrafficQuotaDirection = .total
    @State private var quotaResetDay: Int = 1
    @State private var quotaExceededAction: QuotaExceededAction = .blockAndStopSSH

    private var editingProxy: ProxyEndpoint? {
        if case .edit(let proxy) = mode { return proxy }
        return nil
    }

    private var resolvedProto: ProxyProtocol {
        editorMode == .httpConnect ? .httpConnect : .socks5
    }

    private var parsedPort: UInt16? {
        let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = UInt16(trimmed), value > 0 else { return nil }
        return value
    }

    private var parsedSSHRemotePort: UInt16? {
        let trimmed = sshRemotePortText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = UInt16(trimmed), value > 0 else { return nil }
        return value
    }

    private var parsedHy2Port: UInt16? {
        let trimmed = hy2ServerPortText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = UInt16(trimmed), value > 0 else { return nil }
        return value
    }

    private var parsedVlessPort: UInt16? {
        let trimmed = vlessServerPortText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = UInt16(trimmed), value > 0 else { return nil }
        return value
    }

    private var parsedHy2UpMbps: Int {
        max(1, Int(hy2UpMbpsText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 50)
    }

    private var parsedHy2DownMbps: Int {
        max(1, Int(hy2DownMbpsText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 200)
    }

    private var parsedKeepalive: UInt16 {
        let trimmed = sshKeepaliveText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = UInt16(trimmed), value >= 5 {
            return value
        }
        return 20
    }

    private var parsedQuotaLimitBytes: UInt64? {
        let trimmed = quotaAmountText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed), value.isFinite, value > 0 else { return nil }
        let bytes = (value * quotaUnit.multiplier).rounded()
        guard bytes >= 1000, bytes <= Double(UInt64.max / 2) else { return nil }
        return UInt64(bytes)
    }

    private var builtQuotaPolicy: ProxyQuotaPolicy? {
        if quotaEnabled {
            let exactPreservedBytes: UInt64? = (initialQuotaBytes != nil && quotaAmountText == initialQuotaText && quotaUnit == initialQuotaUnit)
                ? initialQuotaBytes
                : nil
            guard let limitBytes = exactPreservedBytes ?? parsedQuotaLimitBytes else { return nil }
            return ProxyQuotaPolicy(
                isEnabled: true,
                monthlyLimitBytes: limitBytes,
                direction: quotaDirection,
                resetDayOfMonth: quotaResetDay,
                warningThresholds: editingProxy?.quotaPolicy?.warningThresholds ?? [80, 95],
                exceededAction: quotaExceededAction
            )
        }
        if var existing = editingProxy?.quotaPolicy {
            existing.isEnabled = false
            return existing
        }
        return nil
    }

    private var draftIsLoopback: Bool {
        if editorMode.isManagedTunnel { return true }
        return ProxyEndpoint(name: "", proto: resolvedProto, host: host, port: parsedPort ?? 1080).isLoopbackHost
    }

    private var isNonLoopbackWithAuth: Bool {
        guard !editorMode.isManagedTunnel else { return false }
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else { return false }
        let hasAuth = !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !password.isEmpty
            || (hasStoredPassword && !clearStoredPassword)
        return !draftIsLoopback && hasAuth
    }

    private var needsPlaintextAuthConfirmation: Bool {
        isNonLoopbackWithAuth && !allowPlaintextRemoteAuth
    }

    private var canReuseHy2Secret: Bool {
        guard hasStoredManagedSecrets, let existing = editingProxy?.hysteria2 else { return false }
        let hostMatches = hy2ServerHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            == existing.serverHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return hostMatches && parsedHy2Port == existing.serverPort
    }

    private var canReuseVlessSecrets: Bool {
        guard hasStoredManagedSecrets, let existing = editingProxy?.vlessReality else { return false }
        let hostMatches = vlessServerHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            == existing.serverHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return hostMatches && parsedVlessPort == existing.serverPort
    }

    private var canSave: Bool {
        guard !viewModel.isSavingProxy, parsedPort != nil else { return false }
        if quotaEnabled && parsedQuotaLimitBytes == nil {
            return false
        }
        switch editorMode {
        case .sshTunnel:
            return !sshRemoteHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && parsedSSHRemotePort != nil
                && !sshUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .hysteria2:
            return !hy2ServerHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && parsedHy2Port != nil
                && (!hy2Password.isEmpty || canReuseHy2Secret)
        case .vlessReality:
            return !vlessServerHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && parsedVlessPort != nil
                && (!vlessUUID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || canReuseVlessSecrets)
                && !vlessSNI.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && (!vlessPublicKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || canReuseVlessSecrets)
        case .socks5, .httpConnect:
            return !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !needsPlaintextAuthConfirmation
        }
    }

    private var fallbackCandidates: [ProxyEndpoint] {
        viewModel.config.proxies.filter { $0.id != editingProxy?.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(editingProxy == nil ? L10n.t("添加上游代理", "Add Upstream Proxy") : L10n.t("编辑上游代理", "Edit Upstream Proxy"))
                        .font(.system(size: 14.5, weight: .semibold))
                    Text(L10n.t(
                        "支持 SOCKS5、HTTP CONNECT、托管 SSH、Hysteria 2（UDP）与 VLESS + REALITY（TCP）",
                        "Supports SOCKS5, HTTP CONNECT, managed SSH, Hysteria 2 (UDP), and VLESS + REALITY (TCP)"
                    ))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                        GridRow {
                            fieldLabel(L10n.t("显示名称", "Name"))
                            TextField(
                                editorMode == .hysteria2
                                    ? L10n.t("例如：GCP 美西 Hysteria 2", "e.g. GCP US-West Hysteria 2")
                                    : (editorMode == .vlessReality
                                        ? L10n.t("例如：GCP 美西 VLESS-REALITY", "e.g. GCP US-West VLESS-REALITY")
                                        : (editorMode == .sshTunnel
                                            ? L10n.t("例如：GCP 美西 SSH", "e.g. GCP US-West SSH")
                                            : L10n.t("例如：本地 SOCKS5 / 公司内网 HTTP", "e.g. Local SOCKS5 / Corporate HTTP"))),
                                text: $name
                            )
                            .textFieldStyle(.roundedBorder)
                        }

                        GridRow {
                            fieldLabel(L10n.t("代理协议", "Protocol"))
                            VStack(alignment: .leading, spacing: 6) {
                                Picker("", selection: $editorMode) {
                                    Text("SOCKS5").tag(EditorMode.socks5)
                                    Text("HTTP").tag(EditorMode.httpConnect)
                                    Text("SSH").tag(EditorMode.sshTunnel)
                                    Text("Hysteria 2").tag(EditorMode.hysteria2)
                                    Text("VLESS").tag(EditorMode.vlessReality)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()

                                HStack(spacing: 6) {
                                    switch editorMode {
                                    case .socks5:
                                        StatusPill(L10n.t("TCP + UDP", "TCP + UDP"), tone: .blue, compact: true)
                                    case .httpConnect:
                                        StatusPill(L10n.t("仅 TCP", "TCP Only"), tone: .gray, compact: true)
                                    case .sshTunnel:
                                        StatusPill(L10n.t("托管 SSH · 仅 TCP", "Managed SSH · TCP Only"), tone: .green, compact: true)
                                    case .hysteria2:
                                        StatusPill(L10n.t("QUIC / UDP · 抗高丢包", "QUIC / UDP · High-Loss Boost"), tone: .purple, compact: true)
                                        StatusPill(L10n.t("本地 SOCKS5 (TCP+UDP)", "Local SOCKS5 (TCP+UDP)"), tone: .gray, compact: true)
                                    case .vlessReality:
                                        StatusPill(L10n.t("TLS 1.3 REALITY · 极致防探测", "TLS 1.3 REALITY · Stealth"), tone: .blue, compact: true)
                                        StatusPill(L10n.t("本地 SOCKS5 (TCP+UDP)", "Local SOCKS5 (TCP+UDP)"), tone: .gray, compact: true)
                                    }
                                }
                            }
                        }

                        if editorMode == .sshTunnel {
                            GridRow {
                                fieldLabel(L10n.t("SSH 主机", "SSH Host"))
                                HStack(spacing: 8) {
                                    TextField(L10n.t("例如：203.0.113.10 或 vps.example.com", "e.g. 203.0.113.10 or vps.example.com"), text: $sshRemoteHost)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12.5, design: .monospaced))

                                    Text(":")
                                        .foregroundStyle(.secondary)

                                    TextField("22", text: $sshRemotePortText)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12.5, design: .monospaced))
                                        .frame(width: 68)
                                }
                            }

                            if parsedSSHRemotePort == nil {
                                GridRow {
                                    Color.clear.frame(width: 96, height: 1)
                                    Text(L10n.t("SSH 端口必须为 1–65535 之间的整数", "SSH port must be an integer between 1 and 65535"))
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color(nsColor: .systemRed))
                                }
                            }

                            GridRow {
                                fieldLabel(L10n.t("SSH 用户名", "SSH User"))
                                TextField(L10n.t("例如：ubuntu / root / 你的用户名", "e.g. ubuntu / root / username"), text: $sshUsername)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12.5, design: .monospaced))
                            }

                            GridRow {
                                fieldLabel(L10n.t("私钥路径", "Private Key"))
                                HStack(spacing: 8) {
                                    TextField(L10n.t("例如：~/.ssh/id_ed25519（留空用默认密钥）", "e.g. ~/.ssh/id_ed25519 (blank uses default SSH keys)"), text: $sshIdentityFilePath)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12, design: .monospaced))

                                    Button(L10n.t("选择…", "Browse…")) {
                                        browseSSHPrivateKey()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }

                            GridRow {
                                fieldLabel(L10n.t("本地端口", "Local Port"))
                                HStack(spacing: 8) {
                                    Text("127.0.0.1 :")
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    TextField("1080", text: $portText)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12.5, design: .monospaced))
                                        .frame(width: 82)
                                    Text(L10n.t("心跳间隔(秒)", "Keepalive(s)"))
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                    TextField("20", text: $sshKeepaliveText)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12, design: .monospaced))
                                        .frame(width: 56)
                                }
                            }
                        } else if editorMode == .hysteria2 {
                            GridRow {
                                fieldLabel(L10n.t("服务器地址", "Server"))
                                HStack(spacing: 8) {
                                    TextField(L10n.t("例如：203.0.113.10 或 hy2.example.com", "e.g. 203.0.113.10 or hy2.example.com"), text: $hy2ServerHost)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12.5, design: .monospaced))
                                    Text(":")
                                        .foregroundStyle(.secondary)
                                    TextField("443", text: $hy2ServerPortText)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12.5, design: .monospaced))
                                        .frame(width: 68)
                                }
                            }

                            if parsedHy2Port == nil {
                                GridRow {
                                    Color.clear.frame(width: 96, height: 1)
                                    Text(L10n.t("服务器端口必须为 1–65535 之间的整数", "Server port must be an integer between 1 and 65535"))
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color(nsColor: .systemRed))
                                }
                            }

                            GridRow {
                                fieldLabel(L10n.t("认证密码", "Password"))
                                VStack(alignment: .leading, spacing: 3) {
                                    SecureField(
                                        canReuseHy2Secret
                                            ? L10n.t("已保存在 Keychain（留空保持不变）", "Saved in Keychain (leave blank to keep)")
                                            : L10n.t("必填，将安全保存至 macOS Keychain", "Required, stored securely in macOS Keychain"),
                                        text: $hy2Password
                                    )
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12.5, design: .monospaced))
                                    if hasStoredManagedSecrets && editingProxy?.isHysteria2 == true && !canReuseHy2Secret {
                                        Text(L10n.t("已更改服务器地址或端口，需重新输入认证密码（禁止跨节点复用旧密钥）", "Server host or port changed — re-enter password (old Keychain secret will not be reused)"))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(Color(nsColor: .systemOrange))
                                    }
                                }
                            }

                            GridRow {
                                fieldLabel("TLS SNI")
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 10) {
                                        TextField(L10n.t("默认同服务器主机名（可选）", "Defaults to server host (optional)"), text: $hy2SNI)
                                            .textFieldStyle(.roundedBorder)
                                            .font(.system(size: 12, design: .monospaced))
                                        Toggle(L10n.t("跳过 TLS 校验（不安全）", "Skip TLS Verify (Insecure)"), isOn: $hy2InsecureSkipVerify)
                                            .toggleStyle(.checkbox)
                                            .font(.system(size: 11.5))
                                    }
                                    if hy2InsecureSkipVerify {
                                        Text(L10n.t(
                                            "警告：已关闭服务器证书校验，将接受任意证书，仅在自建自签证书节点时启用。",
                                            "Warning: Disables TLS certificate verification and accepts any certificate. Enable only for self-signed servers."
                                        ))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(Color(nsColor: .systemOrange))
                                    }
                                }
                            }

                            GridRow {
                                fieldLabel(L10n.t("带宽目标", "Bandwidth"))
                                HStack(spacing: 8) {
                                    Text(L10n.t("上行", "Up"))
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                    TextField("50", text: $hy2UpMbpsText)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12, design: .monospaced))
                                        .frame(width: 58)
                                    Text("Mbps")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.tertiary)
                                    Text(L10n.t("下行", "Down"))
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                    TextField("200", text: $hy2DownMbpsText)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12, design: .monospaced))
                                        .frame(width: 58)
                                    Text("Mbps")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.tertiary)
                                }
                            }

                            GridRow {
                                fieldLabel(L10n.t("本地端口", "Local Port"))
                                HStack(spacing: 8) {
                                    Text("127.0.0.1 :")
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    TextField("1081", text: $portText)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12.5, design: .monospaced))
                                        .frame(width: 82)
                                    Text(L10n.t("sing-box 托管本地 SOCKS5", "Managed local SOCKS5 via sing-box"))
                                        .font(.system(size: 11))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        } else if editorMode == .vlessReality {
                            GridRow {
                                fieldLabel(L10n.t("服务器地址", "Server"))
                                HStack(spacing: 8) {
                                    TextField(L10n.t("例如：203.0.113.10 或 vps.example.com", "e.g. 203.0.113.10 or vps.example.com"), text: $vlessServerHost)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12.5, design: .monospaced))
                                    Text(":")
                                        .foregroundStyle(.secondary)
                                    TextField("443", text: $vlessServerPortText)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12.5, design: .monospaced))
                                        .frame(width: 68)
                                }
                            }

                            if parsedVlessPort == nil {
                                GridRow {
                                    Color.clear.frame(width: 96, height: 1)
                                    Text(L10n.t("服务器端口必须为 1–65535 之间的整数", "Server port must be an integer between 1 and 65535"))
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color(nsColor: .systemRed))
                                }
                            }

                            GridRow {
                                fieldLabel("UUID")
                                VStack(alignment: .leading, spacing: 3) {
                                    SecureField(
                                        canReuseVlessSecrets
                                            ? L10n.t("已保存在 Keychain（留空保持不变）", "Saved in Keychain (leave blank to keep)")
                                            : "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx",
                                        text: $vlessUUID
                                    )
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12, design: .monospaced))
                                    if hasStoredManagedSecrets && editingProxy?.isVLESSReality == true && !canReuseVlessSecrets {
                                        Text(L10n.t("已更改服务器地址或端口，需重新输入 UUID 与公钥（禁止跨节点复用旧密钥）", "Server host or port changed — re-enter UUID & public key (old Keychain secrets will not be reused)"))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(Color(nsColor: .systemOrange))
                                    }
                                }
                            }

                            GridRow {
                                fieldLabel("REALITY SNI")
                                TextField("www.microsoft.com", text: $vlessSNI)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12, design: .monospaced))
                            }

                            GridRow {
                                fieldLabel("Public Key")
                                SecureField(
                                    canReuseVlessSecrets
                                        ? L10n.t("已保存在 Keychain（留空保持不变）", "Saved in Keychain (leave blank to keep)")
                                        : L10n.t("必填，服务端 REALITY 公钥（存 Keychain）", "Required server REALITY public key (Keychain)"),
                                    text: $vlessPublicKey
                                )
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12, design: .monospaced))
                            }

                            GridRow {
                                fieldLabel("Short ID")
                                HStack(spacing: 8) {
                                    TextField(
                                        canReuseVlessSecrets
                                            ? L10n.t("留空保持 Keychain 原值", "Leave blank to keep Keychain value")
                                            : L10n.t("例如：a1b2c3d4（可选）", "e.g. a1b2c3d4 (optional)"),
                                        text: $vlessShortID
                                    )
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12, design: .monospaced))

                                    Text("uTLS")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)

                                    Picker("", selection: $vlessFingerprint) {
                                        Text("chrome").tag("chrome")
                                        Text("safari").tag("safari")
                                        Text("firefox").tag("firefox")
                                        Text("ios").tag("ios")
                                        Text("random").tag("random")
                                    }
                                    .labelsHidden()
                                    .frame(width: 90)
                                }
                            }

                            GridRow {
                                fieldLabel(L10n.t("本地端口", "Local Port"))
                                HStack(spacing: 8) {
                                    Text("127.0.0.1 :")
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    TextField("1082", text: $portText)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12.5, design: .monospaced))
                                        .frame(width: 82)
                                    Text("Flow")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                    TextField("xtls-rprx-vision", text: $vlessFlow)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 11.5, design: .monospaced))
                                }
                            }
                        } else {
                            GridRow {
                                fieldLabel(L10n.t("主机与端口", "Host & Port"))
                                HStack(spacing: 8) {
                                    TextField(L10n.t("127.0.0.1 或 proxy.example.net", "127.0.0.1 or proxy.example.net"), text: $host)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12.5, design: .monospaced))

                                    Text(":")
                                        .foregroundStyle(.secondary)

                                    TextField("1080", text: $portText)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12.5, design: .monospaced))
                                        .frame(width: 82)
                                }
                            }
                        }

                        if parsedPort == nil {
                            GridRow {
                                Color.clear.frame(width: 96, height: 1)
                                Text(L10n.t("端口必须为 1–65535 之间的整数", "Port must be an integer between 1 and 65535"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color(nsColor: .systemRed))
                            }
                        }

                        GridRow {
                            fieldLabel(L10n.t("备用代理", "Failover"))
                            Picker("", selection: $fallbackProxyID) {
                                Text(L10n.t("无备用代理", "None")).tag(ProxyID?.none)
                                ForEach(fallbackCandidates) { candidate in
                                    Text(verbatim: "\(candidate.name) (\(candidate.host):\(candidate.port))")
                                        .tag(Optional(candidate.id))
                                }
                            }
                            .labelsHidden()
                            .disabled(fallbackCandidates.isEmpty)
                        }

                        GridRow {
                            fieldLabel(L10n.t("默认出口", "Default"))
                            Toggle(L10n.t("设为新应用的默认出口代理", "Use as default outlet for newly added apps"), isOn: $makeDefault)
                                .toggleStyle(.checkbox)
                                .disabled(viewModel.config.proxies.isEmpty)
                        }
                    }

                    if editorMode == .sshTunnel {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "lock.shield.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.accentColor)
                                .padding(.top, 1)
                            Text(L10n.t(
                                "OpenProxy 将自动托管 /usr/bin/ssh -N -D 127.0.0.1:\(parsedPort ?? 1080)，断线及休眠唤醒后自动重连，并自动绕过远端 SSH 主机防止回环。浏览器规则建议搭配「QUIC → TCP」策略使用。",
                                "OpenProxy automatically supervises /usr/bin/ssh -N -D 127.0.0.1:\(parsedPort ?? 1080) with auto-reconnect and wake recovery, and auto-bypasses the remote SSH host. Use the QUIC → TCP policy for browsers."
                            ))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(11)
                        .background(Color.accentColor.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    } else if editorMode == .hysteria2 || editorMode == .vlessReality {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: viewModel.singBoxBinaryPath != nil ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(viewModel.singBoxBinaryPath != nil ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange))
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(
                                    editorMode == .hysteria2
                                        ? L10n.t(
                                            "OpenProxy 将通过本机 sing-box 自动托管 Hysteria 2（UDP 443）并监听 127.0.0.1:\(parsedPort ?? 1081)，断线及休眠唤醒后自动重连，并自动绕过远端服务器地址防止回环。",
                                            "OpenProxy supervises Hysteria 2 (UDP) via local sing-box on 127.0.0.1:\(parsedPort ?? 1081) with auto-reconnect, wake recovery, and automatic anti-loop bypass."
                                        )
                                        : L10n.t(
                                            "OpenProxy 将通过本机 sing-box 自动托管 VLESS + REALITY（TLS 1.3）并监听 127.0.0.1:\(parsedPort ?? 1082)，断线及休眠唤醒后自动重连，并自动绕过远端服务器地址防止回环。",
                                            "OpenProxy supervises VLESS + REALITY (TLS 1.3) via local sing-box on 127.0.0.1:\(parsedPort ?? 1082) with auto-reconnect, wake recovery, and automatic anti-loop bypass."
                                        )
                                )
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                                if let path = viewModel.singBoxBinaryPath {
                                    Text(L10n.t("内核已就绪：\(path)", "Core ready: \(path)"))
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(Color(nsColor: .systemGreen))
                                } else {
                                    Text(L10n.t("未检测到 sing-box，请先执行 brew install sing-box", "sing-box not found — run: brew install sing-box"))
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(Color(nsColor: .systemOrange))
                                }
                            }
                        }
                        .padding(11)
                        .background((viewModel.singBoxBinaryPath != nil ? Color.accentColor : Color(nsColor: .systemOrange)).opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    } else {
                        Divider()

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Text(L10n.t("代理认证（可选）", "Authentication (Optional)"))
                                    .font(.system(size: 12.5, weight: .semibold))
                                if hasStoredPassword && !clearStoredPassword {
                                    StatusPill(L10n.t("Keychain 已存密码", "Saved in Keychain"), tone: .green, systemImage: "key.fill", compact: true)
                                } else {
                                    StatusPill(L10n.t("无密码 / 未存密码", "No Password Saved"), tone: .gray, compact: true)
                                }
                            }

                            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                                GridRow {
                                    fieldLabel(L10n.t("用户名", "Username"))
                                    TextField(L10n.t("可选", "Optional"), text: $username)
                                        .textFieldStyle(.roundedBorder)
                                }

                                GridRow {
                                    fieldLabel(L10n.t("密码", "Password"))
                                    HStack(spacing: 8) {
                                        SecureField(
                                            (hasStoredPassword && !clearStoredPassword)
                                                ? L10n.t("已保存在 Keychain（留空保持不变）", "Saved in Keychain (leave blank to keep)")
                                                : L10n.t("可选，安全保存至 macOS Keychain", "Optional, stored securely in macOS Keychain"),
                                            text: $password
                                        )
                                        .textFieldStyle(.roundedBorder)
                                        .onChange(of: password) { _, newValue in
                                            if !newValue.isEmpty {
                                                clearStoredPassword = false
                                            }
                                        }

                                        if hasStoredPassword && !clearStoredPassword {
                                            Button(L10n.t("清除密码", "Clear"), role: .destructive) {
                                                clearStoredPassword = true
                                                password = ""
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                        }
                                    }
                                }
                            }
                        }

                        if isNonLoopbackWithAuth {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.shield.fill")
                                        .foregroundStyle(Color(nsColor: .systemOrange))
                                    Text(L10n.t("非本机明文认证风险提示", "Plaintext Remote Authentication Warning"))
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(Color(nsColor: .systemOrange))
                                }

                                Text(L10n.t(
                                    "标准 SOCKS5（RFC 1929）与 HTTP CONNECT Basic 认证均以明文传输用户名和密码。当前主机「\(host)」不是本机回环地址，建议仅在受信任内网、Tailscale 或 SSH 隧道中使用。",
                                    "Standard SOCKS5 (RFC 1929) and HTTP CONNECT Basic auth transmit credentials in plaintext. \"\(host)\" is not a loopback address — use only on trusted LANs, Tailscale, or SSH tunnels."
                                ))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)

                                Toggle(isOn: $allowPlaintextRemoteAuth) {
                                    Text(L10n.t(
                                        "我了解上述风险，明确允许向非本机代理发送明文认证信息",
                                        "I understand the risk and allow plaintext authentication to this non-loopback proxy"
                                    ))
                                        .font(.system(size: 12, weight: .medium))
                                }
                                .toggleStyle(.checkbox)
                            }
                            .padding(12)
                            .background(Color(nsColor: .systemOrange).opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(Color(nsColor: .systemOrange).opacity(0.35), lineWidth: 1)
                            )
                        }
                    }

                    Divider()

                    // Monthly Traffic Quota & Circuit Breaker Section
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "gauge.with.dots.needle.67percent")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.accentColor)
                            Text(L10n.t("月度流量限额与自动熔断", "Monthly Traffic Quota & Circuit Breaker"))
                                .font(.system(size: 12.5, weight: .semibold))
                            Spacer()
                            Toggle("", isOn: $quotaEnabled)
                                .toggleStyle(.switch)
                                .labelsHidden()
                                .controlSize(.small)
                        }

                        if quotaEnabled {
                            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                                GridRow {
                                    fieldLabel(L10n.t("月度上限", "Monthly Limit"))
                                    HStack(spacing: 8) {
                                        TextField("4.5", text: $quotaAmountText)
                                            .textFieldStyle(.roundedBorder)
                                            .font(.system(size: 12.5, design: .monospaced))
                                            .frame(width: 96)

                                        Picker("", selection: $quotaUnit) {
                                            ForEach(QuotaUnit.allCases, id: \.self) { unit in
                                                Text(unit.rawValue).tag(unit)
                                            }
                                        }
                                        .labelsHidden()
                                        .frame(width: 72)

                                        Text(L10n.t("十进制 (1 GB = 1,000 MB)", "Decimal (1 GB = 1,000 MB)"))
                                            .font(.system(size: 11))
                                            .foregroundStyle(.tertiary)
                                    }
                                }

                                if parsedQuotaLimitBytes == nil {
                                    GridRow {
                                        Color.clear.frame(width: 96, height: 1)
                                        Text(L10n.t("请输入大于 0 的有效流量数值", "Enter a valid positive traffic limit"))
                                            .font(.system(size: 11))
                                            .foregroundStyle(Color(nsColor: .systemRed))
                                    }
                                }

                                GridRow {
                                    fieldLabel(L10n.t("计费口径", "Counting"))
                                    Picker("", selection: $quotaDirection) {
                                        ForEach(TrafficQuotaDirection.allCases, id: \.self) { dir in
                                            Text(dir.displayName).tag(dir)
                                        }
                                    }
                                    .pickerStyle(.segmented)
                                    .labelsHidden()
                                }

                                GridRow {
                                    fieldLabel(L10n.t("每月重置日", "Reset Day"))
                                    Picker("", selection: $quotaResetDay) {
                                        ForEach(1...28, id: \.self) { day in
                                            Text(L10n.t("每月 \(day) 日 00:00", "Day \(day) of each month")).tag(day)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 170)
                                }

                                GridRow {
                                    fieldLabel(L10n.t("超额动作", "On Exceeded"))
                                    Picker("", selection: $quotaExceededAction) {
                                        ForEach(QuotaExceededAction.allCases, id: \.self) { action in
                                            Text(action.displayName).tag(action)
                                        }
                                    }
                                    .labelsHidden()
                                }
                            }

                            Text(L10n.t(
                                "达到限额后将严格 Fail-Closed：立即拒绝新连接并中断在途流量，绝不触发备用代理，也不会回退直连。",
                                "Strictly Fail-Closed once reached: rejects new flows and aborts in-flight traffic without triggering failover or direct fallback."
                            ))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(L10n.t(
                                "未启用限额时，仍会自动统计本月该代理的上下行字节数与应用明细，但不会自动熔断。",
                                "When disabled, monthly byte counts and per-app breakdowns are still tracked without automatic blocking."
                            ))
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(12)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                    )
                }
                .padding(18)
            }

            Divider()

            HStack {
                if editorMode == .hysteria2 {
                    StatusPill(L10n.t("Hysteria 2 · UDP 隧道（自动防回环）", "Hysteria 2 · UDP Tunnel (Auto Anti-Loop)"), tone: .purple, compact: true)
                } else if editorMode == .vlessReality {
                    StatusPill(L10n.t("VLESS + REALITY（自动防回环）", "VLESS + REALITY (Auto Anti-Loop)"), tone: .blue, compact: true)
                } else if editorMode == .sshTunnel {
                    StatusPill(L10n.t("SSH 加密隧道（自动防回环）", "Encrypted SSH Tunnel (Auto Anti-Loop)"), tone: .green, compact: true)
                } else if draftIsLoopback {
                    StatusPill(L10n.t("本机回环（自动防回环）", "Loopback (Auto Anti-Loop)"), tone: .blue, compact: true)
                } else {
                    StatusPill(L10n.t("远端/内网（自动排除代理主机）", "Remote / LAN (Host Auto-Bypassed)"), tone: .gray, compact: true)
                }

                Spacer()

                Button(L10n.t("取消", "Cancel")) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    guard let port = parsedPort else { return }
                    let sshConfig: SSHTunnelConfig? = {
                        guard editorMode == .sshTunnel, let remotePort = parsedSSHRemotePort else { return nil }
                        return SSHTunnelConfig(
                            remoteHost: sshRemoteHost,
                            remotePort: remotePort,
                            username: sshUsername,
                            identityFilePath: sshIdentityFilePath,
                            serverAliveInterval: parsedKeepalive
                        )
                    }()
                    let hy2Config: Hysteria2Config? = {
                        guard editorMode == .hysteria2, let remotePort = parsedHy2Port else { return nil }
                        return Hysteria2Config(
                            serverHost: hy2ServerHost,
                            serverPort: remotePort,
                            password: hy2Password,
                            sni: hy2SNI,
                            insecureSkipVerify: hy2InsecureSkipVerify,
                            upMbps: parsedHy2UpMbps,
                            downMbps: parsedHy2DownMbps
                        )
                    }()
                    let vlessConfig: VLESSRealityConfig? = {
                        guard editorMode == .vlessReality, let remotePort = parsedVlessPort else { return nil }
                        return VLESSRealityConfig(
                            serverHost: vlessServerHost,
                            serverPort: remotePort,
                            uuid: vlessUUID,
                            sni: vlessSNI,
                            publicKey: vlessPublicKey,
                            shortID: vlessShortID,
                            fingerprint: vlessFingerprint,
                            flow: vlessFlow
                        )
                    }()
                    Task {
                        let ok = await viewModel.saveProxy(
                            editingID: editingProxy?.id,
                            name: name,
                            proto: resolvedProto,
                            host: editorMode.isManagedTunnel ? "127.0.0.1" : host,
                            port: port,
                            username: editorMode.isManagedTunnel ? "" : username,
                            password: editorMode.isManagedTunnel ? "" : password,
                            clearPassword: clearStoredPassword,
                            makeDefault: makeDefault,
                            allowPlaintextRemoteAuth: allowPlaintextRemoteAuth,
                            fallbackProxyID: fallbackProxyID,
                            sshTunnel: sshConfig,
                            quotaPolicy: builtQuotaPolicy,
                            hysteria2: hy2Config,
                            vlessReality: vlessConfig
                        )
                        if ok {
                            dismiss()
                        }
                    }
                } label: {
                    if viewModel.isSavingProxy {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(editingProxy == nil ? L10n.t("添加并应用", "Add & Apply") : L10n.t("保存更改", "Save Changes"))
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
        }
        .frame(
            width: 580,
            height: min(
                720,
                (isNonLoopbackWithAuth ? 540 : (editorMode.isManagedTunnel ? 545 : 460))
                    + (quotaEnabled ? 185 : 68)
            )
        )
        .onAppear {
            populateInitialFields()
        }
        .onChange(of: host) { _, _ in
            resetConsentIfEndpointChanged()
        }
        .onChange(of: portText) { _, _ in
            resetConsentIfEndpointChanged()
        }
        .onChange(of: editorMode) { _, _ in
            resetConsentIfEndpointChanged()
        }
    }

    private func browseSSHPrivateKey() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        let sshDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        if FileManager.default.fileExists(atPath: sshDir.path) {
            panel.directoryURL = sshDir
        }
        if panel.runModal() == .OK, let url = panel.url {
            sshIdentityFilePath = FormatHelpers.redactPath(url.path)
        }
    }

    private func resetConsentIfEndpointChanged() {
        guard let proxy = editingProxy else { return }
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let changed = trimmed != proxy.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            || parsedPort != proxy.port
            || resolvedProto != proxy.proto
        if changed {
            allowPlaintextRemoteAuth = false
            hasStoredPassword = false
        }
    }

    private func populateInitialFields() {
        switch mode {
        case .add:
            let nextIndex = viewModel.config.proxies.count + 1
            name = nextIndex == 1
                ? L10n.t("本地 SOCKS5", "Local SOCKS5")
                : L10n.t("上游代理 \(nextIndex)", "Upstream Proxy \(nextIndex)")
            editorMode = .socks5
            host = "127.0.0.1"
            let usedPorts = Set(viewModel.config.proxies.filter(\.isManagedTunnel).map(\.port))
            var suggestedPort: UInt16 = 1080
            while usedPorts.contains(suggestedPort) && suggestedPort < 65000 {
                suggestedPort += 1
            }
            portText = String(suggestedPort)
            username = ""
            password = ""
            hasStoredPassword = false
            clearStoredPassword = false
            makeDefault = viewModel.config.proxies.isEmpty
            allowPlaintextRemoteAuth = false
            fallbackProxyID = nil
            sshRemoteHost = ""
            sshRemotePortText = "22"
            sshUsername = NSUserName()
            sshIdentityFilePath = ""
            sshKeepaliveText = "20"
            hy2ServerHost = ""
            hy2ServerPortText = "443"
            hy2Password = ""
            hy2SNI = ""
            hy2InsecureSkipVerify = false
            hy2UpMbpsText = "50"
            hy2DownMbpsText = "200"
            vlessServerHost = ""
            vlessServerPortText = "443"
            vlessUUID = ""
            vlessSNI = "www.microsoft.com"
            vlessPublicKey = ""
            vlessShortID = ""
            vlessFingerprint = "chrome"
            vlessFlow = "xtls-rprx-vision"
            hasStoredManagedSecrets = false
            quotaEnabled = false
            quotaAmountText = "4.5"
            quotaUnit = .gb
            initialQuotaBytes = nil
            initialQuotaText = ""
            initialQuotaUnit = .gb
            quotaDirection = viewModel.defaultQuotaDirection
            quotaResetDay = 1
            quotaExceededAction = .blockAndStopSSH
        case .edit(let proxy):
            name = proxy.name
            sshRemoteHost = ""
            sshRemotePortText = "22"
            sshUsername = NSUserName()
            sshIdentityFilePath = ""
            sshKeepaliveText = "20"
            hy2ServerHost = ""
            hy2ServerPortText = "443"
            hy2Password = ""
            hy2SNI = ""
            hy2InsecureSkipVerify = false
            hy2UpMbpsText = "50"
            hy2DownMbpsText = "200"
            vlessServerHost = ""
            vlessServerPortText = "443"
            vlessUUID = ""
            vlessSNI = "www.microsoft.com"
            vlessPublicKey = ""
            vlessShortID = ""
            vlessFingerprint = "chrome"
            vlessFlow = "xtls-rprx-vision"
            hasStoredManagedSecrets = viewModel.hasStoredManagedSecrets(for: proxy)

            if let hy2 = proxy.hysteria2 {
                editorMode = .hysteria2
                hy2ServerHost = hy2.serverHost
                hy2ServerPortText = String(hy2.serverPort)
                hy2Password = ""
                hy2SNI = hy2.sni
                hy2InsecureSkipVerify = hy2.insecureSkipVerify
                hy2UpMbpsText = String(hy2.upMbps)
                hy2DownMbpsText = String(hy2.downMbps)
            } else if let vless = proxy.vlessReality {
                editorMode = .vlessReality
                vlessServerHost = vless.serverHost
                vlessServerPortText = String(vless.serverPort)
                vlessUUID = ""
                vlessSNI = vless.sni
                vlessPublicKey = ""
                vlessShortID = ""
                vlessFingerprint = vless.fingerprint
                vlessFlow = vless.flow
            } else if let ssh = proxy.sshTunnel {
                editorMode = .sshTunnel
                sshRemoteHost = ssh.remoteHost
                sshRemotePortText = String(ssh.remotePort)
                sshUsername = ssh.username
                sshIdentityFilePath = ssh.identityFilePath
                sshKeepaliveText = String(ssh.serverAliveInterval)
            } else {
                editorMode = proxy.proto == .httpConnect ? .httpConnect : .socks5
            }
            host = proxy.host
            portText = String(proxy.port)
            username = proxy.username ?? ""
            password = ""
            hasStoredPassword = viewModel.hasStoredPassword(for: proxy)
            clearStoredPassword = false
            makeDefault = proxy.isDefault
            allowPlaintextRemoteAuth = proxy.allowPlaintextRemoteAuth
            fallbackProxyID = proxy.fallbackProxyID
            if let policy = proxy.quotaPolicy {
                quotaEnabled = policy.isEnabled
                if policy.monthlyLimitBytes >= 1_000_000_000 {
                    quotaUnit = .gb
                    let gb = Double(policy.monthlyLimitBytes) / 1_000_000_000.0
                    quotaAmountText = Self.formatQuotaNumber(gb)
                } else {
                    quotaUnit = .mb
                    let mb = Double(policy.monthlyLimitBytes) / 1_000_000.0
                    quotaAmountText = Self.formatQuotaNumber(mb)
                }
                initialQuotaBytes = policy.monthlyLimitBytes
                initialQuotaText = quotaAmountText
                initialQuotaUnit = quotaUnit
                quotaDirection = policy.direction
                quotaResetDay = min(max(policy.resetDayOfMonth, 1), 28)
                quotaExceededAction = policy.exceededAction
            } else {
                quotaEnabled = false
                quotaAmountText = "4.5"
                quotaUnit = .gb
                initialQuotaBytes = nil
                initialQuotaText = ""
                initialQuotaUnit = .gb
                quotaDirection = viewModel.defaultQuotaDirection
                quotaResetDay = 1
                quotaExceededAction = .blockAndStopSSH
            }
        }
    }

    private static func formatQuotaNumber(_ value: Double) -> String {
        if abs(value.rounded() - value) < 0.005 {
            return String(format: "%.0f", value)
        }
        let s = String(format: "%.2f", value)
        return s.hasSuffix("0") ? String(s.dropLast()) : s
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 96, alignment: .trailing)
    }
}
