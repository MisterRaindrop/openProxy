import AppKit
import OpenProxyCore
import SwiftUI
import UniformTypeIdentifiers

public struct SettingsView: View {
    @Bindable public var viewModel: AppViewModel
    @State private var isConfirmingUninstall = false

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    generalAndBackupCard
                    extensionManagementCard
                    bypassProtectionCard
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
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

                Divider()

                // Prominent Emergency Stop Row
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Color(nsColor: .systemRed))
                        .frame(width: 30, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(nsColor: .systemRed).opacity(0.12))
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("紧急停用（立即恢复系统默认路径）", "Emergency Stop (Restore System Default Immediately)"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color(nsColor: .systemRed))
                        Text(L10n.t(
                            "不依赖系统扩展响应。遇到网络卡顿、代理故障或扩展无响应时，一键停止透明代理会话并恢复 macOS 原有网络。",
                            "Does not wait for extension responsiveness. Immediately tears down the transparent proxy session and restores macOS networking."
                        ))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 12)

                    Button(role: .destructive) {
                        Task { await viewModel.emergencyStop() }
                    } label: {
                        Label(L10n.t("紧急停用", "Emergency Stop"), systemImage: "bolt.slash.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(nsColor: .systemRed))
                    .controlSize(.regular)
                }
                .padding(14)
                .background(Color(nsColor: .systemRed).opacity(0.045))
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
            subtitle: L10n.t("应用语言、登录自启与脱敏 JSON 配置迁移", "App language, launch at login, and sanitized JSON config migration")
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
                            presentExportConfigPanel()
                        } label: {
                            Label(L10n.t("导出脱敏 JSON…", "Export Sanitized JSON…"), systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
    }

    private func presentExportConfigPanel() {
        let panel = NSSavePanel()
        panel.title = L10n.t("导出脱敏配置文件", "Export Sanitized Configuration")
        panel.message = L10n.t(
            "导出文件包含代理地址、应用规则、域名规则与场景配置，已自动剔除所有认证密钥。",
            "Includes proxy addresses, app rules, domain rules, and profiles. All credentials are automatically stripped."
        )
        panel.nameFieldStringValue = "openproxy-config.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try viewModel.exportSanitizedConfigData()
            try data.write(to: url, options: .atomic)
            viewModel.showToast(L10n.t(
                "已导出脱敏配置至 \(url.lastPathComponent)",
                "Exported sanitized config to \(url.lastPathComponent)"
            ))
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
        do {
            let data = try Data(contentsOf: url)
            Task {
                await viewModel.importConfig(from: data)
            }
        } catch {
            viewModel.bannerErrorMessage = L10n.t(
                "读取配置文件失败：\(error.localizedDescription)",
                "Failed to read configuration file: \(error.localizedDescription)"
            )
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
