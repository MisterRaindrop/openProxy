import AppKit
import OpenProxyCore
import SwiftUI
import UniformTypeIdentifiers

public struct AppsView: View {
    @Bindable public var viewModel: AppViewModel

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    dropHintStrip

                    if let runningBanner = viewModel.recentlyAddedRunningApp {
                        runningAppRelaunchBanner(runningBanner)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    appsListCard
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
        }
        .animation(.easeOut(duration: 0.18), value: viewModel.recentlyAddedRunningApp)
        .sheet(isPresented: $viewModel.isShowingAppPicker) {
            AppPickerSheet(
                viewModel: viewModel,
                onBrowseFinderApp: { presentFinderOpenPanel(forCLI: false) },
                onBrowseCLIBinary: { presentFinderOpenPanel(forCLI: true) }
            )
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(SidebarSection.apps.title)
                    .font(.system(size: 15, weight: .semibold))
                Text(SidebarSection.apps.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                TextField(L10n.t("搜索应用或路径…", "Search apps or paths…"), text: $viewModel.appSearchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .frame(width: 155)
                if !viewModel.appSearchText.isEmpty {
                    Button {
                        viewModel.appSearchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.75), lineWidth: 1)
            )

            Button {
                viewModel.openAppPicker()
            } label: {
                Label(L10n.t("选择应用", "Add App"), systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: - Drop Hint Strip

    private var dropHintStrip: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                Image(systemName: "arrow.down.app")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("直接把 .app 应用图标或可执行文件拖到窗口里，松手立刻分流", "Drop any .app bundle or executable onto this window to route immediately"))
                    .font(.system(size: 13, weight: .semibold))
                Text(L10n.t(
                    "支持「应用程序」、自定义/隐藏目录（如 ~/.local/apps/MyTool.app）以及独立命令行二进制（curl / git / ssh 等）",
                    "Supports /Applications, custom/hidden folders (e.g. ~/.local/apps/MyTool.app), and standalone CLI binaries (curl / git / ssh)"
                ))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 6) {
                Button(L10n.t("浏览 .app…", "Browse .app…")) {
                    presentFinderOpenPanel(forCLI: false)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(L10n.t("选择 CLI 二进制…", "Select CLI Binary…")) {
                    presentFinderOpenPanel(forCLI: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [6, 4]))
                .foregroundStyle(Color(nsColor: .separatorColor))
        )
    }

    // MARK: - Running App Relaunch Hint Banner

    private func runningAppRelaunchBanner(_ app: RecentlyAddedRunningApp) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("「\(app.displayName)」正在运行 — 新连接已生效", "\"\(app.displayName)\" is running — active for new connections"))
                    .font(.system(size: 12.5, weight: .semibold))
                Text(L10n.t(
                    "已建立的老长连接仍沿用原路径；若页面或连接未切换，可安全重启该应用。",
                    "Existing long-lived connections stay on their original path; relaunch the app if traffic hasn't switched."
                ))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 8) {
                Button {
                    Task { await viewModel.relaunchRecentlyAddedApp() }
                } label: {
                    if viewModel.isRelaunchingApp {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label(L10n.t("一键重启", "Relaunch"), systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(viewModel.isRelaunchingApp)

                Button(L10n.t("知道了", "Dismiss")) {
                    viewModel.dismissRecentlyAddedBanner()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.accentColor.opacity(0.09))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
        )
    }

    // MARK: - Apps List Card

    private var appsListCard: some View {
        SectionCard(
            title: L10n.t("应用分流列表（\(viewModel.filteredAppRules.count)）", "Routed Applications (\(viewModel.filteredAppRules.count))"),
            headerTrailing: {
                Text(L10n.t("网络出口 / 协议策略", "Outlet / Protocol Policy"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        ) {
            if viewModel.filteredAppRules.isEmpty {
                emptyAppsView
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(viewModel.filteredAppRules.enumerated()), id: \.element.id) { index, rule in
                        AppRuleRowView(rule: rule, viewModel: viewModel)
                        if index < viewModel.filteredAppRules.count - 1 {
                            Divider()
                                .padding(.leading, 60)
                        }
                    }
                }
            }
        }
    }

    private var emptyAppsView: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.dashed.inset.filled")
                .font(.system(size: 28))
                .foregroundStyle(.tertiary)
            Text(
                viewModel.appSearchText.isEmpty
                    ? L10n.t("还没有配置任何分流应用", "No routed applications configured yet")
                    : L10n.t("没有找到匹配的应用", "No matching applications found")
            )
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Text(L10n.t(
                "从访达拖入任意 .app 图标，或点击右上角「+ 选择应用」从运行中应用、已安装应用或 CLI 二进制添加。",
                "Drag any .app bundle from Finder here, or click \"+ Add App\" to pick from running apps, installed apps, or CLI binaries."
            ))
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 20)
    }

    // MARK: - Finder File Picker

    private func presentFinderOpenPanel(forCLI: Bool) {
        let panel = NSOpenPanel()
        if forCLI {
            panel.title = L10n.t("选择独立命令行二进制（CLI）", "Select Standalone CLI Binary")
            panel.message = L10n.t(
                "可选择任意目录下的命令行可执行文件（例如 /opt/homebrew/bin/curl、/usr/bin/ssh 或自编译二进制）",
                "Choose any command-line executable (e.g. /opt/homebrew/bin/curl, /usr/bin/ssh, or custom binaries)"
            )
            panel.prompt = L10n.t("添加二进制", "Add Binary")
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = true
            panel.showsHiddenFiles = true
            panel.treatsFilePackagesAsDirectories = true
            panel.allowedContentTypes = []

            let fm = FileManager.default
            if fm.fileExists(atPath: "/opt/homebrew/bin") {
                panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true)
            } else if fm.fileExists(atPath: "/usr/local/bin") {
                panel.directoryURL = URL(fileURLWithPath: "/usr/local/bin", isDirectory: true)
            } else {
                panel.directoryURL = fm.homeDirectoryForCurrentUser
            }
        } else {
            panel.title = L10n.t("选择要分流的应用", "Select Applications to Route")
            panel.message = L10n.t(
                "可选择任意目录（含隐藏目录）下的 .app 应用包或独立可执行文件",
                "Choose .app bundles or executables from any folder (including hidden directories)"
            )
            panel.prompt = L10n.t("添加应用", "Add App")
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = true
            panel.showsHiddenFiles = true
            panel.treatsFilePackagesAsDirectories = false
            panel.allowedContentTypes = [.application, .unixExecutable]
            panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        }

        if panel.runModal() == .OK, !panel.urls.isEmpty {
            let urls = panel.urls
            Task {
                await viewModel.importApplications(from: urls)
            }
        }
    }
}

