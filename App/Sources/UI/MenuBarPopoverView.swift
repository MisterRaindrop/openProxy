import AppKit
import OpenProxyCore
import SwiftUI

public struct MenuBarPopoverView: View {
    @Bindable public var viewModel: AppViewModel
    @Environment(\.openWindow) private var openWindow

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerSection

            VStack(spacing: 6) {
                profileQuickBar
                keepAwakeQuickBar
            }

            if viewModel.isTunnelUnexpectedlyDisconnected {
                disconnectedBanner
            } else if viewModel.tunnelState.isCriticalAlert {
                criticalAlertBanner
            } else if viewModel.isAwaitingAppProxyAssignment {
                awaitingProxyBanner
            }

            if !highlightedQuotaProxies.isEmpty {
                quotaHighlightSection
            }

            Divider()

            quickAppsSection

            Divider()

            footerSection
        }
        .padding(12)
        .frame(width: 332)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 10) {
            Button {
                bringMainWindowToFront()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        StatusDot(
                            tone: viewModel.effectiveStatusTone,
                            size: 8,
                            isPulsing: viewModel.effectiveStatusIsPulsing
                        )
                        Text("OpenProxy · \(viewModel.effectiveStatusLabel)")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(viewModel.isAwaitingAppProxyAssignment || viewModel.isTunnelUnexpectedlyDisconnected
                                ? viewModel.effectiveStatusTone.foregroundColor : .primary)
                            .lineLimit(1)
                    }
                    Text(L10n.t(
                        "\(viewModel.enabledProxiedAppCount) 个应用 · \(viewModel.config.domainRules.filter(\.isEnabled).count) 条规则 · 默认：\(viewModel.defaultProxyDisplayName)",
                        "\(viewModel.enabledProxiedAppCount) apps · \(viewModel.config.domainRules.filter(\.isEnabled).count) rules · Default: \(viewModel.defaultProxyDisplayName)"
                    ))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            Toggle(
                "",
                isOn: Binding(
                    get: { viewModel.config.isMasterEnabled },
                    set: { enabled in
                        Task { await viewModel.setMasterEnabled(enabled) }
                    }
                )
            )
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
        }
    }

    // MARK: - Profile Switcher Row

    private var profileQuickBar: some View {
        HStack(spacing: 8) {
            Label(L10n.t("场景", "Profile"), systemImage: "square.stack.3d.up")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            Spacer()

            Menu {
                if viewModel.config.profiles.isEmpty {
                    Button {
                        Task { await viewModel.createPresetProfilesIfNeeded() }
                    } label: {
                        Label(L10n.t("创建预设场景（办公 / 家里 / 出差）", "Create Presets (Office / Home / Travel)"), systemImage: "sparkles")
                    }
                } else {
                    ForEach(viewModel.config.profiles) { profile in
                        Button {
                            Task { await viewModel.switchProfile(to: profile.id) }
                        } label: {
                            HStack {
                                if profile.id == viewModel.config.activeProfileID {
                                    Image(systemName: "checkmark")
                                }
                                Text(profile.name)
                            }
                        }
                    }
                }

                Divider()

                Button {
                    if let active = viewModel.activeProfile {
                        viewModel.profileSheetMode = .edit(active)
                    } else {
                        viewModel.profileSheetMode = .add
                    }
                    bringMainWindowToFront()
                } label: {
                    Label(L10n.t("管理场景与 Wi-Fi SSID…", "Manage Profiles & Wi-Fi SSID…"), systemImage: "slider.horizontal.3")
                }
            } label: {
                HStack(spacing: 4) {
                    Text(viewModel.activeProfile?.name ?? L10n.t("默认场景", "Default Profile"))
                        .font(.system(size: 11.5, weight: .medium))
                    if let ssids = viewModel.activeProfile?.ssidTriggers, !ssids.isEmpty {
                        Image(systemName: "wifi")
                            .font(.system(size: 9.5))
                            .foregroundStyle(Color.accentColor)
                    }
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .controlSize(.small)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Keep Awake Quick Bar

    private var keepAwakeFailure: PowerAssertionFailure? {
        viewModel.powerAssertionStatus.failure
    }

    private var isKeepAwakePausedForLowBattery: Bool {
        keepAwakeFailure == nil
            && viewModel.keepSystemAwake
            && viewModel.powerAssertionStatus.pausedForLowBattery
    }

    private var isKeepAwakeHoldingAssertion: Bool {
        keepAwakeFailure == nil
            && viewModel.keepSystemAwake
            && !viewModel.powerAssertionStatus.pausedForLowBattery
            && viewModel.powerAssertionStatus.isHoldingAssertion
    }

    private var keepAwakeIconName: String {
        if keepAwakeFailure != nil {
            return "exclamationmark.triangle.fill"
        }
        if isKeepAwakePausedForLowBattery {
            return "battery.25"
        }
        if isKeepAwakeHoldingAssertion {
            return "bolt.shield.fill"
        }
        if viewModel.keepSystemAwake {
            return "bolt.shield"
        }
        return "moon.zzz"
    }

    private var keepAwakeIconColor: Color {
        if keepAwakeFailure != nil {
            return StatusTone.red.foregroundColor
        }
        if isKeepAwakePausedForLowBattery {
            return StatusTone.amber.foregroundColor
        }
        if isKeepAwakeHoldingAssertion {
            return StatusTone.green.foregroundColor
        }
        return Color.secondary
    }

    private var keepAwakeStateText: String {
        if let failure = keepAwakeFailure {
            switch failure {
            case .acquireFailed:
                return L10n.t("开启失败", "Failed")
            case .releaseFailed:
                return L10n.t("释放失败", "Release Failed")
            }
        }
        if isKeepAwakePausedForLowBattery {
            return L10n.t("低电量暂停", "Paused (Low Battery)")
        }
        if isKeepAwakeHoldingAssertion {
            return L10n.t("已开启", "Active")
        }
        if viewModel.keepSystemAwake {
            return L10n.t("开启中…", "Applying…")
        }
        return L10n.t("已关闭", "Off")
    }

    private var keepAwakeQuickBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: keepAwakeIconName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(keepAwakeIconColor)
                    .frame(width: 14, alignment: .center)
                Text(L10n.t("防休眠", "Keep Awake"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            if keepAwakeFailure != nil {
                StatusPill(keepAwakeStateText, tone: .red, compact: true)
            } else if isKeepAwakePausedForLowBattery {
                StatusPill(keepAwakeStateText, tone: .amber, compact: true)
            } else if isKeepAwakeHoldingAssertion {
                StatusPill(keepAwakeStateText, tone: .green, compact: true)
            } else {
                Text(keepAwakeStateText)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Toggle(
                L10n.t("防止系统休眠", "Keep Mac Awake"),
                isOn: Binding(
                    get: { viewModel.keepSystemAwake },
                    set: { viewModel.setKeepSystemAwake($0) }
                )
            )
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            keepAwakeFailure != nil
                ? StatusTone.red.backgroundColor.opacity(0.6)
                : isKeepAwakePausedForLowBattery
                    ? StatusTone.amber.backgroundColor.opacity(0.6)
                    : Color.primary.opacity(0.03)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .help(L10n.t(
            "防止 macOS 空闲休眠（允许显示器熄灭），可在设置中配置低电量自动暂停与合盖指引",
            "Prevents macOS idle sleep (display can still sleep). Configure low-battery pause and lid-closed guide in Settings."
        ))
    }

    private var disconnectedBanner: some View {
        HStack(spacing: 8) {
            Label(L10n.proxyDisconnected, systemImage: "network.slash")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(viewModel.effectiveStatusTone.foregroundColor)
            Spacer()
            Button(L10n.reconnect) {
                Task { await viewModel.reconnectTunnel() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(viewModel.isBusyWithExtension || viewModel.isSyncingConfig)
        }
        .padding(8)
        .background(viewModel.effectiveStatusTone.backgroundColor)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Awaiting Proxy Assignment Hint

    private var awaitingProxyBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color(nsColor: .systemOrange))
            Text(
                viewModel.config.proxies.isEmpty
                    ? L10n.t("请先添加上游代理以启动透明代理。", "Add an upstream proxy first to start transparent proxying.")
                    : L10n.t("请为至少一个应用或规则指定代理出口。", "Assign a proxy outlet to at least one app or rule.")
            )
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Button(L10n.t("去设置", "Configure")) {
                viewModel.selectedSection = viewModel.config.proxies.isEmpty ? .proxies : .apps
                bringMainWindowToFront()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(8)
        .background(Color(nsColor: .systemOrange).opacity(0.11))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Strong State Anomaly Alert

    private var criticalAlertBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(viewModel.tunnelState.statusTone.foregroundColor)
                Text(viewModel.tunnelState.localizedShortLabel)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(viewModel.tunnelState.statusTone.foregroundColor)
            }

            Text(viewModel.tunnelState.detailedDescription)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button(L10n.t("打开主窗口处理", "Open Main Window")) {
                if case .missingCredentials = viewModel.tunnelState {
                    viewModel.selectedSection = .proxies
                } else {
                    viewModel.selectedSection = .settings
                }
                bringMainWindowToFront()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(viewModel.tunnelState.statusTone.backgroundColor)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(viewModel.tunnelState.statusTone.foregroundColor.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - Quota Warning / Exceeded Highlights

    private var highlightedQuotaProxies: [(proxy: ProxyEndpoint, counted: UInt64, limit: UInt64, ratio: Double, tone: StatusTone, exceeded: Bool)] {
        viewModel.config.proxies.compactMap { proxy in
            guard let progress = viewModel.trafficQuotaProgress(for: proxy) else { return nil }
            let exceeded = viewModel.isProxyQuotaExceeded(proxy)
            guard exceeded || (viewModel.enableQuotaWarnings && progress.ratio >= 0.8) else { return nil }
            return (proxy, progress.countedBytes, progress.limitBytes, progress.ratio, progress.tone, exceeded)
        }
    }

    private var quotaHighlightSection: some View {
        VStack(spacing: 6) {
            ForEach(highlightedQuotaProxies, id: \.proxy.id) { item in
                let summary = viewModel.trafficSummary(for: item.proxy)
                let pct = min(100, Int((item.ratio * 100).rounded()))
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        StatusDot(tone: item.tone, size: 7)
                        Text(item.proxy.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                        Spacer()
                        StatusPill(
                            item.exceeded
                                ? L10n.t("已熔断 \(pct)%", "Blocked \(pct)%")
                                : L10n.t("预警 \(pct)%", "Warn \(pct)%"),
                            tone: item.tone,
                            compact: true
                        )
                    }

                    Text(verbatim: "\(FormatHelpers.decimalByteString(item.counted)) / \(FormatHelpers.decimalByteString(item.limit)) · ↑\(FormatHelpers.decimalByteString(summary.bytesUp)) ↓\(FormatHelpers.decimalByteString(summary.bytesDown))")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule(style: .continuous)
                                .fill(Color.primary.opacity(0.08))
                            Capsule(style: .continuous)
                                .fill(item.tone.foregroundColor)
                                .frame(width: max(4, geo.size.width * min(1.0, item.ratio)))
                        }
                    }
                    .frame(height: 5)
                }
                .padding(8)
                .background(item.tone.backgroundColor.opacity(0.55))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onTapGesture {
                    viewModel.selectedSection = .proxies
                    bringMainWindowToFront()
                }
            }
        }
    }

    // MARK: - Quick App Toggles

    private var quickAppsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L10n.t("应用快捷开关", "Quick App Toggles"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Spacer()
                Text(viewModel.config.hasAnyEnabledUDPRule ? L10n.t("TCP + 按需 UDP", "TCP + On-Demand UDP") : L10n.t("仅 TCP", "TCP Only"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }

            if viewModel.config.appRules.isEmpty {
                Text(L10n.t(
                    "暂未添加应用，可打开主窗口直接拖入 .app 图标或添加 CLI 二进制。",
                    "No apps added yet. Open the main window to drop .app bundles or add CLI binaries."
                ))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 3) {
                    ForEach(viewModel.config.appRules.prefix(6)) { rule in
                        HStack(spacing: 8) {
                            AppIconView(filePath: rule.iconLookupPath, fallbackLabel: rule.displayName, size: 22)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(rule.displayName)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                HStack(spacing: 4) {
                                    Text(viewModel.outletLabel(for: rule.outlet))
                                    Text("·")
                                    Text(rule.protocolPolicy.shortBadgeLabel)
                                }
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                            }

                            Spacer()

                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { rule.isEnabled },
                                    set: { enabled in
                                        Task { await viewModel.setRuleEnabled(rule.id, enabled: enabled) }
                                    }
                                )
                            )
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .labelsHidden()
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.025))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }
            }
        }
    }

    // MARK: - Footer Actions

    private var footerSection: some View {
        HStack(spacing: 8) {
            Button {
                bringMainWindowToFront()
            } label: {
                Label(L10n.t("打开 OpenProxy", "Open OpenProxy"), systemImage: "macwindow")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)

            Button(L10n.t("退出", "Quit")) {
                NSApp.terminate(nil)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
        }
    }

    private func bringMainWindowToFront() {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            NSApp.activate(ignoringOtherApps: true)
            for window in NSApp.windows where window.level == .normal && window.canBecomeMain {
                window.makeKeyAndOrderFront(nil)
            }
        }
    }
}
