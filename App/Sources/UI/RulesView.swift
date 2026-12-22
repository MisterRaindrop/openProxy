import AppKit
import OpenProxyCore
import SwiftUI
import UniformTypeIdentifiers

public struct RulesView: View {
    @Bindable public var viewModel: AppViewModel

    // Dry-Run state
    @State private var dryRunSelectedAppID: RuleID?
    @State private var dryRunCustomAppName: String = "Safari"
    @State private var dryRunTargetInput: String = "api.example.com:443"
    @State private var dryRunTransport: TransportProtocol = .tcp
    @State private var dryRunResult: DryRunResult?
    @State private var dryRunError: String?
    @State private var isShowingImportSheet = false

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
        .sheet(isPresented: $isShowingImportSheet) {
            DomainRuleImportSheet(viewModel: viewModel)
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
                presentExportRulesPanel()
            } label: {
                Label(L10n.t("导出规则", "Export"), systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(viewModel.config.domainRules.isEmpty)
            .help(L10n.t("将当前域名规则导出为不含密钥的便携 JSON 规则包", "Export current domain rules as a portable JSON rule pack (no secrets)"))

            Button {
                isShowingImportSheet = true
            } label: {
                Label(L10n.t("导入规则", "Import Rules"), systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .help(L10n.t("从 JSON 文件或剪贴板导入规则（支持 AI 生成的规则包，可预览并绑定出口）", "Import rules from a JSON file or clipboard (supports AI-generated packs with live preview and outlet binding)"))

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
                    TextField(L10n.t("目标主机:端口（如 api.example.com:443）", "Host:Port (e.g. api.example.com:443)"), text: $dryRunTargetInput)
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
                "请输入有效的目标主机与端口（例如 api.example.com:443 或 192.168.1.1:80）",
                "Enter a valid destination host and port (e.g. api.example.com:443 or 192.168.1.1:80)"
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
                "例如为 Safari 添加 *.example.com → 代理 A、*.example.org → 代理 B，或拦截指定遥测域名，实现同一浏览器不同网站走不同代理。",
                "For example, route *.example.com → Proxy A and *.example.org → Proxy B inside Safari, or block telemetry domains."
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

    private func presentExportRulesPanel() {
        let panel = NSSavePanel()
        panel.title = L10n.t("导出域名规则包（JSON）", "Export Domain Rule Pack (JSON)")
        panel.message = L10n.t(
            "导出的规则包包含规则名称、域名和网段（不含密钥、UUID 与代理真实地址，代理将自动替换为 proxy-1 等匿名别名）。分享前请确认不含私人域名。",
            "Exported rule packs include rule names, domains, and CIDRs (secrets, UUIDs, and raw proxy hosts are replaced with anonymous aliases like proxy-1). Review before sharing publicly."
        )
        panel.nameFieldStringValue = "openproxy-rules.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try viewModel.exportDomainRulesJSON()
            try data.write(to: url, options: .atomic)
            viewModel.showToast(L10n.t(
                "已导出 \(viewModel.config.domainRules.count) 条规则至 \(url.lastPathComponent)",
                "Exported \(viewModel.config.domainRules.count) rule(s) to \(url.lastPathComponent)"
            ))
        } catch let packError as DomainRulePackError {
            viewModel.showToast(packError.localizedDescription(isEnglish: LanguageManager.shared.isEnglish))
        } catch {
            viewModel.showToast(L10n.t(
                "导出规则失败：\(error.localizedDescription)",
                "Failed to export rules: \(error.localizedDescription)"
            ))
        }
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
                        viewModel.appScopeLabel(for: rule.appRuleIDs),
                        tone: rule.isGlobalScope ? .gray : .blue,
                        compact: true
                    )
                    .help(
                        rule.appRuleIDs.count > 1
                            ? viewModel.appRuleNames(for: rule.appRuleIDs).joined(separator: L10n.t("、", ", "))
                            : ""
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
    @State private var scopeAllApps: Bool = true
    @State private var selectedAppRuleIDs: Set<RuleID> = []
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
                        "支持通配符域名（*.example.com）、精确域名与 IPv4 / IPv6 CIDR（如 192.168.0.0/16）",
                        "Supports wildcard domains (*.example.com), exact domains, and IPv4 / IPv6 CIDRs (e.g. 192.168.0.0/16)"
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
                            fieldLabel(L10n.t("作用应用", "Scope Apps"))
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    Picker("", selection: $scopeAllApps) {
                                        Text(L10n.t("所有应用（全局）", "All Apps (Global)")).tag(true)
                                        Text(L10n.t("指定应用（可多选）", "Selected Apps (Multi)")).tag(false)
                                    }
                                    .pickerStyle(.segmented)
                                    .labelsHidden()

                                    if !scopeAllApps && !viewModel.config.appRules.isEmpty {
                                        StatusPill(
                                            L10n.t("已选 \(selectedAppRuleIDs.count) 个", "\(selectedAppRuleIDs.count) selected"),
                                            tone: selectedAppRuleIDs.isEmpty ? .amber : .blue,
                                            compact: true
                                        )
                                    }
                                }

                                if !scopeAllApps {
                                    if viewModel.config.appRules.isEmpty {
                                        Text(L10n.t(
                                            "尚未添加任何应用，请先在「应用」页添加应用，或切换为「所有应用」。",
                                            "No apps configured yet. Add apps in the Apps tab or switch to All Apps."
                                        ))
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                    } else {
                                        VStack(alignment: .leading, spacing: 6) {
                                            HStack(spacing: 8) {
                                                Text(L10n.t("勾选一个或多个应用（命中任一应用即生效）", "Check one or more apps (matches any checked app)"))
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(.secondary)
                                                Spacer()
                                                Button(L10n.t("全选", "All")) {
                                                    selectedAppRuleIDs = Set(viewModel.config.appRules.map(\.id))
                                                }
                                                .buttonStyle(.plain)
                                                .font(.system(size: 10.5, weight: .medium))
                                                .foregroundStyle(Color.accentColor)
                                                Button(L10n.t("清空", "None")) {
                                                    selectedAppRuleIDs.removeAll()
                                                }
                                                .buttonStyle(.plain)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.secondary)
                                            }

                                            ScrollView {
                                                LazyVGrid(
                                                    columns: [GridItem(.adaptive(minimum: 155), spacing: 6)],
                                                    alignment: .leading,
                                                    spacing: 6
                                                ) {
                                                    ForEach(viewModel.config.appRules) { app in
                                                        let checked = selectedAppRuleIDs.contains(app.id)
                                                        Button {
                                                            if checked {
                                                                selectedAppRuleIDs.remove(app.id)
                                                            } else {
                                                                selectedAppRuleIDs.insert(app.id)
                                                            }
                                                        } label: {
                                                            HStack(spacing: 6) {
                                                                Image(systemName: checked ? "checkmark.square.fill" : "square")
                                                                    .font(.system(size: 12))
                                                                    .foregroundStyle(checked ? Color.accentColor : Color.secondary)
                                                                AppIconView(
                                                                    filePath: app.displayPath,
                                                                    fallbackLabel: app.displayName,
                                                                    size: 16
                                                                )
                                                                Text(app.displayName)
                                                                    .font(.system(size: 11.5, weight: checked ? .medium : .regular))
                                                                    .foregroundStyle(.primary)
                                                                    .lineLimit(1)
                                                                Spacer(minLength: 0)
                                                            }
                                                            .padding(.horizontal, 8)
                                                            .padding(.vertical, 5)
                                                            .background(checked ? Color.accentColor.opacity(0.1) : Color(nsColor: .textBackgroundColor).opacity(0.8))
                                                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                                            .overlay(
                                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                                    .strokeBorder(
                                                                        checked ? Color.accentColor.opacity(0.45) : Color(nsColor: .separatorColor).opacity(0.45),
                                                                        lineWidth: 1
                                                                    )
                                                            )
                                                        }
                                                        .buttonStyle(.plain)
                                                    }
                                                }
                                            }
                                            .frame(maxHeight: 110)
                                        }
                                        .padding(8)
                                        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
                                        )
                                    }
                                }
                            }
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
                            "示例：*.example.com、api.example.org、10.20.0.0/16、fd00::/8",
                            "Examples: *.example.com, api.example.org, 10.20.0.0/16, fd00::/8"
                        ))
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }

                    if parsedPatterns.contains(where: DomainPatternMatcher.isBroadCIDR) {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color(nsColor: .systemOrange))
                            Text(L10n.t(
                                "注意：包含全网段 CIDR（0.0.0.0/0 或 ::/0），将匹配所有公网 IP 目标。",
                                "Notice: Contains a catch-all CIDR (0.0.0.0/0 or ::/0) matching all public IP destinations."
                            ))
                            .font(.system(size: 11))
                            .foregroundStyle(Color(nsColor: .systemOrange))
                        }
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
        .frame(width: 580, height: scopeAllApps ? 495 : 610)
        .onAppear {
            populateFields()
        }
    }

    private func populateFields() {
        switch mode {
        case .add:
            name = ""
            scopeAllApps = true
            selectedAppRuleIDs = []
            patternsText = ""
            portsText = ""
            transport = .any
            outlet = viewModel.config.defaultProxy.map { .proxy($0.id) } ?? .systemDefault
            isEnabled = true
        case .edit(let rule):
            name = rule.name
            scopeAllApps = rule.isGlobalScope
            selectedAppRuleIDs = Set(rule.appRuleIDs)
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
        if let invalid = patterns.first(where: { !DomainPatternMatcher.isValidPattern($0) }) {
            validationError = L10n.t(
                "模式「\(invalid)」无效，请填写有效的域名、通配符（*.example.com）或 IP/CIDR",
                "Invalid pattern \"\(invalid)\". Enter a valid domain, wildcard (*.example.com), or IP/CIDR."
            )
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

        let resolvedAppRuleIDs: [RuleID]
        if scopeAllApps {
            resolvedAppRuleIDs = []
        } else {
            let ordered = viewModel.config.appRules.map(\.id).filter { selectedAppRuleIDs.contains($0) }
            guard !ordered.isEmpty else {
                validationError = L10n.t(
                    "请至少勾选一个作用应用，或切换为「所有应用（全局）」",
                    "Select at least one app, or switch to All Apps (Global)."
                )
                return
            }
            resolvedAppRuleIDs = ordered
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? patterns[0] : trimmedName

        let rule = DomainRule(
            id: editingRule?.id ?? UUID(),
            name: resolvedName,
            appRuleIDs: resolvedAppRuleIDs,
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

// MARK: - Domain Rule Import Sheet (JSON File or AI-Generated Paste)

private struct DomainRuleImportSheet: View {
    let viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var rawJSONText: String = ""
    @State private var loadedFileName: String?
    @State private var parsedEntries: [DomainRulePackEntry] = []
    @State private var parseError: String?
    @State private var submitError: String?
    @State private var isParsing = false

    @State private var selectedEntryIDs: Set<UUID> = []
    @State private var outletByEntryID: [UUID: Outlet] = [:]
    @State private var appScopeByEntryID: [UUID: ResolvedAppScope] = [:]
    @State private var insertAtTopByEntryID: [UUID: Bool] = [:]
    @State private var expandedEntryIDs: Set<UUID> = []
    @State private var conflictMode: DomainRuleImportConflictMode = .addAsNew

    @State private var previewRevision: UInt64 = 0
    @State private var previewActiveProfileID: UUID?
    @State private var parseGeneration: UInt64 = 0
    @State private var suppressNextOnChangeParse = false
    @State private var parseTask: Task<Void, Never>?
    @State private var promptResetTask: Task<Void, Never>?
    @State private var isImporting = false
    @State private var copiedPromptBanner = false

    private var selectedEntries: [DomainRulePackEntry] {
        parsedEntries.filter { selectedEntryIDs.contains($0.id) }
    }

    private var unresolvedOutletCount: Int {
        selectedEntries.filter { outletByEntryID[$0.id] == nil }.count
    }

    private var unresolvedAppScopeCount: Int {
        selectedEntries.filter { entry in
            if case .needsBinding = (appScopeByEntryID[entry.id] ?? .global) { return true }
            return false
        }.count
    }

    private var isPreviewStale: Bool {
        !parsedEntries.isEmpty && (
            previewRevision != viewModel.config.revision
            || previewActiveProfileID != viewModel.config.activeProfileID
        )
    }

    private var currentPreviewPlan: DomainRuleMergePlanResult? {
        guard !selectedEntries.isEmpty, unresolvedOutletCount == 0, unresolvedAppScopeCount == 0 else {
            return nil
        }
        let items = buildImportItems()
        return DomainRuleMergePlanner.plan(
            existing: viewModel.config.domainRules,
            incoming: items,
            conflictMode: conflictMode
        )
    }

    private var canSubmit: Bool {
        parseError == nil
            && !isParsing
            && !isImporting
            && !isPreviewStale
            && !selectedEntries.isEmpty
            && unresolvedOutletCount == 0
            && unresolvedAppScopeCount == 0
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("导入分流规则（JSON / AI 生成）", "Import Routing Rules (JSON / AI-Generated)"))
                        .font(.system(size: 15, weight: .semibold))
                    Text(L10n.t(
                        "选择本地 .json 规则文件（≤ 512 KB），或直接粘贴任意 AI 按格式生成的 JSON；导入前可核对每条规则、应用作用域与出口",
                        "Choose a local .json file (≤ 512 KB) or paste JSON from any AI assistant. Verify patterns, app scopes, and outlets before applying."
                    ))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.t("关闭", "Close")) { dismiss() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Action Toolbar: Pick File / Paste / Copy AI Prompt
                    HStack(spacing: 8) {
                        Button {
                            chooseJSONFile()
                        } label: {
                            Label(L10n.t("选择 JSON 文件…", "Choose JSON File…"), systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isImporting)

                        Button {
                            pasteFromClipboard()
                        } label: {
                            Label(L10n.t("粘贴剪贴板", "Paste Clipboard"), systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isImporting)

                        Button {
                            copyAIPromptToClipboard()
                        } label: {
                            Label(
                                copiedPromptBanner
                                    ? L10n.t("已复制 AI 提示词", "Prompt Copied")
                                    : L10n.t("复制 AI 生成提示词", "Copy AI Prompt"),
                                systemImage: copiedPromptBanner ? "checkmark" : "sparkles"
                            )
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(L10n.t(
                            "复制标准 OpenProxy 规则 JSON 格式提示词，发给任意 AI 即可自动生成可导入的规则",
                            "Copies the OpenProxy rule JSON schema prompt so any AI can generate valid importable rules"
                        ))

                        Spacer()

                        if let loadedFileName {
                            StatusPill(loadedFileName, tone: .blue, systemImage: "doc.text", compact: true)
                        }
                        if !rawJSONText.isEmpty || parseError != nil {
                            Button(L10n.t("清空", "Clear")) {
                                rawJSONText = ""
                                loadedFileName = nil
                                clearParsedState(error: nil)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        }
                    }

                    // JSON Input Area
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(L10n.t("规则 JSON 内容（支持自动剥离 Markdown ```json 代码块）", "Rule JSON Input (auto-strips Markdown ```json fences)"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if isParsing {
                                HStack(spacing: 5) {
                                    ProgressView().controlSize(.mini)
                                    Text(L10n.t("解析校验中…", "Validating…"))
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                            } else if !parsedEntries.isEmpty {
                                StatusPill(
                                    L10n.t("已校验 \(parsedEntries.count) 条规则", "Validated \(parsedEntries.count) rule(s)"),
                                    tone: .green,
                                    systemImage: "checkmark.circle.fill",
                                    compact: true
                                )
                            }
                        }

                        ZStack(alignment: .topLeading) {
                            TextEditor(text: $rawJSONText)
                                .font(.system(size: 11.5, design: .monospaced))
                                .scrollContentBackground(.hidden)
                                .padding(8)
                                .frame(height: parsedEntries.isEmpty ? 150 : 96)
                                .background(Color(nsColor: .textBackgroundColor))
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(
                                            parseError != nil
                                                ? Color(nsColor: .systemRed).opacity(0.6)
                                                : Color(nsColor: .separatorColor).opacity(0.6),
                                            lineWidth: 1
                                        )
                                )
                                .onChange(of: rawJSONText) { _, newValue in
                                    if suppressNextOnChangeParse {
                                        suppressNextOnChangeParse = false
                                        return
                                    }
                                    scheduleReparse(text: newValue, debounceMs: 250)
                                }

                            if rawJSONText.isEmpty {
                                Text(L10n.t(
                                    "点击上方「选择 JSON 文件…」，或点「复制 AI 生成提示词」让 AI 帮你生成规则后直接粘贴到这里…",
                                    "Click \"Choose JSON File…\", or copy the AI prompt above to generate rules and paste the JSON here…"
                                ))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 12)
                                .allowsHitTesting(false)
                            }
                        }

                        if let parseError {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Color(nsColor: .systemRed))
                                    .padding(.top, 1)
                                Text(parseError)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Color(nsColor: .systemRed))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        if let submitError {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "xmark.octagon.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Color(nsColor: .systemRed))
                                    .padding(.top, 1)
                                Text(submitError)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Color(nsColor: .systemRed))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(nsColor: .systemRed).opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                    }

                    // Stale Preview Banner
                    if isPreviewStale {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                                .foregroundStyle(Color(nsColor: .systemOrange))
                            Text(L10n.t(
                                "预览期间配置或活动场景已变更，请刷新预览后再导入。",
                                "Configuration or active profile changed while previewing. Refresh before importing."
                            ))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            Spacer()
                            Button(L10n.t("刷新预览", "Refresh")) {
                                submitError = nil
                                scheduleReparse(text: rawJSONText, debounceMs: 0)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        .padding(9)
                        .background(Color(nsColor: .systemOrange).opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    // Parsed Preview & Binding Controls
                    if !parsedEntries.isEmpty {
                        Divider()

                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                Text(L10n.t("同名策略", "Conflicts"))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)

                                Picker("", selection: $conflictMode) {
                                    Text(L10n.t("独立新增（推荐）", "Add as New (Safe)")).tag(DomainRuleImportConflictMode.addAsNew)
                                    Text(L10n.t("仅合并兼容项", "Merge Compatible")).tag(DomainRuleImportConflictMode.mergeCompatible)
                                    Text(L10n.t("替换同名规则", "Replace Same-Name")).tag(DomainRuleImportConflictMode.replaceExisting)
                                }
                                .labelsHidden()
                                .frame(width: 168)

                                Menu {
                                    Button(L10n.t("全部设为：系统默认路径（直连）", "Set All: System Default (Direct)")) {
                                        applyBatchOutlet(.systemDefault)
                                    }
                                    if !viewModel.config.proxies.isEmpty {
                                        Divider()
                                        ForEach(viewModel.config.proxies) { proxy in
                                            Button(L10n.t("全部设为：\(proxy.name)", "Set All: \(proxy.name)")) {
                                                applyBatchOutlet(.proxy(proxy.id))
                                            }
                                        }
                                    }
                                    Divider()
                                    Button(L10n.t("全部设为：拦截 (Block)", "Set All: Block")) {
                                        applyBatchOutlet(.reject)
                                    }
                                } label: {
                                    Label(L10n.t("批量指定出口", "Batch Outlet"), systemImage: "arrow.triangle.branch")
                                }
                                .controlSize(.small)

                                Menu {
                                    Button(L10n.t("全部设为：所有应用（全局）", "Set All: All Apps (Global)")) {
                                        applyBatchAppScope(.global)
                                    }
                                    if !viewModel.config.appRules.isEmpty {
                                        Divider()
                                        ForEach(viewModel.config.appRules) { app in
                                            Button(L10n.t("全部设为：仅 \(app.displayName)", "Set All: \(app.displayName) Only")) {
                                                applyBatchAppScope(.resolved([app.id]))
                                            }
                                        }
                                    }
                                } label: {
                                    Label(L10n.t("批量指定应用", "Batch Scope"), systemImage: "app.badge")
                                }
                                .controlSize(.small)

                                Spacer()
                            }

                            if !viewModel.config.isMasterEnabled {
                                HStack(spacing: 6) {
                                    Image(systemName: "pause.circle")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                    Text(L10n.t(
                                        "提示：当前代理总开关处于暂停状态，导入不会自动开启总开关。",
                                        "Note: The master switch is paused; importing saves rules without enabling the proxy."
                                    ))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                        let plan = currentPreviewPlan

                        // Per-Rule Preview Cards (LazyVStack for smooth rendering of large rule packs)
                        LazyVStack(spacing: 8) {
                            ForEach(parsedEntries) { entry in
                                importPreviewRow(entry, plannedOutcome: plan?.itemOutcomes[entry.id])
                            }
                        }
                    }
                }
                .padding(18)
            }

            Divider()

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t(
                        "已选中 \(selectedEntries.count) / \(parsedEntries.count) 条规则",
                        "\(selectedEntries.count) of \(parsedEntries.count) rule(s) selected"
                    ))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                    if unresolvedOutletCount > 0 || unresolvedAppScopeCount > 0 {
                        Text(L10n.t(
                            "尚有 \(unresolvedOutletCount) 条待选出口、\(unresolvedAppScopeCount) 条待绑定应用，请先完成选择",
                            "\(unresolvedOutletCount) unbound outlet(s) and \(unresolvedAppScopeCount) unbound app scope(s) require selection"
                        ))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(nsColor: .systemOrange))
                    }
                }

                Spacer()

                Button(L10n.t("取消", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)

                Button {
                    applyImport()
                } label: {
                    if isImporting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(
                            L10n.t("导入并应用 (\(selectedEntries.count))", "Import & Apply (\(selectedEntries.count))"),
                            systemImage: "checkmark.circle.fill"
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
        }
        .frame(width: 710, height: 620)
        .onDisappear {
            parseTask?.cancel()
            promptResetTask?.cancel()
        }
    }

    private func importPreviewRow(
        _ entry: DomainRulePackEntry,
        plannedOutcome: DomainRuleImportItemOutcome?
    ) -> some View {
        let isSelected = selectedEntryIDs.contains(entry.id)
        let isTop = insertAtTopByEntryID[entry.id] ?? (entry.priority == .top)
        let isExpanded = expandedEntryIDs.contains(entry.id)
        let resolvedOutlet = outletByEntryID[entry.id]
        let scopeState = appScopeByEntryID[entry.id] ?? .global

        let outletBinding = Binding<Outlet?>(
            get: { resolvedOutlet },
            set: { newOutlet in
                if let newOutlet {
                    outletByEntryID[entry.id] = newOutlet
                } else {
                    outletByEntryID.removeValue(forKey: entry.id)
                }
            }
        )

        let scopeMenuLabel: String = {
            switch scopeState {
            case .global:
                return L10n.t("所有应用", "All Apps")
            case .resolved(let ids):
                return viewModel.appScopeLabel(for: ids)
            case .needsBinding(_, let unresolved):
                let joined = unresolved.joined(separator: ",")
                return L10n.t("⚠ 待绑定(\(joined))", "⚠ Bind (\(joined))")
            }
        }()

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { selectedEntryIDs.contains(entry.id) },
                        set: { checked in
                            if checked {
                                selectedEntryIDs.insert(entry.id)
                            } else {
                                selectedEntryIDs.remove(entry.id)
                            }
                        }
                    )
                )
                .toggleStyle(.checkbox)
                .labelsHidden()

                Text(entry.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)

                StatusPill(
                    L10n.t("\(entry.hostPatterns.count) 项", "\(entry.hostPatterns.count)"),
                    tone: .gray,
                    compact: true
                )

                StatusPill(entry.transport.displayName, tone: .gray, compact: true)

                if !entry.isEnabled {
                    StatusPill(L10n.t("停用", "Disabled"), tone: .gray, compact: true)
                }

                if entry.hasBroadCIDR {
                    StatusPill(L10n.t("含全网段 /0", "Broad /0 CIDR"), tone: .amber, compact: true)
                }

                if let outcome = plannedOutcome {
                    switch outcome {
                    case .addNew:
                        EmptyView()
                    case .mergeCompatible:
                        StatusPill(L10n.t("兼容合并", "Merge"), tone: .blue, compact: true)
                    case .replaceExisting:
                        StatusPill(L10n.t("将替换同名", "Replace"), tone: .amber, compact: true)
                    case .incompatibleNameConflict:
                        StatusPill(L10n.t("同名不兼容·独立新增", "Conflict · Add New"), tone: .purple, compact: true)
                    }
                }

                Spacer(minLength: 4)

                Toggle(
                    L10n.t("置顶", "Top"),
                    isOn: Binding(
                        get: { isTop },
                        set: { insertAtTopByEntryID[entry.id] = $0 }
                    )
                )
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                .help(L10n.t("勾选后将插入规则列表最顶部，优先匹配", "Insert at the top of the rules list for highest priority"))

                // Per-rule multi-app scope Menu (supports selecting 1 or more apps, or All Apps)
                Menu {
                    Button {
                        appScopeByEntryID[entry.id] = .global
                    } label: {
                        HStack {
                            Text(L10n.t("所有应用（全局）", "All Apps (Global)"))
                            if case .global = scopeState {
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    if !viewModel.config.appRules.isEmpty {
                        Divider()
                        ForEach(viewModel.config.appRules) { app in
                            let isChecked = scopeState.resolvedAppRuleIDs.contains(app.id)
                            Button {
                                toggleImportAppScope(app.id, for: entry.id)
                            } label: {
                                HStack {
                                    Text(verbatim: app.displayName)
                                    if isChecked {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(scopeMenuLabel)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 11.5))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .frame(width: 132)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                scopeState.isUnbound
                                    ? Color(nsColor: .systemOrange).opacity(0.75)
                                    : Color(nsColor: .separatorColor).opacity(0.6),
                                lineWidth: 1
                            )
                    )
                }
                .menuStyle(.borderlessButton)
                .frame(width: 132)

                // Per-rule Outlet Picker (flags unbound hints instead of silently falling back)
                Picker("", selection: outletBinding) {
                    if resolvedOutlet == nil {
                        let hintText = entry.outletHint ?? "defaultProxy"
                        Text(L10n.t("⚠ 待选出口(\(hintText))", "⚠ Pick Outlet (\(hintText))")).tag(Outlet?.none)
                        Divider()
                    }
                    Text(L10n.t("系统默认（直连）", "System Default")).tag(Optional(Outlet.systemDefault))
                    if !viewModel.config.proxies.isEmpty {
                        Divider()
                        ForEach(viewModel.config.proxies) { proxy in
                            Text(verbatim: proxy.name).tag(Optional(Outlet.proxy(proxy.id)))
                        }
                    }
                    Divider()
                    Text(L10n.t("拦截 (Block)", "Block")).tag(Optional(Outlet.reject))
                }
                .labelsHidden()
                .frame(width: 162)
            }

            HStack(alignment: .top, spacing: 8) {
                let previewText = isExpanded
                    ? entry.hostPatterns.joined(separator: ", ")
                    : (entry.hostPatterns.prefix(6).joined(separator: ", ") + (entry.hostPatterns.count > 6 ? ", …" : ""))
                Text(previewText)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(isExpanded ? nil : 1)
                    .fixedSize(horizontal: false, vertical: isExpanded)

                if entry.hostPatterns.count > 6 {
                    Button(isExpanded ? L10n.t("收起", "Less") : L10n.t("展开全部", "All")) {
                        if isExpanded {
                            expandedEntryIDs.remove(entry.id)
                        } else {
                            expandedEntryIDs.insert(entry.id)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                }

                if !entry.ports.isEmpty {
                    Text(L10n.t(
                        "端口：\(entry.ports.map(String.init).joined(separator: ", "))",
                        "Ports: \(entry.ports.map(String.init).joined(separator: ", "))"
                    ))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                }
            }
            .padding(.leading, 24)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(isSelected ? Color.accentColor.opacity(0.06) : Color(nsColor: .controlBackgroundColor).opacity(0.42))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    (isSelected && (resolvedOutlet == nil || { if case .needsBinding = scopeState { return true }; return false }()))
                        ? Color(nsColor: .systemOrange).opacity(0.65)
                        : (isSelected ? Color.accentColor.opacity(0.38) : Color(nsColor: .separatorColor).opacity(0.4)),
                    lineWidth: 1
                )
        )
    }

    private func clearParsedState(error: String?) {
        parseTask?.cancel()
        isParsing = false
        parsedEntries = []
        selectedEntryIDs = []
        outletByEntryID = [:]
        appScopeByEntryID = [:]
        insertAtTopByEntryID = [:]
        expandedEntryIDs = []
        parseError = error
        submitError = nil
    }

    private func chooseJSONFile() {
        let panel = NSOpenPanel()
        panel.title = L10n.t("选择 OpenProxy 规则 JSON 文件", "Choose OpenProxy Rules JSON File")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        parseTask?.cancel()
        isParsing = true
        submitError = nil
        let isEnglish = LanguageManager.shared.isEnglish

        parseTask = Task {
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try BoundedFileReader.read(url: url, maxBytes: DomainRulePackCodec.maxPayloadBytes)
                }.value
                guard !Task.isCancelled else { return }
                guard let text = String(data: data, encoding: .utf8) else {
                    clearParsedState(error: L10n.t("文件不是有效的 UTF-8 文本", "File is not valid UTF-8 text"))
                    return
                }
                loadedFileName = url.lastPathComponent
                if rawJSONText != text {
                    suppressNextOnChangeParse = true
                    rawJSONText = text
                }
                scheduleReparse(text: text, debounceMs: 0)
            } catch let packError as DomainRulePackError {
                guard !Task.isCancelled else { return }
                loadedFileName = nil
                clearParsedState(error: packError.localizedDescription(isEnglish: isEnglish))
            } catch {
                guard !Task.isCancelled else { return }
                loadedFileName = nil
                clearParsedState(error: L10n.t(
                    "读取文件失败：\(error.localizedDescription)",
                    "Failed to read file: \(error.localizedDescription)"
                ))
            }
        }
    }

    private func pasteFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            clearParsedState(error: L10n.t("剪贴板为空，没有可粘贴的文本", "Clipboard is empty"))
            return
        }
        guard text.utf8.count <= DomainRulePackCodec.maxPayloadBytes else {
            let err = DomainRulePackError.payloadTooLarge(maxBytes: DomainRulePackCodec.maxPayloadBytes)
            clearParsedState(error: err.localizedDescription(isEnglish: LanguageManager.shared.isEnglish))
            return
        }
        loadedFileName = nil
        if rawJSONText != text {
            suppressNextOnChangeParse = true
            rawJSONText = text
        }
        scheduleReparse(text: text, debounceMs: 0)
    }

    private func copyAIPromptToClipboard() {
        let prompt = DomainRulePackCodec.aiPromptTemplate(isEnglish: LanguageManager.shared.isEnglish)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
        copiedPromptBanner = true
        viewModel.showToast(L10n.t(
            "已复制 AI 规则生成提示词，发给任意 AI 后粘贴结果即可导入",
            "Copied AI rule prompt — send it to any AI and paste the generated JSON here"
        ))
        promptResetTask?.cancel()
        promptResetTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            copiedPromptBanner = false
        }
    }

    private func scheduleReparse(text: String, debounceMs: Int) {
        parseTask?.cancel()
        submitError = nil

        let trimmedEmpty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard !trimmedEmpty else {
            clearParsedState(error: nil)
            return
        }

        if text.utf8.count > DomainRulePackCodec.maxPayloadBytes {
            let err = DomainRulePackError.payloadTooLarge(maxBytes: DomainRulePackCodec.maxPayloadBytes)
            clearParsedState(error: err.localizedDescription(isEnglish: LanguageManager.shared.isEnglish))
            return
        }

        parseGeneration &+= 1
        let gen = parseGeneration
        let isEnglish = LanguageManager.shared.isEnglish
        isParsing = true

        parseTask = Task {
            if debounceMs > 0 {
                try? await Task.sleep(for: .milliseconds(debounceMs))
            }
            guard !Task.isCancelled else { return }
            let result: Result<[DomainRulePackEntry], Error> = await Task.detached(priority: .userInitiated) {
                Result { try DomainRulePackCodec.decode(from: text) }
            }.value
            guard !Task.isCancelled, gen == parseGeneration else { return }
            isParsing = false

            switch result {
            case .success(let entries):
                parsedEntries = entries
                parseError = nil
                previewRevision = viewModel.config.revision
                previewActiveProfileID = viewModel.config.activeProfileID
                selectedEntryIDs = Set(entries.map(\.id))
                expandedEntryIDs = []
                var nextOutlets: [UUID: Outlet] = [:]
                var nextScopes: [UUID: ResolvedAppScope] = [:]
                var nextTop: [UUID: Bool] = [:]
                for entry in entries {
                    if case .resolved(let outlet) = DomainRulePackCodec.resolveOutletHint(
                        entry.outletHint,
                        proxies: viewModel.config.proxies,
                        defaultProxyID: viewModel.config.defaultProxy?.id
                    ) {
                        nextOutlets[entry.id] = outlet
                    }
                    nextScopes[entry.id] = DomainRulePackCodec.resolveAppScopes(
                        entry.appScopes,
                        appRules: viewModel.config.appRules
                    )
                    nextTop[entry.id] = (entry.priority == .top)
                }
                outletByEntryID = nextOutlets
                appScopeByEntryID = nextScopes
                insertAtTopByEntryID = nextTop
            case .failure(let error):
                let message: String
                if let packError = error as? DomainRulePackError {
                    message = packError.localizedDescription(isEnglish: isEnglish)
                } else {
                    message = error.localizedDescription
                }
                clearParsedState(error: message)
            }
        }
    }

    private func applyBatchOutlet(_ outlet: Outlet) {
        for entry in parsedEntries where selectedEntryIDs.contains(entry.id) {
            outletByEntryID[entry.id] = outlet
        }
    }

    private func applyBatchAppScope(_ scope: ResolvedAppScope) {
        for entry in parsedEntries where selectedEntryIDs.contains(entry.id) {
            appScopeByEntryID[entry.id] = scope
        }
    }

    private func toggleImportAppScope(_ appID: RuleID, for entryID: UUID) {
        let current = appScopeByEntryID[entryID] ?? .global
        var ids = current.resolvedAppRuleIDs
        if let idx = ids.firstIndex(of: appID) {
            ids.remove(at: idx)
        } else {
            ids.append(appID)
        }
        let ordered = viewModel.config.appRules.map(\.id).filter { ids.contains($0) }
        appScopeByEntryID[entryID] = ordered.isEmpty ? .global : .resolved(ordered)
    }

    private func buildImportItems() -> [DomainRuleImportPlanItem] {
        selectedEntries.compactMap { entry in
            guard let outlet = outletByEntryID[entry.id] else { return nil }
            let scope = appScopeByEntryID[entry.id] ?? .global
            if case .needsBinding = scope { return nil }
            let isTop = insertAtTopByEntryID[entry.id] ?? (entry.priority == .top)
            return DomainRuleImportPlanItem(
                entry: entry,
                outlet: outlet,
                appRuleIDs: scope.resolvedAppRuleIDs,
                insertAtTop: isTop
            )
        }
    }

    private func applyImport() {
        let items = buildImportItems()
        guard !items.isEmpty, items.count == selectedEntries.count else { return }
        isImporting = true
        submitError = nil
        Task {
            let outcome = await viewModel.importDomainRules(
                items,
                conflictMode: conflictMode,
                expectedRevision: previewRevision,
                expectedActiveProfileID: previewActiveProfileID
            )
            isImporting = false
            switch outcome {
            case .applied:
                dismiss()
            case .savedPendingSync(_, _, _, let reason):
                submitError = reason
            case .failed(let reason):
                submitError = reason
            }
        }
    }
}
