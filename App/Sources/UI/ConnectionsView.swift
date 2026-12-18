import OpenProxyCore
import SwiftUI

public struct ConnectionsView: View {
    @Bindable public var viewModel: AppViewModel
    @State private var showInspector = true

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            controlsBar
            Divider()

            GeometryReader { geo in
                let canShowSideInspector = showInspector && geo.size.width >= 600
                let inspectorWidth = min(272, max(220, geo.size.width * 0.31))

                HStack(spacing: 0) {
                    leftListPane
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()

                    if canShowSideInspector {
                        Divider()

                        inspectorPane
                            .frame(width: inspectorWidth)
                            .frame(maxHeight: .infinity)
                            .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
                            .clipped()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            viewModel.setConnectionsViewVisible(true)
        }
        .onDisappear {
            viewModel.setConnectionsViewVisible(false)
        }
    }

    // MARK: - Header & Controls

    private var headerBar: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(SidebarSection.connections.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Text(SidebarSection.connections.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(minWidth: 80, alignment: .leading)

            Spacer(minLength: 8)

            if viewModel.droppedEventCount > 0 {
                StatusPill(
                    L10n.t("已丢弃 \(viewModel.droppedEventCount) 条", "Dropped \(viewModel.droppedEventCount)"),
                    tone: .amber,
                    compact: true
                )
                    .fixedSize()
            }

            StatusPill(
                viewModel.isConnectionPollingPaused ? L10n.t("已暂停", "Paused") : L10n.t("实时监听", "Live"),
                tone: viewModel.isConnectionPollingPaused ? .gray : .green,
                compact: true
            )
            .fixedSize()

            Button(viewModel.isConnectionPollingPaused ? L10n.t("继续刷新", "Resume") : L10n.t("暂停刷新", "Pause")) {
                viewModel.toggleConnectionPollingPaused()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()

            Button {
                Task { await viewModel.refreshConnectionsNow() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(L10n.t("立即拉取一次快照", "Fetch snapshot now"))

            if viewModel.connectionTab == .history {
                Button(L10n.t("清空", "Clear")) {
                    Task { await viewModel.clearConnectionHistory() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(viewModel.connectionEvents.isEmpty)
            }

            Button {
                withAnimation(.easeOut(duration: 0.15)) {
                    showInspector.toggle()
                }
            } label: {
                Image(systemName: "sidebar.right")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(showInspector ? L10n.t("隐藏右侧详情面板", "Hide inspector") : L10n.t("显示右侧详情面板", "Show inspector"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var controlsBar: some View {
        HStack(spacing: 8) {
            Picker("", selection: $viewModel.connectionTab) {
                Text("\(ConnectionViewTab.active.title) (\(viewModel.activeFlows.count))").tag(ConnectionViewTab.active)
                Text("\(ConnectionViewTab.history.title) (\(viewModel.connectionEvents.count))").tag(ConnectionViewTab.history)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 204)

            if viewModel.connectionTab == .history {
                Picker("", selection: $viewModel.connectionFilter) {
                    ForEach(ConnectionEventFilter.allCases) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(minWidth: 185, maxWidth: 264)
            }

            Spacer(minLength: 6)

            if viewModel.connectionTab == .history {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    TextField(L10n.t("筛选应用 / 目标…", "Filter app / destination…"), text: $viewModel.connectionSearchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .frame(minWidth: 90, maxWidth: 180)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 1)
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
    }

    // MARK: - Left List Pane

    private var leftListPane: some View {
        VStack(spacing: 0) {
            if viewModel.connectionTab == .active {
                activeFlowsHeader
                Divider()
                if viewModel.activeFlows.isEmpty {
                    emptyListPlaceholder(
                        icon: "bolt.horizontal.circle",
                        title: L10n.t("当前没有活跃的代理连接", "No active proxied connections"),
                        subtitle: L10n.t("选中应用的 TCP / UDP 连接建立后将在此实时显示。", "TCP / UDP connections from selected apps will appear here live.")
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(viewModel.activeFlows) { flow in
                                activeFlowRow(flow)
                                Divider()
                            }
                        }
                    }
                }
            } else {
                historyEventsHeader
                Divider()
                if viewModel.filteredConnectionEvents.isEmpty {
                    emptyListPlaceholder(
                        icon: "clock.arrow.circlepath",
                        title: L10n.t("暂无匹配的历史连接事件", "No matching connection events"),
                        subtitle: L10n.t("连接事件仅驻留内存环形缓冲，不落盘数据库。", "Events live only in an in-memory ring buffer and are never written to disk.")
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(viewModel.filteredConnectionEvents) { event in
                                historyEventRow(event)
                                Divider()
                            }
                        }
                    }
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var activeFlowsHeader: some View {
        HStack(spacing: 6) {
            Text(L10n.t("开始", "Start")).frame(width: 54, alignment: .leading)
            Text(L10n.t("应用", "App")).frame(width: 72, alignment: .leading)
            Text(L10n.t("协议", "Proto")).frame(width: 36, alignment: .leading)
            Text(L10n.t("目标地址", "Destination"))
                .frame(minWidth: 90, maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
            Text(L10n.t("出口", "Outlet")).frame(width: 84, alignment: .leading)
            Text(L10n.t("流量", "Traffic")).frame(width: 62, alignment: .trailing)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.65))
    }

    private var historyEventsHeader: some View {
        HStack(spacing: 6) {
            Text(L10n.t("时间", "Time")).frame(width: 54, alignment: .leading)
            Text(L10n.t("应用", "App")).frame(width: 72, alignment: .leading)
            Text(L10n.t("协议", "Proto")).frame(width: 36, alignment: .leading)
            Text(L10n.t("目标地址", "Destination"))
                .frame(minWidth: 90, maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
            Text(L10n.t("出口", "Outlet")).frame(width: 84, alignment: .leading)
            Text(L10n.t("耗时", "Latency")).frame(width: 58, alignment: .trailing)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.65))
    }

    private func activeFlowRow(_ flow: ActiveFlowInfo) -> some View {
        let isSelected = viewModel.selectedActiveFlow?.id == flow.id
        return HStack(spacing: 6) {
            Text(FormatHelpers.timestampString(flow.startedAt))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 54, alignment: .leading)

            Text(flow.appName)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 72, alignment: .leading)
                .help(flow.appName)

            Text(flow.transport.rawValue.uppercased())
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 36, alignment: .leading)

            Text(flow.destination)
                .font(.system(size: 11.5, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minWidth: 90, maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
                .help(flow.destination)

            StatusPill(flow.outletLabel, tone: .green, compact: true)
                .frame(width: 84, alignment: .leading)

            Text("↑\(FormatHelpers.byteString(flow.bytesUp))")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 62, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.selectedActiveFlowID = flow.id
        }
    }

    private func historyEventRow(_ event: ConnectionEvent) -> some View {
        let isSelected = viewModel.selectedConnectionEvent?.id == event.id
        return HStack(spacing: 6) {
            Text(FormatHelpers.timestampString(event.timestamp))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 54, alignment: .leading)

            Text(event.appName)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 72, alignment: .leading)
                .help(event.appName)

            Text(event.transport.rawValue.uppercased())
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 36, alignment: .leading)

            Text(event.destination)
                .font(.system(size: 11.5, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minWidth: 90, maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
                .help(event.destination)

            StatusPill(event.outletLabel, tone: event.action.statusTone, compact: true)
                .frame(width: 84, alignment: .leading)

            Text(event.latencyMs.map { "\($0)ms" } ?? "—")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 58, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.selectedEventID = event.id
        }
    }

    private func emptyListPlaceholder(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 28))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    // MARK: - Right Inspector Pane

    private var inspectorPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L10n.t("连接详情", "Connection Details"))
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                if viewModel.connectionTab == .active, let flow = viewModel.selectedActiveFlow {
                    StatusPill(L10n.t("活跃中", "Active"), tone: .green, compact: true)
                        .help(flow.outletLabel)
                } else if viewModel.connectionTab == .history, let event = viewModel.selectedConnectionEvent {
                    StatusPill(event.action.displayLabel, tone: event.action.statusTone, compact: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if viewModel.connectionTab == .active {
                        if let flow = viewModel.selectedActiveFlow {
                            activeFlowInspectorContent(flow)
                        } else {
                            inspectorEmptyHint
                        }
                    } else {
                        if let event = viewModel.selectedConnectionEvent {
                            eventInspectorContent(event)
                        } else {
                            inspectorEmptyHint
                        }
                    }
                }
                .padding(14)
            }

            Divider()

            inspectorFooterActions
                .padding(12)
        }
    }

    @ViewBuilder
    private var inspectorFooterActions: some View {
        if viewModel.connectionTab == .active, let flow = viewModel.selectedActiveFlow {
            VStack(spacing: 7) {
                Button {
                    Task {
                        await viewModel.quickRouteAppToDefaultProxy(
                            appName: flow.appName,
                            processPath: flow.processPath,
                            signingIdentifier: nil
                        )
                    }
                } label: {
                    Label(L10n.t("让该应用走默认代理", "Route App via Default Proxy"), systemImage: "arrow.triangle.branch")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button(role: .destructive) {
                    Task { await viewModel.quickBlockDestination(destination: flow.destination) }
                } label: {
                    Label(L10n.t("拦截此目标域名", "Block Destination Host"), systemImage: "hand.raised")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(Color(nsColor: .systemRed))
                .controlSize(.small)

                Button {
                    viewModel.copyRedactedDiagnostics(activeFlow: flow)
                } label: {
                    Label(L10n.t("复制脱敏摘要", "Copy Redacted Summary"), systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else if viewModel.connectionTab == .history, let event = viewModel.selectedConnectionEvent {
            VStack(spacing: 7) {
                Button {
                    Task {
                        await viewModel.quickRouteAppToDefaultProxy(
                            appName: event.appName,
                            processPath: event.processPath,
                            signingIdentifier: event.signingIdentifier
                        )
                    }
                } label: {
                    Label(L10n.t("让该应用走默认代理", "Route App via Default Proxy"), systemImage: "arrow.triangle.branch")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button(role: .destructive) {
                    Task { await viewModel.quickBlockDestination(destination: event.destination) }
                } label: {
                    Label(L10n.t("拦截此目标域名", "Block Destination Host"), systemImage: "hand.raised")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(Color(nsColor: .systemRed))
                .controlSize(.small)

                Button {
                    viewModel.copyRedactedDiagnostics(event: event)
                } label: {
                    Label(L10n.t("复制脱敏诊断摘要", "Copy Redacted Diagnostics"), systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else {
            Text(L10n.t(
                "选择左侧连接可一键生成规则，或复制脱敏诊断摘要",
                "Select a connection on the left to create rules or copy redacted diagnostics"
            ))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
    }

    private func eventInspectorContent(_ event: ConnectionEvent) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            inspectorKV(L10n.t("应用名称", "Application"), value: event.appName, monospaced: false)
            inspectorKV(L10n.t("进程路径", "Process Path"), value: FormatHelpers.redactPath(event.processPath), monospaced: true)
            if let sig = event.signingIdentifier, !sig.isEmpty {
                inspectorKV(L10n.t("签名标识", "Signing ID"), value: sig, monospaced: true)
            }
            inspectorKV(L10n.t("目标地址", "Destination"), value: "\(event.transport.rawValue.uppercased()) · \(event.destination)", monospaced: true)
            inspectorKV(L10n.t("目标来源", "Destination Source"), value: destinationSourceLabel(event.destinationSource), monospaced: false)
            inspectorKV(L10n.t("网络出口", "Outlet"), value: event.outletLabel, monospaced: false)
            inspectorKV(L10n.t("命中 / 处理原因", "Match / Handling Reason"), value: event.reason, monospaced: false)

            if let failure = event.failureReason {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("失败诊断", "Failure Diagnosis"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(nsColor: .systemRed))
                    Text(failure.localizedSummary)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                    Text(failure.rawValue)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .systemRed).opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let latency = event.latencyMs {
                inspectorKV(L10n.t("握手 / 建连耗时", "Handshake / Connect Latency"), value: "\(latency) ms", monospaced: true)
            }
            inspectorKV(L10n.t("记录时间", "Recorded At"), value: FormatHelpers.timestampString(event.timestamp), monospaced: true)
        }
    }

    private func activeFlowInspectorContent(_ flow: ActiveFlowInfo) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            inspectorKV(L10n.t("应用名称", "Application"), value: flow.appName, monospaced: false)
            inspectorKV(L10n.t("进程路径", "Process Path"), value: FormatHelpers.redactPath(flow.processPath), monospaced: true)
            inspectorKV(L10n.t("目标地址", "Destination"), value: "\(flow.transport.rawValue.uppercased()) · \(flow.destination)", monospaced: true)
            inspectorKV(L10n.t("网络出口", "Outlet"), value: flow.outletLabel, monospaced: false)
            inspectorKV(L10n.t("上行流量", "Upload Traffic"), value: FormatHelpers.byteString(flow.bytesUp), monospaced: true)
            inspectorKV(L10n.t("下行流量", "Download Traffic"), value: FormatHelpers.byteString(flow.bytesDown), monospaced: true)
            inspectorKV(L10n.t("建立时间", "Started At"), value: FormatHelpers.timestampString(flow.startedAt), monospaced: true)
        }
    }

    private var inspectorEmptyHint: some View {
        Text(L10n.t(
            "点击左侧任意连接，查看进程路径、目标来源（hostname / SNI / IP）、命中或失败原因，并可一键生成代理/拦截规则或复制脱敏诊断摘要。",
            "Click any connection on the left to inspect process path, destination source (hostname / SNI / IP), match or failure reasons, create quick rules, or copy redacted diagnostics."
        ))
            .font(.system(size: 12))
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func inspectorKV(_ key: String, value: String, monospaced: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(key)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.tertiary)
            Text(value)
                .font(monospaced ? .system(size: 11.5, design: .monospaced) : .system(size: 12))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func destinationSourceLabel(_ raw: String) -> String {
        switch raw.lowercased() {
        case "remotehostname", "hostname":
            return L10n.t("系统域名（remoteHostname）", "System Hostname (remoteHostname)")
        case "tlssni", "sni":
            return L10n.t("TLS ClientHello 明文 SNI（零解密）", "TLS ClientHello Plaintext SNI (Zero-Decrypt)")
        case "httphost":
            return L10n.t("HTTP Host 请求头", "HTTP Host Header")
        case "ip", "remoteip":
            return L10n.t("IP 地址（无域名透传）", "IP Address (No Hostname)")
        default:
            return raw
        }
    }
}
