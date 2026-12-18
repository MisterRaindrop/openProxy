import OpenProxyCore
import SwiftUI

public struct RulesView: View {
    @Bindable public var viewModel: AppViewModel

    // Dry-Run state
    @State private var dryRunSelectedAppID: RuleID?
    @State private var dryRunCustomAppName: String = "Safari"
    @State private var dryRunTargetInput: String = "chatgpt.com:443"
    @State private var dryRunTransport: TransportProtocol = .tcp
    @State private var dryRunResult: DryRunResult?
    @State private var dryRunError: String?

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    dryRunCard
                    domainRulesListCard
                    sniCapabilityHintStrip
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
        }
        .sheet(item: $viewModel.domainRuleSheetMode) { mode in
            DomainRuleEditorSheet(mode: mode, viewModel: viewModel)
        }
        .onAppear {
            if dryRunSelectedAppID == nil, let firstApp = viewModel.config.appRules.first {
                dryRunSelectedAppID = firstApp.id
            }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(SidebarSection.rules.title)
                        .font(.system(size: 15, weight: .semibold))
                    StatusPill(
                        L10n.t("\(viewModel.config.domainRules.count) 条规则", "\(viewModel.config.domainRules.count) Rules"),
                        tone: .blue,
                        compact: true
                    )
                    StatusPill(
                        L10n.t("TLS SNI 零解密", "Zero-Decrypt TLS SNI"),
                        tone: .purple,
                        systemImage: "lock.shield",
                        compact: true
                    )
                }
                Text(SidebarSection.rules.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                viewModel.domainRuleSheetMode = .add
            } label: {
                Label(L10n.t("新增规则", "Add Rule"), systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: - Offline Dry-Run Evaluator Card

    private var dryRunCard: some View {
        SectionCard(
            title: L10n.t("离线规则试算（Dry-Run）", "Offline Rule Dry-Run"),
            subtitle: L10n.t(
                "输入应用、目标主机:端口与协议，离线预演真实路由决策（不发起网络连接）",
                "Enter an app, destination host:port, and protocol to preview routing decisions offline (no network requests)"
            ),
            headerTrailing: {
                StatusPill(L10n.t("实时评估当前配置", "Live Config Evaluation"), tone: .green, compact: true)
            }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    // App Picker
                    Picker(L10n.t("应用", "App"), selection: $dryRunSelectedAppID) {
                        Text(L10n.t("未纳管 / 自定义应用", "Unmanaged / Custom App")).tag(RuleID?.none)
                        if !viewModel.config.appRules.isEmpty {
                            Divider()
                            ForEach(viewModel.config.appRules) { app in
                                Text(app.displayName).tag(Optional(app.id))
                            }
                        }
                    }
                    .labelsHidden()
                    .frame(width: 172)

                    if dryRunSelectedAppID == nil {
                        TextField(L10n.t("应用名", "App Name"), text: $dryRunCustomAppName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 110)
                    }

                    // Host:Port Input
                    TextField(L10n.t("目标主机:端口（如 chatgpt.com:443）", "Host:Port (e.g. chatgpt.com:443)"), text: $dryRunTargetInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .onSubmit { runDryRun() }

                    // Transport Picker
                    Picker("", selection: $dryRunTransport) {
                        Text("TCP").tag(TransportProtocol.tcp)
                        Text("UDP").tag(TransportProtocol.udp)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 106)

                    Button {
                        runDryRun()
                    } label: {
                        Label(L10n.t("试算", "Evaluate"), systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                }

                if let dryRunError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(Color(nsColor: .systemRed))
                        Text(dryRunError)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(nsColor: .systemRed))
                    }
                }

                if let result = dryRunResult {
                    dryRunResultView(result)
                }
            }
            .padding(14)
        }
    }

    private func dryRunResultView(_ result: DryRunResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StatusPill(result.decision.verdict.displayLabel, tone: result.decision.verdict.statusTone, compact: true)

                Text(L10n.t("出口：\(localizedDryRunOutletLabel(result))", "Outlet: \(localizedDryRunOutletLabel(result))"))
                    .font(.system(size: 12.5, weight: .semibold))

                Spacer()

                if let ruleName = result.decision.matchedRuleName, !ruleName.isEmpty {
                    StatusPill(L10n.t("命中：\(ruleName)", "Matched: \(ruleName)"), tone: .blue, compact: true)
                }

                StatusPill(result.destinationScope.displayName, tone: .gray, compact: true)
            }

            Text(localizedDryRunExplanation(result))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if result.unknownHostnameCaveat {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: .systemOrange))
                        .padding(.top, 1)
                    Text(L10n.t(
                        "未知域名提示：若真实运行时连接仅给出裸 IP 且不含明文 TLS SNI / HTTP Host（如 QUIC 或自定义加密协议），域名规则可能无法命中，将回落至应用默认出口。",
                        "Hostname caveat: If a real connection only provides a bare IP without plaintext TLS SNI / HTTP Host (such as QUIC or custom encrypted protocols), domain rules may not match and traffic falls back to the app's default outlet."
                    ))
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: .systemOrange))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(result.decision.verdict.statusTone.backgroundColor.opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(result.decision.verdict.statusTone.foregroundColor.opacity(0.28), lineWidth: 1)
        )
    }

    private func localizedDryRunOutletLabel(_ result: DryRunResult) -> String {
        switch result.decision.verdict {
        case .passthrough:
            return L10n.t("系统默认路径", "System Default")
        case .reject:
            return L10n.t("拦截 (Block)", "Block")
        case .relay(let proxyID, _):
            return viewModel.outletLabel(for: .proxy(proxyID))
        case .inspectSNI(let fallback, _):
            let fbLabel = viewModel.outletLabel(for: fallback)
            return L10n.t("待识别域名（回退至 \(fbLabel)）", "Pending SNI (Fallback: \(fbLabel))")
        }
    }

    private func localizedDryRunExplanation(_ result: DryRunResult) -> String {
        guard LanguageManager.shared.isEnglish else {
            return result.decision.explanation
        }
        switch result.decision.verdict {
        case .passthrough(let reason):
            return reason.localizedDescription
        case .reject(_, let reason):
            return reason.localizedSummary
        case .relay(let proxyID, _):
            let proxyName = viewModel.outletLabel(for: .proxy(proxyID))
            if let ruleName = result.decision.matchedRuleName, !ruleName.isEmpty {
                return "Matched rule \"\(ruleName)\"; routing via \"\(proxyName)\"."
            }
            return "Routing via proxy \"\(proxyName)\"."
        case .inspectSNI(let fallback, _):
            return "No hostname yet; will peek plaintext TLS SNI / HTTP Host without decryption, falling back to \"\(viewModel.outletLabel(for: fallback))\"."
        }
    }

    private func runDryRun() {
        dryRunError = nil
        guard let (host, port) = parseHostAndPort(dryRunTargetInput) else {
            dryRunError = L10n.t(
                "请输入有效的目标主机与端口（例如 chatgpt.com:443 或 192.168.1.1:80）",
                "Enter a valid destination host and port (e.g. chatgpt.com:443 or 192.168.1.1:80)"
            )
            dryRunResult = nil
            return
        }

        let appName: String
        let execPath: String?
        let signingID: String?

        if let appID = dryRunSelectedAppID, let appRule = viewModel.config.appRules.first(where: { $0.id == appID }) {
            appName = appRule.displayName
            signingID = appRule.signingIdentifier
            switch appRule.target {
            case .bundlePrefix(let bundlePath, _, _):
                let norm = PathNormalizer.normalize(bundlePath, resolveSymlinks: false)
                execPath = "\(norm)/Contents/MacOS/\(appRule.displayName)"
            case .executablePath(let path, _):
                execPath = path
            case .signingIdentifier:
                execPath = nil
            }
        } else {
            let trimmedName = dryRunCustomAppName.trimmingCharacters(in: .whitespacesAndNewlines)
            appName = trimmedName.isEmpty ? "Unknown" : trimmedName
            execPath = nil
            signingID = nil
        }

        let request = DryRunRequest(
            appName: appName,
            executablePath: execPath,
            signingIdentifier: signingID,
            host: host,
            port: port,
            transport: dryRunTransport
        )
        dryRunResult = viewModel.evaluateDryRun(request: request)
    }

    private func parseHostAndPort(_ input: String) -> (String, UInt16)? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Handle bracketed IPv6: [2001:db8::1]:443 or [2001:db8::1]
        if trimmed.hasPrefix("[") {
            guard let closeIdx = trimmed.firstIndex(of: "]") else { return nil }
            let start = trimmed.index(after: trimmed.startIndex)
            let host = String(trimmed[start..<closeIdx])
            guard !host.isEmpty else { return nil }
            let afterBracket = trimmed.index(after: closeIdx)
            if afterBracket == trimmed.endIndex {
                return (host, 443)
            }
            let suffix = trimmed[afterBracket...]
            guard suffix.hasPrefix(":"), let port = UInt16(suffix.dropFirst()), port > 0 else {
                return nil
            }
            return (host, port)
        }

        // Single colon -> host:port
        let colons = trimmed.filter { $0 == ":" }.count
        if colons == 1, let idx = trimmed.lastIndex(of: ":") {
            let host = String(trimmed[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let portStr = String(trimmed[trimmed.index(after: idx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty, let port = UInt16(portStr), port > 0 else { return nil }
            return (host, port)
        }

        // Bare hostname or bare IPv6 without explicit port -> default 443
        return (trimmed, 443)
    }

    // MARK: - Ordered Domain / IP / Port Rules List

    private var domainRulesListCard: some View {
        SectionCard(
            title: L10n.t("有序域名 / IP / 端口规则（自上而下优先匹配）", "Ordered Domain / IP / Port Rules (Top-to-Bottom)"),
            subtitle: L10n.t(
                "命中的第一条启用规则生效，优先于「应用」页的默认出口；未命中则自动回落至应用规则",
                "First matching enabled rule wins ahead of per-app defaults; unmatched flows fall back to the app rule"
            ),
            headerTrailing: {
                Text(L10n.t("优先级 / 匹配目标 / 出口", "Priority / Pattern / Outlet"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        ) {
            if viewModel.config.domainRules.isEmpty {
                emptyRulesView
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(viewModel.config.domainRules.enumerated()), id: \.element.id) { index, rule in
                        DomainRuleRowView(
                            index: index,
                            totalCount: viewModel.config.domainRules.count,
                            rule: rule,
                            viewModel: viewModel,
                            onEdit: { viewModel.domainRuleSheetMode = .edit(rule) }
                        )
                        if index < viewModel.config.domainRules.count - 1 {
                            Divider()
                                .padding(.leading, 48)
                        }
                    }
                }
            }
        }
    }

    private var emptyRulesView: some View {
        VStack(spacing: 10) {
            Image(systemName: "list.bullet.rectangle")
                .font(.system(size: 28))
                .foregroundStyle(.tertiary)
            Text(L10n.t("尚未添加任何域名 / IP / 端口规则", "No Domain / IP / Port Rules Yet"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Text(L10n.t(
                "例如为 Safari 添加 *.chatgpt.com → 代理 A、*.github.com → 代理 B，或拦截指定广告/遥测域名，实现同一浏览器不同网站走不同代理。",
                "For example, route *.chatgpt.com → Proxy A and *.github.com → Proxy B inside Safari, or block ad/telemetry domains."
            ))
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Button {
                viewModel.domainRuleSheetMode = .add
            } label: {
                Label(L10n.t("新增第一条规则", "Add First Rule"), systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 20)
    }

    // MARK: - TLS SNI Capability Hint

    private var sniCapabilityHintStrip: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "safari")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(nsColor: .systemPurple))
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("同一浏览器不同网站走不同代理（零解密 TLS SNI）", "Per-Site Routing in One Browser (Zero-Decryption TLS SNI)"))
                    .font(.system(size: 12, weight: .semibold))
                Text(L10n.t(
                    "OpenProxy 不安装根证书、不解密 HTTPS 内容。当系统未提供域名时，扩展会在 2 秒 / 4 KiB 边界内读取首包明文 TLS ClientHello SNI 或 HTTP Host 匹配规则，再将原始首包完整回放给目标代理。",
                    "OpenProxy never installs root CAs or decrypts HTTPS. When macOS doesn't supply a hostname, the extension peeks the initial plaintext TLS ClientHello SNI or HTTP Host within 2s / 4 KiB and replays the exact bytes to the selected proxy."
                ))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(nsColor: .systemPurple).opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color(nsColor: .systemPurple).opacity(0.22), lineWidth: 1)
        )
    }
}

// MARK: - Single Domain Rule Row

private struct DomainRuleRowView: View {
    let index: Int
    let totalCount: Int
    let rule: DomainRule
    let viewModel: AppViewModel
    let onEdit: () -> Void

    @State private var isHovered = false

    private var outletTone: StatusTone {
        switch rule.outlet {
        case .proxy: return .green
        case .systemDefault: return .gray
        case .reject: return .red
        }
    }

    private var formattedPorts: String? {
        guard !rule.ports.isEmpty else { return nil }
        return ":" + rule.ports.map(String.init).joined(separator: ",")
    }

    var body: some View {
        HStack(spacing: 10) {
            // Order badge + Up/Down controls
            HStack(spacing: 3) {
                Text("#\(index + 1)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .frame(width: 24, alignment: .leading)

                VStack(spacing: 1) {
                    Button {
                        Task { await viewModel.moveDomainRule(id: rule.id, direction: -1) }
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 18, height: 13)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(index == 0 ? Color.secondary.opacity(0.3) : Color.secondary)
                    .disabled(index == 0)
                    .help(L10n.t("上移优先级", "Move priority up"))

                    Button {
                        Task { await viewModel.moveDomainRule(id: rule.id, direction: 1) }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 18, height: 13)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(index >= totalCount - 1 ? Color.secondary.opacity(0.3) : Color.secondary)
                    .disabled(index >= totalCount - 1)
                    .help(L10n.t("下移优先级", "Move priority down"))
                }
            }

            // Rule info
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(rule.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)

                    StatusPill(
                        viewModel.appRuleName(for: rule.appRuleID),
                        tone: rule.appRuleID == nil ? .gray : .blue,
                        compact: true
                    )

                    StatusPill(rule.transport.shortLabel, tone: .gray, compact: true)

                    if !rule.isEnabled {
                        StatusPill(L10n.t("已停用", "Disabled"), tone: .gray, compact: true)
                    }
                }

                HStack(spacing: 6) {
                    Text(rule.hostPatterns.joined(separator: ", "))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let portsText = formattedPorts {
                        Text(portsText)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(rule.isEnabled ? 1.0 : 0.55)

            StatusPill(viewModel.outletLabel(for: rule.outlet), tone: outletTone, compact: true)

            HStack(spacing: 6) {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { rule.isEnabled },
                        set: { enabled in
                            Task { await viewModel.setDomainRuleEnabled(rule.id, enabled: enabled) }
                        }
                    )
                )
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()

                Button(L10n.t("编辑", "Edit"), action: onEdit)
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                Button {
                    Task { await viewModel.deleteDomainRule(rule.id) }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(isHovered ? Color(nsColor: .systemRed) : Color.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(L10n.t("删除规则「\(rule.name)」", "Delete rule \"\(rule.name)\""))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(isHovered ? Color.primary.opacity(0.03) : Color.clear)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Add / Edit Domain Rule Sheet

private struct DomainRuleEditorSheet: View {
    let mode: DomainRuleFormSheetMode
    @Bindable var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var appRuleID: RuleID?
    @State private var patternsText: String = ""
    @State private var portsText: String = ""
    @State private var transport: RuleTransportFilter = .any
    @State private var outlet: Outlet = .systemDefault
    @State private var isEnabled: Bool = true
    @State private var validationError: String?

    private var editingRule: DomainRule? {
        if case .edit(let rule) = mode { return rule }
        return nil
    }

    private var parsedPatterns: [String] {
        patternsText
            .components(separatedBy: CharacterSet(charactersIn: ",，\n "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(editingRule == nil ? L10n.t("新增域名 / IP / 端口规则", "Add Domain / IP / Port Rule") : L10n.t("编辑规则", "Edit Rule"))
                        .font(.system(size: 14.5, weight: .semibold))
                    Text(L10n.t(
                        "支持通配符域名（*.chatgpt.com）、精确域名与 IPv4 / IPv6 CIDR（如 192.168.0.0/16）",
                        "Supports wildcard domains (*.chatgpt.com), exact domains, and IPv4 / IPv6 CIDRs (e.g. 192.168.0.0/16)"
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
                            fieldLabel(L10n.t("规则名称", "Rule Name"))
                            TextField(L10n.t("留空将按首个域名自动命名", "Leave blank to name after first pattern"), text: $name)
                                .textFieldStyle(.roundedBorder)
                        }

                        GridRow {
                            fieldLabel(L10n.t("作用应用", "Scope App"))
                            Picker("", selection: $appRuleID) {
                                Text(L10n.t("所有应用", "All Apps")).tag(RuleID?.none)
                                if !viewModel.config.appRules.isEmpty {
                                    Divider()
                                    ForEach(viewModel.config.appRules) { app in
                                        Text(app.displayName).tag(Optional(app.id))
                                    }
                                }
                            }
                            .labelsHidden()
                        }

                        GridRow {
                            fieldLabel(L10n.t("目标出口", "Outlet"))
                            Picker("", selection: $outlet) {
                                ForEach(viewModel.config.proxies) { proxy in
                                    Text(L10n.t(
                                        "代理 · \(proxy.name) (\(proxy.proto.shortName))",
                                        "Proxy · \(proxy.name) (\(proxy.proto.shortName))"
                                    ))
                                        .tag(Outlet.proxy(proxy.id))
                                }
                                if !viewModel.config.proxies.isEmpty {
                                    Divider()
                                }
                                Text(L10n.t("系统默认路径", "System Default")).tag(Outlet.systemDefault)
                                Text(L10n.t("拦截 (Block)", "Block")).tag(Outlet.reject)
                            }
                            .labelsHidden()
                        }

                        GridRow {
                            fieldLabel(L10n.t("传输协议", "Transport"))
                            Picker("", selection: $transport) {
                                ForEach(RuleTransportFilter.allCases, id: \.self) { filter in
                                    Text(filter.displayName).tag(filter)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }

                        GridRow {
                            fieldLabel(L10n.t("目标端口", "Ports"))
                            TextField(L10n.t("可选，逗号分隔（例如 443, 8443；留空匹配任意端口）", "Optional, comma-separated (e.g. 443, 8443; blank = any)"), text: $portsText)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(L10n.t("域名 / 通配符 / CIDR 列表", "Domains / Wildcards / CIDRs"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(L10n.t("支持换行或逗号分隔", "Newline or comma separated"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                        }

                        TextEditor(text: $patternsText)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(height: 92)
                            .padding(6)
                            .background(Color(nsColor: .textBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.75), lineWidth: 1)
                            )

                        Text(L10n.t(
                            "示例：*.chatgpt.com、openai.com、10.20.0.0/16、fd00::/8",
                            "Examples: *.chatgpt.com, openai.com, 10.20.0.0/16, fd00::/8"
                        ))
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }

                    Toggle(L10n.t("保存后立即启用此规则", "Enable this rule immediately upon saving"), isOn: $isEnabled)
                        .toggleStyle(.checkbox)

                    if let validationError {
                        Text(validationError)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(nsColor: .systemRed))
                    }
                }
                .padding(18)
            }

            Divider()

            HStack {
                Text(L10n.t(
                    "选择浏览器应用并配置域名规则即可实现同浏览器分站代理（TLS SNI）",
                    "Scope a domain rule to a browser for per-site routing via TLS SNI"
                ))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(L10n.t("取消", "Cancel")) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(editingRule == nil ? L10n.t("添加规则", "Add Rule") : L10n.t("保存更改", "Save Changes")) {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(parsedPatterns.isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
        }
        .frame(width: 560, height: 485)
        .onAppear {
            populateFields()
        }
    }

    private func populateFields() {
        switch mode {
        case .add:
            name = ""
            appRuleID = nil
            patternsText = ""
            portsText = ""
            transport = .any
            outlet = viewModel.config.defaultProxy.map { .proxy($0.id) } ?? .systemDefault
            isEnabled = true
        case .edit(let rule):
            name = rule.name
            appRuleID = rule.appRuleID
            patternsText = rule.hostPatterns.joined(separator: "\n")
            portsText = rule.ports.map(String.init).joined(separator: ", ")
            transport = rule.transport
            outlet = rule.outlet
            isEnabled = rule.isEnabled
        }
    }

    private func submit() {
        validationError = nil
        let patterns = parsedPatterns
        guard !patterns.isEmpty else {
            validationError = L10n.t("请至少填写一个域名、通配符或 CIDR", "Enter at least one domain, wildcard, or CIDR")
            return
        }

        let trimmedPorts = portsText.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedPorts: [UInt16] = []
        if !trimmedPorts.isEmpty {
            let tokens = trimmedPorts
                .components(separatedBy: CharacterSet(charactersIn: ",， "))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            for token in tokens {
                guard let port = UInt16(token), port > 0 else {
                    validationError = L10n.t(
                        "端口「\(token)」无效，请填写 1–65535 之间的数字",
                        "Invalid port \"\(token)\". Enter a number between 1 and 65535."
                    )
                    return
                }
                if !parsedPorts.contains(port) {
                    parsedPorts.append(port)
                }
            }
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? patterns[0] : trimmedName

        let rule = DomainRule(
            id: editingRule?.id ?? UUID(),
            name: resolvedName,
            appRuleID: appRuleID,
            hostPatterns: patterns,
            ports: parsedPorts,
            transport: transport,
            outlet: outlet,
            isEnabled: isEnabled
        )

        Task {
            await viewModel.saveDomainRule(rule)
            dismiss()
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 86, alignment: .trailing)
    }
}
