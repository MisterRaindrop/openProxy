import AppKit
import OpenProxyCore
import SwiftUI

public struct OpenProxyRootView: View {
    @Bindable public var viewModel: AppViewModel
    @State private var isDropTargeted = false

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        ZStack {
            NavigationSplitView {
                sidebar
                    .navigationSplitViewColumnWidth(min: 208, ideal: 224, max: 256)
            } detail: {
                detailContainer
                    .frame(minWidth: 620, maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }
            .navigationSplitViewStyle(.balanced)

            if isDropTargeted {
                wholeWindowDropOverlay
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
            }

            if let toast = viewModel.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 8)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.black.opacity(0.84))
                                .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
                        )
                        .padding(.bottom, 18)
                }
                .allowsHitTesting(false)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.16), value: isDropTargeted)
        .animation(.easeOut(duration: 0.18), value: viewModel.toastMessage)
        .dropDestination(for: URL.self) { items, _ in
            let fileURLs = items.filter(\.isFileURL)
            guard !fileURLs.isEmpty else { return false }
            Task {
                await viewModel.importApplications(from: fileURLs)
            }
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .sheet(item: $viewModel.profileSheetMode) { mode in
            ProfileEditorSheet(mode: mode, viewModel: viewModel)
        }
        .frame(minWidth: 860, minHeight: 560)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 12) {
            brandSwitchCard
                .padding(.horizontal, 12)
                .padding(.top, 10)

            List(selection: $viewModel.selectedSection) {
                Section {
                    sidebarRow(.apps, badge: "\(viewModel.config.appRules.count)")
                    sidebarRow(
                        .proxies,
                        badge: viewModel.config.proxies.isEmpty ? L10n.t("未配置", "None") : "\(viewModel.config.proxies.count)"
                    )
                    sidebarRow(.rules, badge: "\(viewModel.config.domainRules.count)")
                    sidebarRow(.connections, badge: "\(viewModel.activeFlows.count)")
                    sidebarRow(.settings, badge: nil)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            Divider()
                .padding(.horizontal, 12)

            sidebarFooter
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
        }
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.55))
    }

    private var brandSwitchCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let appIcon = NSApp?.applicationIconImage {
                    Image(nsImage: appIcon)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 30, height: 30)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color.accentColor, Color.accentColor.opacity(0.76)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 30, height: 30)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("OpenProxy")
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        StatusDot(
                            tone: viewModel.effectiveStatusTone,
                            size: 7,
                            isPulsing: viewModel.effectiveStatusIsPulsing
                        )
                        Text(viewModel.effectiveStatusLabel)
                            .font(.system(size: 11))
                            .foregroundStyle(viewModel.isAwaitingAppProxyAssignment || viewModel.isTunnelUnexpectedlyDisconnected
                                ? viewModel.effectiveStatusTone.foregroundColor : .secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .layoutPriority(1)

                Spacer(minLength: 2)

                Toggle(
                    "",
                    isOn: Binding(
                        get: { viewModel.config.isMasterEnabled },
                        set: { newValue in
                            Task { await viewModel.setMasterEnabled(newValue) }
                        }
                    )
                )
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .fixedSize()
            }

            if viewModel.isConfigOutOfSync {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(L10n.t(
                        "正在同步规则 r\(viewModel.desiredRevision)（当前 r\(viewModel.appliedRevision)）",
                        "Syncing rules r\(viewModel.desiredRevision) (applied r\(viewModel.appliedRevision))"
                    ))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            } else if viewModel.isPreviewFakeMode {
                StatusPill(L10n.t("Fake 预览模式", "Fake Preview"), tone: .purple, systemImage: "sparkles", compact: true)
            }

            Divider()

            profileSwitcherRow
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 1)
        )
    }

    private var profileSwitcherRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)

            Menu {
                if viewModel.config.profiles.isEmpty {
                    Button {
                        Task { await viewModel.createPresetProfilesIfNeeded() }
                    } label: {
                        Label(L10n.t("启用预设场景（办公 / 家里 / 出差）", "Create Presets (Office / Home / Travel)"), systemImage: "sparkles")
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
                                Text(profileMenuTitle(profile))
                            }
                        }
                    }

                    Divider()

                    if let active = viewModel.activeProfile {
                        Button {
                            viewModel.profileSheetMode = .edit(active)
                        } label: {
                            Label(L10n.t("编辑「\(active.name)」与 Wi-Fi SSID…", "Edit \"\(active.name)\" & Wi-Fi SSID…"), systemImage: "wifi")
                        }
                    }
                }

                Button {
                    viewModel.profileSheetMode = .add
                } label: {
                    Label(L10n.t("新建场景…", "New Profile…"), systemImage: "plus")
                }
            } label: {
                HStack(spacing: 4) {
                    Text(viewModel.activeProfile?.name ?? L10n.t("默认场景", "Default Profile"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let ssids = viewModel.activeProfile?.ssidTriggers, !ssids.isEmpty {
                        Image(systemName: "wifi")
                            .font(.system(size: 9.5))
                            .foregroundStyle(Color.accentColor)
                    }

                    Spacer(minLength: 2)

                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .controlSize(.small)
        }
    }

    private func profileMenuTitle(_ profile: RoutingProfile) -> String {
        if profile.ssidTriggers.isEmpty {
            return profile.name
        }
        return L10n.t(
            "\(profile.name)（Wi-Fi: \(profile.ssidTriggers.joined(separator: ", "))）",
            "\(profile.name) (Wi-Fi: \(profile.ssidTriggers.joined(separator: ", ")))"
        )
    }

    private func sidebarRow(_ section: SidebarSection, badge: String?) -> some View {
        HStack(spacing: 8) {
            Label(section.title, systemImage: section.systemImage)
                .font(.system(size: 13, weight: viewModel.selectedSection == section ? .semibold : .regular))
            Spacer()
            if let badge {
                Text(badge)
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(viewModel.selectedSection == section ? .white : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(viewModel.selectedSection == section ? Color.accentColor : Color.secondary.opacity(0.15))
                    )
            }
        }
        .tag(section)
    }

    private var sidebarFooter: some View {
        HStack(spacing: 6) {
            StatusDot(
                tone: viewModel.effectiveStatusTone,
                size: 7,
                isPulsing: viewModel.effectiveStatusIsPulsing
            )
            Text(viewModel.effectiveFooterExtensionText)
                .font(.system(size: 11))
                .foregroundStyle(viewModel.isTunnelUnexpectedlyDisconnected ? viewModel.effectiveStatusTone.foregroundColor : .secondary)
                .lineLimit(1)
            Spacer()
            Text(verbatim: Self.appVersionLabel)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.tertiary)
        }
    }

    private static var appVersionLabel: String {
        if let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           !shortVersion.isEmpty {
            return "v\(shortVersion)"
        }
        return ""
    }

    // MARK: - Detail Container & Guidance Banner

    private var detailContainer: some View {
        VStack(spacing: 0) {
            if let guidance = activeGuidanceBanner {
                guidanceBannerView(guidance)
                Divider()
            }

            if let errorMsg = viewModel.bannerErrorMessage {
                inlineErrorBanner(errorMsg)
                Divider()
            }

            Group {
                switch viewModel.selectedSection {
                case .apps:
                    AppsView(viewModel: viewModel)
                case .proxies:
                    ProxiesView(viewModel: viewModel)
                case .rules:
                    RulesView(viewModel: viewModel)
                case .connections:
                    ConnectionsView(viewModel: viewModel)
                case .settings:
                    SettingsView(viewModel: viewModel)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private struct GuidanceBannerModel {
        let tone: StatusTone
        let icon: String
        let title: String
        let message: String
        let primaryLabel: String?
        let primaryAction: (() -> Void)?
        let secondaryLabel: String?
        let secondaryAction: (() -> Void)?
    }

    private var activeGuidanceBanner: GuidanceBannerModel? {
        if viewModel.isTunnelUnexpectedlyDisconnected {
            return GuidanceBannerModel(
                tone: viewModel.effectiveStatusTone,
                icon: "network.slash",
                title: L10n.proxyDisconnected,
                message: L10n.reconnectHint,
                primaryLabel: L10n.reconnect,
                primaryAction: { Task { await viewModel.reconnectTunnel() } },
                secondaryLabel: nil,
                secondaryAction: nil
            )
        }

        if viewModel.isAwaitingAppProxyAssignment {
            let needsProxyFirst = viewModel.config.proxies.isEmpty
            return GuidanceBannerModel(
                tone: .amber,
                icon: "arrow.triangle.branch",
                title: L10n.t("总开关已开启，待为应用指定代理", "Master switch is on — awaiting app proxy assignment"),
                message: needsProxyFirst
                    ? L10n.t(
                        "当前尚未配置上游代理。添加第一个代理后，已启用应用会自动切换出口并启动透明代理。",
                        "No upstream proxy configured yet. After adding your first proxy, enabled apps will automatically bind and start the tunnel."
                    )
                    : L10n.t(
                        "当前没有启用走代理的应用或域名规则，为避免空转已暂缓启动扩展。请在「应用」或「规则」页指定代理出口。",
                        "No enabled app or domain rules route through a proxy yet, so the extension remains idle. Assign a proxy in Apps or Rules."
                    ),
                primaryLabel: needsProxyFirst
                    ? L10n.t("添加上游代理", "Add Proxy")
                    : L10n.t("前往指定应用", "Assign Apps"),
                primaryAction: { viewModel.selectedSection = needsProxyFirst ? .proxies : .apps },
                secondaryLabel: nil,
                secondaryAction: nil
            )
        }

        switch viewModel.tunnelState {
        case .notInstalled:
            return GuidanceBannerModel(
                tone: .amber,
                icon: "puzzlepiece.extension",
                title: L10n.t("尚未安装系统透明代理扩展", "Transparent proxy system extension not installed"),
                message: L10n.t(
                    "OpenProxy 需要 macOS 透明代理系统扩展来按应用与域名分流流量，未选中的应用保持系统默认路径。",
                    "OpenProxy requires a macOS transparent proxy system extension to route per app and domain. Unselected apps keep the system default path."
                ),
                primaryLabel: L10n.t("安装并激活扩展", "Install & Activate"),
                primaryAction: { Task { await viewModel.installAndActivateExtension() } },
                secondaryLabel: L10n.t("前往设置", "Settings"),
                secondaryAction: { viewModel.selectedSection = .settings }
            )
        case .needsExtensionApproval:
            return GuidanceBannerModel(
                tone: .amber,
                icon: "lock.shield",
                title: L10n.t("等待 macOS 系统扩展审批", "Awaiting macOS system extension approval"),
                message: L10n.t(
                    "请在「系统设置 → 通用 → 登录项与扩展 → 网络扩展」中启用 OpenProxy，完成后点击重新检查。",
                    "Enable OpenProxy in System Settings → General → Login Items & Extensions → Network Extensions, then click Re-check."
                ),
                primaryLabel: L10n.t("打开系统设置", "Open System Settings"),
                primaryAction: { viewModel.openSystemSettingsNetworkExtensions() },
                secondaryLabel: L10n.t("重新检查", "Re-check"),
                secondaryAction: { Task { await viewModel.checkExtensionHealth() } }
            )
        case .needsVPNPermission:
            return GuidanceBannerModel(
                tone: .amber,
                icon: "network.badge.shield.half.filled",
                title: L10n.t("等待允许透明代理网络配置", "Awaiting transparent proxy configuration permission"),
                message: L10n.t(
                    "macOS 需要你的确认以添加透明代理配置（不修改全局代理与系统路由）。",
                    "macOS requires your confirmation to add the transparent proxy configuration (without changing global proxy or system routes)."
                ),
                primaryLabel: L10n.t("继续激活", "Continue Activation"),
                primaryAction: { Task { await viewModel.installAndActivateExtension() } },
                secondaryLabel: L10n.t("重新检查", "Re-check"),
                secondaryAction: { Task { await viewModel.checkExtensionHealth() } }
            )
        case .needsRestart:
            return GuidanceBannerModel(
                tone: .amber,
                icon: "arrow.clockwise.circle",
                title: L10n.t("系统扩展需要重启后生效", "System extension requires a restart"),
                message: L10n.t(
                    "旧版本系统扩展正在等待系统卸载，请重启 macOS 或在设置页重新检查状态。",
                    "An older system extension is pending unload. Restart macOS or re-check status in Settings."
                ),
                primaryLabel: L10n.t("重新检查", "Re-check"),
                primaryAction: { Task { await viewModel.checkExtensionHealth() } },
                secondaryLabel: nil,
                secondaryAction: nil
            )
        case .missingCredentials:
            return GuidanceBannerModel(
                tone: .red,
                icon: "key.slash",
                title: L10n.t("缺少代理认证凭证", "Missing proxy credentials"),
                message: L10n.t(
                    "系统扩展内存中未持有上游代理密码，已接管连接会直接报错而不会泄漏直连。请前往代理页重新保存密码。",
                    "The system extension lacks in-memory proxy passwords; managed flows fail closed without leaking direct. Re-save passwords in Proxies."
                ),
                primaryLabel: L10n.t("前往配置凭证", "Configure Credentials"),
                primaryAction: { viewModel.selectedSection = .proxies },
                secondaryLabel: L10n.t("紧急停用", "Emergency Stop"),
                secondaryAction: { Task { await viewModel.emergencyStop() } }
            )
        case .error(let reason):
            return GuidanceBannerModel(
                tone: .red,
                icon: "exclamationmark.triangle.fill",
                title: L10n.t("透明代理扩展运行异常", "Transparent proxy extension error"),
                message: reason,
                primaryLabel: L10n.t("重新检查", "Re-check"),
                primaryAction: { Task { await viewModel.checkExtensionHealth() } },
                secondaryLabel: L10n.t("紧急停用", "Emergency Stop"),
                secondaryAction: { Task { await viewModel.emergencyStop() } }
            )
        case .activating, .stopped, .connected:
            return nil
        }
    }

    private func guidanceBannerView(_ model: GuidanceBannerModel) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: model.icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(model.tone.foregroundColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(model.title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(model.message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 10)

            HStack(spacing: 8) {
                if let secondaryLabel = model.secondaryLabel, let secondaryAction = model.secondaryAction {
                    Button(secondaryLabel, action: secondaryAction)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                if let primaryLabel = model.primaryLabel, let primaryAction = model.primaryAction {
                    Button(primaryLabel, action: primaryAction)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(viewModel.isBusyWithExtension || (viewModel.isTunnelUnexpectedlyDisconnected && viewModel.isSyncingConfig))
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(model.tone.backgroundColor)
    }

    private func inlineErrorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Color(nsColor: .systemRed))
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
            Spacer()
            Button {
                viewModel.bannerErrorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(Color(nsColor: .systemRed).opacity(0.1))
    }

    // MARK: - Whole-Window Drop Overlay

    private var wholeWindowDropOverlay: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.accentColor.opacity(0.11))
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .foregroundStyle(Color.accentColor)

            VStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.accentColor)
                        .shadow(color: Color.accentColor.opacity(0.35), radius: 14, y: 6)
                    Image(systemName: "plus")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 54, height: 54)

                Text(L10n.t("松开即可添加应用并立即分流", "Drop to add apps and route immediately"))
                    .font(.system(size: 16, weight: .semibold))

                Text(L10n.t(
                    "自动识别应用图标与路径，默认分配至「\(viewModel.defaultProxyDisplayName)」",
                    "Automatically detects app icon and path; defaults to \"\(viewModel.defaultProxyDisplayName)\""
                ))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .allowsHitTesting(false)
    }
}

// MARK: - Profile Editor Sheet

private struct ProfileEditorSheet: View {
    let mode: ProfileFormSheetMode
    @Bindable var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var ssidText: String = ""

    private var editingProfile: RoutingProfile? {
        if case .edit(let profile) = mode { return profile }
        return nil
    }

    private var parsedSSIDs: [String] {
        ssidText
            .components(separatedBy: CharacterSet(charactersIn: ",，\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(editingProfile == nil ? L10n.t("新建分流场景", "New Routing Profile") : L10n.t("编辑场景与 Wi-Fi 触发", "Edit Profile & Wi-Fi Triggers"))
                        .font(.system(size: 14.5, weight: .semibold))
                    Text(L10n.t(
                        "不同场景独立保存总开关、默认出口、应用规则与域名规则（例如「办公 / 家里 / 出差」）",
                        "Each profile stores its own master switch, default outlet, app rules, and domain rules (e.g. Office / Home / Travel)"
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

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("场景名称", "Profile Name"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField(L10n.t("例如：办公 / 家里 / 出差", "e.g. Office / Home / Travel"), text: $name)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.t("关联 Wi-Fi SSID 标签（可选）", "Associated Wi-Fi SSID Tags (Optional)"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(L10n.t("多个名称请用逗号分隔", "Separate multiple SSIDs with commas"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                    TextField(L10n.t("例如：Example-WiFi-5G, Home-WiFi", "e.g. Example-WiFi-5G, Home-WiFi"), text: $ssidText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    Text(L10n.t(
                        "用于标记该场景对应的网络环境，便于在侧边栏或菜单栏中快速辨识与手动切换场景。",
                        "Tags this profile with Wi-Fi SSID names for easy identification when switching profiles from the sidebar or menu bar."
                    ))
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(18)

            Divider()

            HStack {
                if let profile = editingProfile {
                    Button(L10n.t("删除场景", "Delete Profile"), role: .destructive) {
                        Task {
                            await viewModel.deleteProfile(profile.id)
                            dismiss()
                        }
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button(L10n.t("取消", "Cancel")) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(editingProfile == nil ? L10n.t("创建场景", "Create Profile") : L10n.t("保存", "Save")) {
                    Task {
                        if let profile = editingProfile {
                            await viewModel.updateProfile(profile.id, name: name, ssidTriggers: parsedSSIDs)
                        } else {
                            await viewModel.createProfile(name: name, ssidTriggers: parsedSSIDs)
                        }
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
        }
        .frame(width: 460)
        .onAppear {
            if let profile = editingProfile {
                name = profile.name
                ssidText = profile.ssidTriggers.joined(separator: ", ")
            } else {
                name = ""
                ssidText = ""
            }
        }
    }
}
