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
                }
                Text(SidebarSection.proxies.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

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
                    "添加 SOCKS5 或 HTTP CONNECT 上游代理后，可为不同应用或网站分配不同代理，并可配置主备故障转移（Failover）。首次添加代理时，已启用但仍处于「系统默认路径」的应用将自动绑定至默认代理。",
                    "Add SOCKS5 or HTTP CONNECT upstream proxies to assign per-app or per-site outlets with optional failover. When you add your first proxy, enabled apps still on System Default will bind automatically."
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
                "安全说明：所有代理密码均存放于当前用户的 macOS Keychain，并由主程序通过内存通道下发给系统扩展，绝不写入配置文件或导出 JSON。",
                "Security: Proxy passwords are stored only in your macOS Keychain and sent to the system extension strictly in memory — never written to config files or exported JSON."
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

    var body: some View {
        SectionCard {
            VStack(spacing: 0) {
                // Top Row: Identity + Badges + Actions
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(proxy.isDefault ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.1))
                        Image(systemName: proxy.proto == .socks5 ? "network" : "arrow.left.arrow.right.square")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(proxy.isDefault ? Color.accentColor : Color.secondary)
                    }
                    .frame(width: 36, height: 36)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(proxy.name)
                                .font(.system(size: 13.5, weight: .semibold))
                                .lineLimit(1)

                            if proxy.isDefault {
                                StatusPill(L10n.t("默认出口", "Default"), tone: .green, systemImage: "star.fill", compact: true)
                            }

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

                        HStack(spacing: 10) {
                            Text(verbatim: "\(proxy.host):\(proxy.port)")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.secondary)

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
                            Text(verbatim: "\(candidate.name) (\(candidate.proto.shortName) · \(candidate.host):\(candidate.port))")
                                .tag(Optional(candidate.id))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 280)
                    .disabled(candidateFallbacks.isEmpty)

                    Spacer()

                    Text(L10n.t("仅在建连/代理握手失败时尝试一次备用代理", "Tried once only on connect/handshake failure"))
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
    let mode: ProxyFormSheetMode
    @Bindable var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var proto: ProxyProtocol = .socks5
    @State private var host: String = "127.0.0.1"
    @State private var portText: String = "1080"
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var hasStoredPassword: Bool = false
    @State private var clearStoredPassword: Bool = false
    @State private var makeDefault: Bool = false
    @State private var allowPlaintextRemoteAuth: Bool = false
    @State private var fallbackProxyID: ProxyID?

    private var editingProxy: ProxyEndpoint? {
        if case .edit(let proxy) = mode { return proxy }
        return nil
    }

    private var parsedPort: UInt16? {
        let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = UInt16(trimmed), value > 0 else { return nil }
        return value
    }

    private var draftIsLoopback: Bool {
        ProxyEndpoint(name: "", proto: proto, host: host, port: parsedPort ?? 1080).isLoopbackHost
    }

    private var isNonLoopbackWithAuth: Bool {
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

    private var canSave: Bool {
        !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && parsedPort != nil
            && !needsPlaintextAuthConfirmation
            && !viewModel.isSavingProxy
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
                        "支持本机回环、局域网及远端 SOCKS5 / HTTP CONNECT 代理",
                        "Supports loopback, LAN, and remote SOCKS5 / HTTP CONNECT proxies"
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
                            TextField(L10n.t("例如：本地 SOCKS5 / 公司内网 HTTP", "e.g. Local SOCKS5 / Corporate HTTP"), text: $name)
                                .textFieldStyle(.roundedBorder)
                        }

                        GridRow {
                            fieldLabel(L10n.t("代理协议", "Protocol"))
                            HStack(spacing: 10) {
                                Picker("", selection: $proto) {
                                    Text("SOCKS5").tag(ProxyProtocol.socks5)
                                    Text("HTTP CONNECT").tag(ProxyProtocol.httpConnect)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 240)

                                StatusPill(
                                    proto == .socks5
                                        ? L10n.t("支持 TCP + UDP", "TCP + UDP")
                                        : L10n.t("仅支持 TCP", "TCP Only"),
                                    tone: proto == .socks5 ? .blue : .gray,
                                    compact: true
                                )
                            }
                        }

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
                .padding(18)
            }

            Divider()

            HStack {
                if draftIsLoopback {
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
                    Task {
                        let ok = await viewModel.saveProxy(
                            editingID: editingProxy?.id,
                            name: name,
                            proto: proto,
                            host: host,
                            port: port,
                            username: username,
                            password: password,
                            clearPassword: clearStoredPassword,
                            makeDefault: makeDefault,
                            allowPlaintextRemoteAuth: allowPlaintextRemoteAuth,
                            fallbackProxyID: fallbackProxyID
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
        .frame(width: 540, height: isNonLoopbackWithAuth ? 530 : 440)
        .onAppear {
            populateInitialFields()
        }
        .onChange(of: host) { _, _ in
            resetConsentIfEndpointChanged()
        }
        .onChange(of: portText) { _, _ in
            resetConsentIfEndpointChanged()
        }
        .onChange(of: proto) { _, _ in
            resetConsentIfEndpointChanged()
        }
    }

    private func resetConsentIfEndpointChanged() {
        guard let proxy = editingProxy else { return }
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let changed = trimmed != proxy.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            || parsedPort != proxy.port
            || proto != proxy.proto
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
            proto = .socks5
            host = "127.0.0.1"
            portText = "1080"
            username = ""
            password = ""
            hasStoredPassword = false
            clearStoredPassword = false
            makeDefault = viewModel.config.proxies.isEmpty
            allowPlaintextRemoteAuth = false
            fallbackProxyID = nil
        case .edit(let proxy):
            name = proxy.name
            proto = proxy.proto
            host = proxy.host
            portText = String(proxy.port)
            username = proxy.username ?? ""
            password = ""
            hasStoredPassword = viewModel.hasStoredPassword(for: proxy)
            clearStoredPassword = false
            makeDefault = proxy.isDefault
            allowPlaintextRemoteAuth = proxy.allowPlaintextRemoteAuth
            fallbackProxyID = proxy.fallbackProxyID
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 96, alignment: .trailing)
    }
}