// MARK: - Single App Rule Row

private struct AppRuleRowView: View {
    let rule: AppRule
    let viewModel: AppViewModel

    @State private var isHovered = false

    private var isExecutableOnly: Bool {
        if case .executablePath = rule.target { return true }
        return false
    }

    private var selectedProxy: ProxyEndpoint? {
        viewModel.selectedProxy(for: rule.outlet)
    }

    private var hasMissingProxyReference: Bool {
        if case .proxy(let id) = rule.outlet {
            return viewModel.config.proxy(id: id) == nil
        }
        return false
    }

    private var showsHTTPUDPWarning: Bool {
        rule.protocolPolicy == .tcpAndUDP && selectedProxy?.proto == .httpConnect
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                AppIconView(filePath: rule.iconLookupPath, fallbackLabel: rule.displayName, size: 34)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(rule.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)

                        if isExecutableOnly {
                            StatusPill(L10n.t("CLI 二进制", "CLI Binary"), tone: .purple, compact: true)
                        } else if rule.isCustomPath {
                            StatusPill(L10n.t("自定义路径", "Custom Path"), tone: .blue, compact: true)
                        }

                        if !rule.isEnabled {
                            StatusPill(L10n.t("已暂停", "Paused"), tone: .gray, compact: true)
                        }
                    }

