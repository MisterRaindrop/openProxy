import AppKit
import OpenProxyCore
import SwiftUI
import UniformTypeIdentifiers

public struct SettingsView: View {
    @Bindable public var viewModel: AppViewModel
    @State private var isConfirmingUninstall = false
    @State private var isConfirmingClearLedger = false
    @State private var showClamshellGuide = false

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    trafficDisplayAndQuotaCard
                    generalAndBackupCard
                    extensionManagementCard
                    bypassProtectionCard
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
        }
        .alert(L10n.t("确认清空全部本地流量统计？", "Clear All Local Traffic Statistics?"), isPresented: $isConfirmingClearLedger) {
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
            Button(L10n.t("确认清空", "Clear All"), role: .destructive) {
                Task { await viewModel.clearAllTrafficLedger() }
            }
        } message: {
            Text(L10n.t(
                "将清空本地账本（traffic-ledger.json）中所有代理与应用的月度流量统计，并解除当期流量熔断状态。",
                "Clears all monthly per-proxy and per-app traffic statistics in traffic-ledger.json and lifts any active quota blocks."
            ))
        }
        .alert(L10n.t("确认卸载系统透明代理扩展？", "Uninstall Transparent Proxy Extension?"), isPresented: $isConfirmingUninstall) {
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
            Button(L10n.t("确认卸载", "Uninstall"), role: .destructive) {
                Task { await viewModel.uninstallExtension() }
            }
        } message: {
            Text(L10n.t(
                "卸载后将立即停止透明代理并恢复系统默认网络路径。你随时可以再次点击「安装并激活扩展」恢复。",
                "Uninstalling immediately stops the transparent proxy and restores macOS default networking. You can reinstall and activate it anytime."
            ))
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(SidebarSection.settings.title)
                    .font(.system(size: 15, weight: .semibold))
                Text(SidebarSection.settings.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: - Card 0: Traffic Accounting & Proxy Card Display Preferences

    private var trafficDisplayAndQuotaCard: some View {
        SectionCard(
            title: L10n.t("流量统计与代理卡片显示", "Traffic Accounting & Card Display"),
            subtitle: L10n.t(
                "自定义代理卡片与分应用明细的展示方式，修改后即时生效",
                "Customize how monthly traffic and per-app breakdowns appear in Proxies"
            )
        ) {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("代理卡片流量显示方式", "Proxy Card Traffic Display"))
                            .font(.system(size: 12.5, weight: .medium))
                        Text(L10n.t(
                            "可选择同时显示总流量与上下行分项、精简显示仅总流量，或仅显示 ↑ 上行 / ↓ 下行分项",
                            "Show both total and up/down breakdown, total only, or up/down split only"
                        ))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 12)

                    Picker(
                        "",
                        selection: Binding<TrafficDisplayMode>(
                            get: { viewModel.trafficDisplayMode },
                            set: { mode in
                                viewModel.trafficDisplayMode = mode
                                viewModel.showToast(L10n.t(
                                    "流量显示方式已切换为「\(mode.displayName)」",
                                    "Traffic display mode set to \(mode.displayName)"
                                ))
                            }
                        )
                    ) {
                        ForEach(TrafficDisplayMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 280)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                Divider().padding(.leading, 14)

                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("新建限额时的默认统计口径", "Default Quota Accounting Mode"))
                            .font(.system(size: 12.5, weight: .medium))
                        Text(L10n.t(
                            "单代理可在编辑页独立切换；云服务出站计费场景可选「仅下行」，保守控流可选「总流量」",
                            "Overridable per proxy; choose Download Only for cloud egress billing or Total for conservative caps"
                        ))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 12)

                    Picker(
                        "",
                        selection: Binding<TrafficQuotaDirection>(
                            get: { viewModel.defaultQuotaDirection },
                            set: { direction in
                                viewModel.defaultQuotaDirection = direction
                                viewModel.showToast(L10n.t(
                                    "默认限额口径已设为「\(direction.displayName)」",
                                    "Default quota mode set to \(direction.displayName)"
                                ))
                            }
                        )
                    ) {
                        Text(L10n.t("总流量（上行+下行）", "Total (Up+Down)")).tag(TrafficQuotaDirection.total)
                        Text(L10n.t("仅下行（出站计费）", "Download Only")).tag(TrafficQuotaDirection.downloadOnly)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 260)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                Divider().padding(.leading, 14)

                bypassToggleRow(
                    title: L10n.t("在代理卡片显示「分应用流量明细」", "Show Per-App Breakdown in Proxy Cards"),
                    description: L10n.t(
                        "开启后可在代理卡片展开查看各应用的上行、下行与流量占比（自动合并 .app Helper 子进程）",
                        "Allow expanding per-app traffic rankings inside each proxy card (merges .app Helper subprocesses)"
                    ),
                    isOn: Binding(
                        get: { viewModel.showAppBreakdownInProxyCards },
                        set: { viewModel.showAppBreakdownInProxyCards = $0 }
                    )
                )

                Divider().padding(.leading, 14)

                bypassToggleRow(
                    title: L10n.t("80% / 95% 流量预警与超额熔断提醒", "80% / 95% Warnings & Quota Block Alerts"),
                    description: L10n.t(
                        "每个账单周期触及 80%、95% 和 100% 熔断时各提示一次，并在菜单栏弹窗高亮展示",
                        "Alert once per billing period at 80%, 95%, and 100% quota block with menu bar highlights"
                    ),
                    isOn: Binding(
                        get: { viewModel.enableQuotaWarnings },
                        set: { viewModel.enableQuotaWarnings = $0 }
                    )
                )

                Divider().padding(.leading, 14)

                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("本地月度流量账本（traffic-ledger.json）", "Local Monthly Traffic Ledger"))
                            .font(.system(size: 12.5, weight: .medium))
                        Text(L10n.t(
                            "仅保存最近 12 个周期的聚合字节统计，绝不记录任何访问域名、URL 或连接历史",
                            "Stores only aggregated byte counts for the last 12 billing periods — never domains, URLs, or history"
                        ))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 8) {
                        Button(L10n.t("前往代理页", "Open Proxies")) {
                            viewModel.selectedSection = .proxies
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(L10n.t("清空全部统计", "Clear Statistics"), role: .destructive) {
                            isConfirmingClearLedger = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
    }

    // MARK: - Card 1: System Extension 9-State Management & Emergency Stop

    private var extensionManagementCard: some View {
        SectionCard(
            title: L10n.t("macOS 系统透明代理扩展管理", "macOS Transparent Proxy Extension"),
            subtitle: L10n.t("NETransparentProxyProvider 生命周期与恢复控制", "NETransparentProxyProvider lifecycle and recovery controls"),
            headerTrailing: {
                HStack(spacing: 6) {
                    StatusDot(
                        tone: viewModel.effectiveStatusTone,
                        size: 8,
                        isPulsing: viewModel.effectiveStatusIsPulsing
                    )
                    StatusPill(viewModel.effectiveStatusLabel, tone: viewModel.effectiveStatusTone, compact: true)
                }
            }
        ) {
            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.t("扩展状态：\(viewModel.effectiveStatusLabel)", "Extension Status: \(viewModel.effectiveStatusLabel)"))
                            .font(.system(size: 13, weight: .semibold))
                        Text(
                            viewModel.isAwaitingAppProxyAssignment
                                ? L10n.t(
                                    "总开关已开启，但目前没有任何启用的应用或域名规则指向代理或拦截出口。为保持零开销，系统扩展处于就绪待命状态。",
                                    "Master switch is on, but no enabled app or domain rules point to a proxy or block outlet yet. The extension stays idle with zero overhead."
                                )
                                : viewModel.tunnelState.detailedDescription
                        )
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 12) {
                            Text(L10n.t("期望规则版本：r\(viewModel.desiredRevision)", "Desired Rev: r\(viewModel.desiredRevision)"))
                            Text(L10n.t("已应用版本：r\(viewModel.appliedRevision)", "Applied Rev: r\(viewModel.appliedRevision)"))
                            if let health = viewModel.healthInfo {
                                Text(L10n.t("活跃流：\(health.activeFlowCount)", "Active Flows: \(health.activeFlowCount)"))
                                Text(L10n.t("累计旁路：\(health.totalBypassedCount)", "Bypassed: \(health.totalBypassedCount)"))
                            }
                        }
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 2)
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 8) {
                        if needsInstallOrActivateButton {
                            Button {
                                Task { await viewModel.installAndActivateExtension() }
                            } label: {
                                Label(L10n.t("安装并激活", "Install & Activate"), systemImage: "arrow.down.circle")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(viewModel.isBusyWithExtension)
                        }

                        if case .needsExtensionApproval = viewModel.tunnelState {
                            Button(L10n.t("打开系统设置", "Open System Settings")) {
                                viewModel.openSystemSettingsNetworkExtensions()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Button {
                            Task { await viewModel.checkExtensionHealth() }
                        } label: {
                            Label(L10n.t("检查状态", "Check Health"), systemImage: "checkmark.shield")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(viewModel.isBusyWithExtension)

                        if viewModel.tunnelState != .notInstalled {
                            Button(L10n.t("卸载扩展", "Uninstall")) {
                                isConfirmingUninstall = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(viewModel.isBusyWithExtension)
                        }
                    }
                }
                .padding(14)
            }
        }
    }

    private var needsInstallOrActivateButton: Bool {
        switch viewModel.tunnelState {
        case .notInstalled, .needsExtensionApproval, .needsVPNPermission, .needsRestart, .error:
            return true
        case .activating, .stopped, .connected, .missingCredentials:
            return false
        }
    }

    // MARK: - Card 1: General Settings (App Language, Launch at Login & JSON Backup)

    private var generalAndBackupCard: some View {
        SectionCard(
            title: L10n.t("通用设置", "General"),
            subtitle: L10n.t(
                "应用语言、登录自启、防休眠与脱敏 JSON 配置迁移",
                "App language, launch at login, keep awake, and sanitized JSON config migration"
            )
        ) {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("应用语言", "App Language"))
                            .font(.system(size: 12.5, weight: .medium))
                        Text(L10n.t(
                            "支持跟随系统、简体中文与 English，切换后即时刷新全应用界面，无需重启",
                            "Follow System, Simplified Chinese, or English — updates immediately without restarting"
                        ))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 12)

                    Picker(
                        "",
                        selection: Binding<AppLanguage>(
                            get: { LanguageManager.shared.language },
                            set: { newLanguage in
                                guard LanguageManager.shared.language != newLanguage else { return }
                                LanguageManager.shared.language = newLanguage
                                viewModel.showToast(
                                    L10n.t(
                                        "应用语言已切换为「\(newLanguage.displayName)」",
                                        "App language switched to \(newLanguage.displayName)"
                                    )
                                )
                            }
                        )
                    ) {
                        ForEach(AppLanguage.allCases) { option in
                            Text(option.pickerTitle).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 246)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                Divider().padding(.leading, 14)

                bypassToggleRow(
                    title: L10n.t("关闭主窗口时驻留顶部状态栏", "Keep Running in Menu Bar on Close"),
                    description: L10n.t(
                        "点击红叉关闭窗口或按 ⌘W 时仅隐藏窗口并隐藏 Dock 图标，保持透明代理在顶部菜单栏运行；需要完全退出请点击菜单栏中的「退出」或按 ⌘Q",
                        "Closing the window hides it and removes the Dock icon while keeping the proxy active in the Menu Bar. Use Quit in the Menu Bar or ⌘Q to stop and exit."
                    ),
                    isOn: Binding(
                        get: { viewModel.keepInMenuBarOnClose },
                        set: { enabled in
                            viewModel.setKeepInMenuBarOnClose(enabled)
                        }
                    )
                )

                Divider().padding(.leading, 14)

                bypassToggleRow(
                    title: L10n.t("登录时自动启动 OpenProxy", "Launch OpenProxy at Login"),
                    description: L10n.t(
                        "通过 macOS 系统登录项（SMAppService）在用户登录后自动启动主应用并恢复透明代理状态",
                        "Automatically launch OpenProxy on login via macOS SMAppService and restore transparent proxy state"
                    ),
                    isOn: Binding(
                        get: { viewModel.isLaunchAtLoginEnabled },
                        set: { enabled in
                            viewModel.setLaunchAtLogin(enabled)
                        }
                    )
                )

                Divider().padding(.leading, 14)

                keepSystemAwakeSection

                Divider().padding(.leading, 14)

                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("配置导入 / 导出（JSON）", "Import / Export Configuration (JSON)"))
                            .font(.system(size: 12.5, weight: .medium))
                        Text(L10n.t(
                            "导出时自动剔除代理用户名、Keychain 密钥引用与远端明文授权标记，便于安全分享或跨设备备份迁移。",
                            "Exports automatically strip proxy usernames, Keychain key references, and remote plaintext auth flags for safe backup or sharing."
                        ))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 8) {
                        Button {
                            presentImportConfigPanel()
                        } label: {
                            Label(L10n.t("导入 JSON…", "Import JSON…"), systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            presentExportConfigPanel(privacyRedacted: false)
                        } label: {
                            Label(L10n.t("导出迁移备份…", "Export Backup…"), systemImage: "externaldrive.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(L10n.t("用于本机或跨设备迁移：保留规则与代理地址，自动剔除所有密码与密钥", "For device migration: keeps rules and server addresses while stripping all secrets"))

                        Button {
                            presentExportConfigPanel(privacyRedacted: true)
                        } label: {
                            Label(L10n.t("导出公开脱敏 JSON…", "Export Redacted JSON…"), systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .help(L10n.t("适合公开分享或提交 Issue：同时移除密钥、远端地址、SNI、域名规则与应用路径", "Safe for public sharing or bug reports: removes secrets, server hosts, SNI, domain rules, and app paths"))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
    }

    private var keepSystemAwakeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(L10n.t("防止系统休眠（保持常驻）", "Keep Mac Awake (Prevent Idle Sleep)"))
                            .font(.system(size: 12.5, weight: .medium))

                        if let failure = viewModel.powerAssertionStatus.failure {
                            switch failure {
                            case .acquireFailed:
                                StatusPill(
                                    L10n.t("开启失败", "Failed"),
                                    tone: .red,
                                    compact: true
                                )
                            case .releaseFailed:
                                StatusPill(
                                    L10n.t("释放失败", "Release Failed"),
                                    tone: .red,
                                    compact: true
                                )
                            }
                        } else if viewModel.keepSystemAwake {
                            if viewModel.powerAssertionStatus.pausedForLowBattery {
                                StatusPill(
                                    L10n.t("低电量已暂停", "Paused (Low Battery)"),
                                    tone: .amber,
                                    compact: true
                                )
                            } else if viewModel.powerAssertionStatus.isHoldingAssertion {
                                StatusPill(
                                    L10n.t("已开启", "Active"),
                                    tone: .green,
                                    compact: true
                                )
                            } else {
                                StatusPill(
                                    L10n.t("应用设置中…", "Applying…"),
                                    tone: .gray,
                                    compact: true
                                )
                            }
                        }
                    }

                    Text(L10n.t(
                        "阻止系统空闲休眠以维持代理与后台连接常驻，同时允许显示器自动熄灭省电；退出 OpenProxy 时自动释放。",
                        "Prevents idle system sleep to keep proxy routing and background sessions active while still allowing the display to turn off; automatically released on quit."
                    ))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                    if let failure = viewModel.powerAssertionStatus.failure {
                        Text(keepAwakeFailureDescription(failure))
                            .font(.system(size: 11))
                            .foregroundStyle(StatusTone.red.foregroundColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 12)

                Toggle(
                    L10n.t("防止系统休眠（保持常驻）", "Keep Mac Awake (Prevent Idle Sleep)"),
                    isOn: Binding(
                        get: { viewModel.keepSystemAwake },
                        set: { viewModel.setKeepSystemAwake($0) }
                    )
                )
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
            }

            if viewModel.keepSystemAwake {
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("使用电池且电量 ≤ 20% 时自动暂停", "Auto-pause on battery at ≤ 20%"))
                            .font(.system(size: 12, weight: .medium))
                        Text(L10n.t(
                            "避免笔记本未插电时电量耗尽，重新接通电源后自动恢复防休眠",
                            "Protects battery when unplugged and automatically resumes when AC power is reconnected"
                        ))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 12)

                    Toggle(
                        L10n.t("使用电池且电量 ≤ 20% 时自动暂停", "Auto-pause on battery at ≤ 20%"),
                        isOn: Binding(
                            get: { viewModel.keepAwakePauseOnLowBattery },
                            set: { viewModel.setKeepAwakePauseOnLowBattery($0) }
                        )
                    )
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.primary.opacity(0.03))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                )
            }

            HStack(alignment: .center, spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                Text(L10n.t(
                    "提示：此开关仅防止闲置休眠；不接外接显示器时合盖仍会休眠。",
                    "Note: Prevents idle sleep only; closing the lid without an external display will still sleep."
                ))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        showClamshellGuide.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(L10n.t("合盖不休眠指引", "Lid-Closed Guide"))
                        Image(systemName: showClamshellGuide ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }

            if showClamshellGuide {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.t("方案一（推荐）：官方合盖模式（Clamshell Mode）", "Option 1 (Recommended): Official Clamshell Mode"))
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(L10n.t(
                            "连接电源、外接显示器以及外接键盘/鼠标后合盖，macOS 将进入官方合盖模式持续运行，安全且无需修改系统电源参数；若无外接显示器，也可选用 HDMI / USB-C 显卡欺骗器作为替代方案。",
                            "Connect AC power, an external display, and an external keyboard/mouse to use Apple's official Clamshell Mode without altering system power settings. For headless setups without a monitor, an HDMI / USB-C dummy plug can be used as an optional workaround."
                        ))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.t("方案二（进阶）：终端 pmset 命令（不接外接显示器）", "Option 2 (Advanced): Terminal pmset Command (No External Display)"))
                            .font(.system(size: 11.5, weight: .semibold))

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(L10n.t("开启合盖不休眠：", "Enable lid-closed awake:"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                Text(verbatim: "sudo pmset -a disablesleep 1")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                            HStack(spacing: 6) {
                                Text(L10n.t("恢复默认休眠：", "Restore normal sleep:"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                Text(verbatim: "sudo pmset -a disablesleep 0")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                        }

                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(StatusTone.amber.foregroundColor)
                                .padding(.top, 1)
                            Text(L10n.t(
                                "安全提示：启用 disablesleep 1 后合盖不会休眠，切勿在未恢复前将 MacBook 放入背包或密闭空间，以免过热或耗尽电量。",
                                "Safety Warning: While disablesleep 1 is active, closing the lid will not sleep your MacBook. Never place it in a bag or enclosed space before restoring disablesleep 0, to avoid overheating or battery drain."
                            ))
                            .font(.system(size: 11))
                            .foregroundStyle(StatusTone.amber.foregroundColor)
                            .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack(spacing: 8) {
                            Button {
                                viewModel.copyClamshellCommand(enable: true)
                            } label: {
                                Label(L10n.t("复制开启命令", "Copy Enable"), systemImage: "doc.on.doc")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button {
                                viewModel.copyClamshellCommand(enable: false)
                            } label: {
                                Label(L10n.t("复制恢复命令", "Copy Restore"), systemImage: "doc.on.doc")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.55))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 1)
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func keepAwakeFailureDescription(_ failure: PowerAssertionFailure) -> String {
        switch failure {
        case .acquireFailed(let code):
            return L10n.t(
                "系统防休眠断言创建失败（错误码 \(code)），请重试开关。",
                "Failed to acquire the macOS sleep assertion (code \(code)). Try toggling again."
            )
        case .releaseFailed(let code):
            return L10n.t(
                "系统防休眠断言释放失败（错误码 \(code)），OpenProxy 仍在持有断言并将在下次状态变更或退出时重试释放。",
                "Failed to release the macOS sleep assertion (code \(code)). OpenProxy is still holding it and will retry on the next change or quit."
            )
        }
    }

    private func presentExportConfigPanel(privacyRedacted: Bool) {
        let panel = NSSavePanel()
        panel.title = privacyRedacted
            ? L10n.t("导出公开脱敏配置（适合分享/Issue）", "Export Privacy-Redacted Configuration")
            : L10n.t("导出迁移备份（不含密钥）", "Export Migration Backup (Secrets Stripped)")
        panel.message = privacyRedacted
            ? L10n.t(
                "已移除所有密钥、真实服务器地址、SNI、域名规则、Wi-Fi 场景与应用路径，可安全用于公开分享或提交 Issue。",
                "Strips all secrets, server hosts, SNI, domain rules, Wi-Fi profiles, and app paths for safe public sharing."
            )
            : L10n.t(
                "已自动剔除所有认证密钥，但仍保留代理地址、应用规则与域名规则，仅建议用于个人设备迁移，请勿直接公开分享。",
                "Strips all secrets but retains proxy addresses, app rules, and domain rules. Use for personal migration only — do not share publicly."
            )
        panel.nameFieldStringValue = privacyRedacted ? "openproxy-redacted.json" : "openproxy-backup.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = privacyRedacted
                ? try viewModel.exportPrivacyRedactedConfigData()
                : try viewModel.exportSanitizedConfigData()
            try data.write(to: url, options: .atomic)
            viewModel.showToast(
                privacyRedacted
                    ? L10n.t("已导出公开脱敏配置至 \(url.lastPathComponent)", "Exported privacy-redacted config to \(url.lastPathComponent)")
                    : L10n.t("已导出迁移备份至 \(url.lastPathComponent)", "Exported migration backup to \(url.lastPathComponent)")
            )
        } catch {
            viewModel.bannerErrorMessage = L10n.t(
                "导出配置 JSON 失败：\(error.localizedDescription)",
                "Failed to export config JSON: \(error.localizedDescription)"
            )
        }
    }

    private func presentImportConfigPanel() {
        let panel = NSOpenPanel()
        panel.title = L10n.t("导入 OpenProxy 配置文件", "Import OpenProxy Configuration")
        panel.message = L10n.t(
            "选择有效的 OpenProxy JSON 配置文件（导入后会覆盖当前规则并立即同步至系统扩展）",
            "Choose a valid OpenProxy JSON config file (replaces current rules and syncs immediately to the extension)"
        )
        panel.prompt = L10n.t("导入配置", "Import")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]

        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try BoundedFileReader.read(url: url, maxBytes: 2 * 1024 * 1024)
                }.value
                await viewModel.importConfig(from: data)
            } catch let packError as DomainRulePackError {
                viewModel.bannerErrorMessage = packError.localizedDescription(isEnglish: LanguageManager.shared.isEnglish)
            } catch {
                viewModel.bannerErrorMessage = L10n.t(
                    "读取配置文件失败：\(error.localizedDescription)",
                    "Failed to read configuration file: \(error.localizedDescription)"
                )
            }
        }
    }

    // MARK: - Card 3: LAN / Tailscale Bypass Switches

    private var bypassProtectionCard: some View {
        SectionCard(
            title: L10n.t("局域网与本机地址绕过（防回环与共存保护）", "LAN & Local Address Bypass (Anti-Loop & Coexistence)"),
            subtitle: L10n.t(
                "确保本地开发服务、公司内网与 Tailscale 等 VPN 不受透明代理干扰",
                "Keep local dev servers, corporate intranets, and VPNs like Tailscale unaffected by transparent proxying"
            )
        ) {
            VStack(spacing: 0) {
                bypassToggleRow(
                    title: L10n.t("绕过局域网私网地址（RFC1918）", "Bypass Private LAN Addresses (RFC1918)"),
                    description: L10n.t(
                        "10.0.0.0/8、172.16.0.0/12、192.168.0.0/16 与 IPv6 ULA 始终走系统默认路径",
                        "10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, and IPv6 ULA always stay on the system default path"
                    ),
                    isOn: Binding(
                        get: { viewModel.config.destinationScopePolicy.bypassPrivateLAN },
                        set: { value in
                            Task { await viewModel.updateDestinationScopePolicy { $0.bypassPrivateLAN = value } }
                        }
                    )
                )
                Divider().padding(.leading, 14)
                bypassToggleRow(
                    title: L10n.t("绕过 Tailscale / CGNAT 网段（100.64.0.0/10）", "Bypass Tailscale / CGNAT (100.64.0.0/10)"),
                    description: L10n.t(
                        "保持 Tailscale、ZeroTier 等虚拟内网节点直连互通",
                        "Keep direct connectivity to Tailscale, ZeroTier, and virtual overlay peers"
                    ),
                    isOn: Binding(
                        get: { viewModel.config.destinationScopePolicy.bypassTailscaleCGNAT },
                        set: { value in
                            Task { await viewModel.updateDestinationScopePolicy { $0.bypassTailscaleCGNAT = value } }
                        }
                    )
                )
                Divider().padding(.leading, 14)
                bypassToggleRow(
                    title: L10n.t("绕过本机回环地址（127.0.0.0/8, ::1）", "Bypass Loopback Addresses (127.0.0.0/8, ::1)"),
                    description: L10n.t(
                        "localhost 与本机常驻开发服务及上游代理回环地址不进入代理",
                        "Keep localhost, local dev servers, and loopback upstream proxies outside the tunnel"
                    ),
                    isOn: Binding(
                        get: { viewModel.config.destinationScopePolicy.bypassLoopback },
                        set: { value in
                            Task { await viewModel.updateDestinationScopePolicy { $0.bypassLoopback = value } }
                        }
                    )
                )
                Divider().padding(.leading, 14)
                bypassToggleRow(
                    title: L10n.t("绕过链路本地与组播 / 广播地址", "Bypass Link-Local & Multicast / Broadcast"),
                    description: L10n.t(
                        "169.254.0.0/16、fe80::/10、mDNS 与局域网发现流量保持原路径",
                        "Keep 169.254.0.0/16, fe80::/10, mDNS, and LAN discovery traffic on their native path"
                    ),
                    isOn: Binding(
                        get: {
                            viewModel.config.destinationScopePolicy.bypassLinkLocal
                                && viewModel.config.destinationScopePolicy.bypassMulticastAndBroadcast
                        },
                        set: { value in
                            Task {
                                await viewModel.updateDestinationScopePolicy {
                                    $0.bypassLinkLocal = value
                                    $0.bypassMulticastAndBroadcast = value
                                }
                            }
                        }
                    )
                )
            }
        }
    }

    private func bypassToggleRow(title: String, description: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                Text(description)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}