                    Text(rule.displayPath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(rule.displayPath)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Multi-Proxy + System Default + Block Outlet Picker
                Picker(
                    "",
                    selection: Binding<Outlet>(
                        get: { rule.outlet },
                        set: { newOutlet in
                            Task { await viewModel.setRuleOutlet(rule.id, outlet: newOutlet) }
                        }
                    )
                ) {
                    if hasMissingProxyReference {
                        Text(L10n.t("已删除代理（请重选）", "Deleted Proxy (Re-select)")).tag(rule.outlet)
                    }
                    ForEach(viewModel.config.proxies) { proxy in
                        Text(proxyOptionLabel(proxy))
                            .tag(Outlet.proxy(proxy.id))
                    }
                    Divider()
                    Text(L10n.t("系统默认路径", "System Default")).tag(Outlet.systemDefault)
                    Text(L10n.t("拦截 (Block)", "Block")).tag(Outlet.reject)
                }
                .labelsHidden()
                .frame(width: 176)

                // Per-App Protocol Policy Picker
                Picker(
                    "",
                    selection: Binding<ProtocolPolicy>(
                        get: { rule.protocolPolicy },
                        set: { newPolicy in
                            Task { await viewModel.setRuleProtocolPolicy(rule.id, policy: newPolicy) }
                        }
                    )
                ) {
                    ForEach(ProtocolPolicy.allCases, id: \.self) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
                .labelsHidden()
                .frame(width: 174)
                .disabled(rule.outlet == .systemDefault)
                .help(rule.protocolPolicy.summaryDescription)

                HStack(spacing: 8) {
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
                    .controlSize(.small)
                    .labelsHidden()

                    Button {
                        Task { await viewModel.removeRule(rule.id) }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isHovered ? Color(nsColor: .systemRed) : Color.secondary)
                            .frame(width: 24, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isHovered ? Color(nsColor: .systemRed).opacity(0.1) : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("移除 \(rule.displayName)", "Remove \(rule.displayName)"))
                }
            }

            if showsHTTPUDPWarning {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: .systemOrange))
                    Text(L10n.t(
                        "所选代理「\(selectedProxy?.name ?? "")」为 HTTP CONNECT，不支持 UDP 中继；UDP 连接将被拒绝。建议切换为 SOCKS5 代理，或改用「仅 TCP」/「QUIC → TCP」。",
                        "\"\(selectedProxy?.name ?? "")\" uses HTTP CONNECT and does not support UDP relay; UDP flows will be rejected. Switch to SOCKS5 or choose TCP Only / QUIC → TCP."
                    ))
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: .systemOrange))
                }
                .padding(.leading, 46)
                .padding(.trailing, 8)
                .padding(.vertical, 4)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(isHovered ? Color.primary.opacity(0.03) : Color.clear)
        .onHover { hovering in
            isHovered = hovering
        }
    }

    private func proxyOptionLabel(_ proxy: ProxyEndpoint) -> String {
        let suffix = proxy.isDefault ? L10n.t(" · 默认", " · Default") : ""
        return L10n.t(
            "代理 · \(proxy.name) (\(proxy.proto.shortName)\(suffix))",
            "Proxy · \(proxy.name) (\(proxy.proto.shortName)\(suffix))"
        )
    }
}

// MARK: - App Picker Sheet (4 Sources: Running / Installed / Finder .app / CLI Binary)

private struct AppPickerSheet: View {
    enum SourceTab: String, CaseIterable, Identifiable {
        case running
        case installed
        case finder
        case cli

        var id: String { rawValue }

        @MainActor
        var title: String {
            switch self {
            case .running: return L10n.t("正在运行", "Running")
            case .installed: return L10n.t("已安装", "Installed")
            case .finder: return L10n.t("访达 (.app)", "Finder (.app)")
            case .cli: return L10n.t("命令行 (CLI)", "CLI Binary")
            }
        }
    }

    @Bindable var viewModel: AppViewModel
    let onBrowseFinderApp: () -> Void
    let onBrowseCLIBinary: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: SourceTab = .running
    @State private var query = ""

    private var displayedApps: [DiscoveredApp] {
        let base = selectedTab == .running ? viewModel.runningApps : viewModel.installedApps
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return base }
        return base.filter { app in
            app.displayName.lowercased().contains(trimmed)
                || (app.bundlePath?.lowercased().contains(trimmed) ?? false)
                || app.executablePath.lowercased().contains(trimmed)
                || (app.bundleIdentifier?.lowercased().contains(trimmed) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("选择要分流的应用程序或 CLI 二进制", "Select an Application or CLI Binary to Route"))
                        .font(.system(size: 14.5, weight: .semibold))
                    Text(L10n.t(
                        "支持运行中的应用（含包外/隐藏目录）、已安装应用、访达 .app 以及独立命令行可执行文件",
                        "Supports running apps (including custom/hidden paths), installed apps, Finder .app bundles, and CLI binaries"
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

            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    Picker("", selection: $selectedTab) {
                        ForEach(SourceTab.allCases) { tab in
                            Text(tab.title).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if selectedTab == .running || selectedTab == .installed {
                        Button {
                            Task { await viewModel.refreshAppCatalog() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(L10n.t("刷新应用列表", "Refresh app list"))
                    }
                }

                if selectedTab == .running || selectedTab == .installed {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.tertiary)
                        TextField(L10n.t("按名称、路径或 Bundle ID 筛选…", "Filter by name, path, or Bundle ID…"), text: $query)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.75), lineWidth: 1)
                    )
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Group {
                if selectedTab == .finder {
                    finderTabContent
                } else if selectedTab == .cli {
                    cliBinaryTabContent
                } else if viewModel.isLoadingAppCatalog && displayedApps.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text(L10n.t("正在扫描应用程序…", "Scanning applications…"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if displayedApps.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "app.dashed")
                            .font(.system(size: 26))
                            .foregroundStyle(.tertiary)
                        Text(L10n.t("未找到符合条件的应用", "No matching applications found"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(displayedApps) { app in
                                pickerAppRow(app)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack {
                Text(L10n.t("提示：也可随时把访达里的 .app 或二进制直接拖进主窗口", "Tip: You can also drop any .app or binary directly onto the main window"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(L10n.t("关闭", "Close")) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
        }
        .frame(width: 580, height: 480)
    }

    private var finderTabContent: some View {
        VStack(spacing: 14) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 36))
                .foregroundStyle(Color.accentColor)

            Text(L10n.t("从访达任意位置选择 .app 应用", "Choose an .app Bundle from Finder"))
                .font(.system(size: 14, weight: .semibold))

            Text(L10n.t(
                "支持隐藏目录（例如 ~/.local/apps/MyTool.app）、自定义安装目录及独立 .app 应用包。访达面板已默认开启显示隐藏文件。",
                "Supports hidden folders (e.g. ~/.local/apps/MyTool.app), custom install paths, and standalone .app bundles. Hidden files are shown automatically."
            ))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)

            Button {
                dismiss()
                DispatchQueue.main.async {
                    onBrowseFinderApp()
                }
            } label: {
                Label(L10n.t("打开访达浏览 .app…", "Browse .app in Finder…"), systemImage: "folder")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var cliBinaryTabContent: some View {
        VStack(spacing: 14) {
            Image(systemName: "terminal.fill")
                .font(.system(size: 36))
                .foregroundStyle(Color(nsColor: .systemPurple))

            Text(L10n.t("选择独立命令行二进制（CLI）", "Select a Standalone CLI Binary"))
                .font(.system(size: 14, weight: .semibold))

            Text(L10n.t(
                "不限制 .app 扩展名，可直接选择 Homebrew 工具、系统工具或自编译可执行文件（例如 /opt/homebrew/bin/curl、git、node、python3 或 ~/.local/bin 下的二进制），按精确规范化路径透明接管其连接。",
                "No .app extension required. Pick Homebrew tools, system binaries, or custom executables (e.g. /opt/homebrew/bin/curl, git, node, python3, or ~/.local/bin) to route by exact normalized path."
            ))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            Button {
                dismiss()
                DispatchQueue.main.async {
                    onBrowseCLIBinary()
                }
            } label: {
                Label(L10n.t("选择独立命令行二进制…", "Choose CLI Binary…"), systemImage: "doc.badge.gearshape")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func pickerAppRow(_ app: DiscoveredApp) -> some View {
        let alreadyAdded = viewModel.isAlreadyConfigured(app)
        return HStack(spacing: 10) {
            AppIconView(filePath: app.bundlePath ?? app.executablePath, fallbackLabel: app.displayName, size: 30)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(app.displayName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)

                    if app.isRunning {
                        StatusPill(L10n.t("运行中", "Running"), tone: .green, compact: true)
                    }
                    if app.isCustomPath {
                        StatusPill(L10n.t("包外 / 自定义路径", "Custom Path"), tone: .blue, compact: true)
                    }
                    if app.isTranslocated {
                        StatusPill("Translocated", tone: .amber, compact: true)
                    }
                }

                Text(FormatHelpers.redactPath(app.bundlePath ?? app.executablePath))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Button(alreadyAdded ? L10n.t("重新启用", "Re-enable") : L10n.t("添加", "Add")) {
                Task {
                    await viewModel.addDiscoveredApp(app)
                    dismiss()
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
        )
    }
}
