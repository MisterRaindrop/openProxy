import Foundation

public struct ResolvedUpstreamEndpoint: Sendable, Equatable, Hashable {
    public let ip: String
    public let port: UInt16

    public init(ip: String, port: UInt16) {
        self.ip = ip
        self.port = port
    }
}

public struct CompiledRoutingSnapshot: Sendable {
    public let config: RoutingConfig
    public let selfSigningIdentifiers: Set<String>
    public let selfBundlePrefixes: [String]
    /// Legacy all-port bypass. Use `dynamicUpstreamEndpoints` for resolved proxy addresses.
    public let dynamicUpstreamIPs: Set<String>

    let localProxyTargets: [CompiledAppTarget]
    let upstreamEndpoints: Set<DialTarget>
    fileprivate let rules: [(target: CompiledAppTarget, rule: AppRule)]
    fileprivate let domainRules: [CompiledDomainRule]
    fileprivate let proxies: [ProxyID: (proto: ProxyProtocol, authAllowed: Bool)]

    public init(
        config: RoutingConfig,
        selfSigningIdentifiers: Set<String> = [],
        selfBundlePrefixes: [String] = [],
        dynamicUpstreamIPs: Set<String> = [],
        dynamicUpstreamEndpoints: Set<ResolvedUpstreamEndpoint> = []
    ) {
        self.config = config
        self.selfSigningIdentifiers = selfSigningIdentifiers
        self.selfBundlePrefixes = selfBundlePrefixes.map {
            PathNormalizer.normalizeBundlePrefix($0, resolveSymlinks: false).lowercased()
        }.filter { !$0.isEmpty }
        self.dynamicUpstreamIPs = Set(dynamicUpstreamIPs.compactMap { DestinationClassifier.parseIP($0)?.ip })
        localProxyTargets = config.bypassedLocalProxyTargets.map(CompiledAppTarget.init)
        upstreamEndpoints = HardBypassFilter.upstreamEndpoints(config.proxies, resolved: dynamicUpstreamEndpoints)
        rules = config.appRules.filter(\.isEnabled).map { (CompiledAppTarget($0.target), $0) }
        domainRules = config.domainRules.compactMap(CompiledDomainRule.init)

        // Keep the first endpoint for each ID, consistent with RoutingConfig.proxy(id:).
        var endpoints = [ProxyID: (ProxyProtocol, Bool)]()
        for proxy in config.proxies where endpoints[proxy.id] == nil {
            let host = proxy.host.trimmingCharacters(in: .whitespacesAndNewlines)
            let allowed = !proxy.requiresAuth || proxy.allowPlaintextRemoteAuth
                || DestinationClassifier.dnsKey(host) == "localhost"
                || DestinationClassifier.parseIP(host)?.scope == .loopback
            endpoints[proxy.id] = (proxy.proto, allowed)
        }
        proxies = endpoints
    }
}

private struct CompiledDomainRule: Sendable {
    let rule: DomainRule
    let patterns: [DomainPatternMatcher.Pattern]
    let hasDomain: Bool

    init?(_ rule: DomainRule) {
        guard rule.isEnabled else { return nil }
        self.rule = rule
        patterns = rule.hostPatterns.compactMap(DomainPatternMatcher.Pattern.init)
        guard !patterns.isEmpty else { return nil }
        hasDomain = patterns.contains {
            if case .domain = $0 { return true }
            return false
        }
    }

    func applies(to appID: RuleID?, destination: DestinationContext) -> Bool {
        let matchesApp: Bool
        if rule.appRuleIDs.isEmpty {
            matchesApp = true
        } else if let appID {
            matchesApp = rule.appRuleIDs.contains(appID)
        } else {
            matchesApp = false
        }
        guard matchesApp,
              rule.ports.isEmpty || rule.ports.contains(destination.port) else { return false }
        switch rule.transport {
        case .any: return true
        case .tcp: return destination.transport == .tcp
        case .udp: return destination.transport == .udp
        }
    }
}

/// ProcessIdentity already normalizes the path at construction. No filesystem work per flow.
struct MatchIdentity {
    let uid: UInt32
    let path: String?
    let signingIdentifier: String?

    init?(_ resolution: IdentityResolution) {
        guard case .resolved(let process) = resolution else { return nil }
        uid = process.uid
        path = process.executablePath?.lowercased()
        signingIdentifier = process.signingIdentifier
    }
}

enum CompiledAppTarget: Sendable {
    case bundle(String)
    case executable(String)
    case signing(String)

    init(_ target: AppTarget) {
        switch target {
        case .bundlePrefix(let path, _, _):
            self = .bundle(PathNormalizer.normalizeBundlePrefix(path, resolveSymlinks: false).lowercased())
        case .executablePath(let path, _):
            self = .executable(PathNormalizer.normalize(path, resolveSymlinks: false).lowercased())
        case .signingIdentifier(let identifier):
            self = .signing(identifier)
        }
    }

    func matches(_ process: MatchIdentity) -> Bool {
        // Path targets cover helpers, but never match another installation by metadata alone.
        switch self {
        case .bundle(let prefix): !prefix.isEmpty && process.path?.hasPrefix(prefix) == true
        case .executable(let path): !path.isEmpty && process.path == path
        case .signing(let id): !id.isEmpty && process.signingIdentifier == id
        }
    }
}

public enum RuleMatcher {
    public static func evaluate(
        snapshot: CompiledRoutingSnapshot,
        identity: IdentityResolution,
        destination: DestinationContext
    ) -> MatchDecision {
        evaluateWithCaveat(snapshot: snapshot, identity: identity, destination: destination).decision
    }

    fileprivate static func evaluateWithCaveat(
        snapshot: CompiledRoutingSnapshot,
        identity: IdentityResolution,
        destination: DestinationContext
    ) -> (decision: MatchDecision, unknownHostname: Bool) {
        let process = MatchIdentity(identity)
        if let reason = HardBypassFilter.reason(snapshot: snapshot, process: process, destination: destination) {
            return (passthrough(reason), false)
        }
        guard let process else { return (passthrough(.unresolvedIdentity), false) }
        if let reason = HardBypassFilter.scopeReason(destination.scope, policy: snapshot.config.destinationScopePolicy) {
            return (passthrough(reason), false)
        }

        let app = snapshot.rules.first(where: { $0.target.matches(process) })?.rule
        var domain: DomainRule?
        var unknownHostname = false
        if !snapshot.domainRules.isEmpty {
            let target = DomainPatternMatcher.Target(hostname: destination.remoteHostname, ip: destination.remoteIP)
            for candidate in snapshot.domainRules where candidate.applies(to: app?.id, destination: destination) {
                if candidate.patterns.contains(where: { $0.matches(target) }) {
                    domain = candidate.rule
                    break
                }
                // An earlier name rule could outrank a later IP match. Keep the latter as fallback.
                if destination.remoteHostname == nil && candidate.hasDomain {
                    unknownHostname = true
                }
            }
        }
        if unknownHostname && destination.transport == .tcp {
            let fallback = domain?.outlet ?? app?.outlet ?? .systemDefault
            return (MatchDecision(
                verdict: .inspectSNI(fallbackOutlet: fallback, appRuleID: app?.id),
                matchedRuleName: domain?.name ?? app?.displayName,
                explanation: "目标域名未知，需读取明文 TLS SNI 或 HTTP Host 后重新匹配，无法识别时使用回退出口"
            ), true)
        }

        let decision = route(snapshot: snapshot, destination: destination, app: app, domain: domain)
        guard unknownHostname else { return (decision, false) }
        return (MatchDecision(
            verdict: decision.verdict, matchedRuleName: decision.matchedRuleName,
            explanation: decision.explanation + "。UDP 目标域名未知，仅按已知信息匹配"
        ), true)
    }

    private static func route(
        snapshot: CompiledRoutingSnapshot, destination: DestinationContext, app: AppRule?, domain: DomainRule?
    ) -> MatchDecision {
        let diagnostic: ProxyFailureReason? = destination.scope == .fakeIP && !hasHostname(destination)
            ? .fakeIPWithoutHostname : nil
        let id: RuleID
        let name: String
        let outlet: Outlet
        if let domain {
            (id, name, outlet) = (domain.id, domain.name, domain.outlet)
        } else if let app {
            (id, name, outlet) = (app.id, app.displayName, app.outlet)
            if destination.transport == .udp {
                switch app.protocolPolicy {
                case .blockUDP443 where destination.port == 443:
                    return reject(id, name, .udpBlockedForQUICFallback)
                case .tcpOnly, .blockUDP443:
                    return passthrough(.udpNotManagedInP0, ruleName: name, diagnostic: diagnostic)
                case .tcpAndUDP: break
                }
            }
        } else {
            return passthrough(.noMatchingRule, diagnostic: diagnostic)
        }
        if outlet == .systemDefault {
            return passthrough(.explicitSystemDefaultRule, ruleName: name, diagnostic: diagnostic)
        }
        if let diagnostic { return reject(id, name, diagnostic) }
        guard case .proxy(let proxyID) = outlet else { return reject(id, name, .rejectedByRule) }
        guard let proxy = snapshot.proxies[proxyID] else {
            return reject(id, name, .missingProxyReference)
        }
        if destination.transport == .udp && proxy.proto == .httpConnect {
            return reject(id, name, .udpUnsupportedByHTTPProxy)
        }
        guard proxy.authAllowed else { return reject(id, name, .plaintextRemoteAuthNotAllowed) }
        guard destination.preferredDialTarget != nil else { return reject(id, name, .missingDialTarget) }
        let kind = domain == nil ? "应用" : "域名/IP"
        return MatchDecision(
            verdict: .relay(proxyID, id), matchedRuleName: name,
            explanation: "命中\(kind)规则 \(name)，转发至指定代理"
        )
    }

    private static func hasHostname(_ destination: DestinationContext) -> Bool {
        guard case .host(let name, _) = destination.preferredDialTarget else { return false }
        return DestinationClassifier.parseIP(name) == nil
    }

    private static func reject(_ id: RuleID, _ name: String, _ failure: ProxyFailureReason) -> MatchDecision {
        MatchDecision(
            verdict: .reject(id, failure), matchedRuleName: name,
            explanation: failure.userFacingSummary
        )
    }

    private static func passthrough(
        _ reason: BypassReason, ruleName: String? = nil, diagnostic: ProxyFailureReason? = nil
    ) -> MatchDecision {
        let summary = switch reason {
        case .masterDisabled: "分流总开关已关闭"
        case .selfProcess: "绕过 OpenProxy 自身进程"
        case .registeredLocalProxyProcess: "绕过已登记的本机代理进程"
        case .upstreamProxyEndpoint: "绕过上游代理端点"
        case .differentOwnerUID: "连接属于其他用户"
        case .unresolvedIdentity: "无法确认发起连接的进程"
        case .loopbackDestination: "绕过本机回环地址"
        case .linkLocalDestination: "绕过链路本地地址"
        case .privateLANDestination: "绕过局域网地址"
        case .tailscaleDestination: "绕过 Tailscale 或运营商共享地址"
        case .multicastOrBroadcast: "绕过组播或广播地址"
        case .udpNotManagedInP0: "UDP 连接使用系统默认路径"
        case .explicitSystemDefaultRule: "规则指定系统默认路径"
        case .noMatchingRule: "未命中规则，使用系统默认路径"
        }
        let explanation = diagnostic.map { summary + "。" + $0.userFacingSummary } ?? summary
        return MatchDecision(verdict: .passthrough(reason), matchedRuleName: ruleName, explanation: explanation)
    }
}

public enum DryRunEvaluator {
    /// No DNS lookup or network probe. A missing name matters only if it could change the first match.
    public static func evaluate(config: RoutingConfig, request: DryRunRequest) -> DryRunResult {
        let destination = DestinationClassifier.classify(
            remoteIP: nil, remoteHostname: request.host, port: request.port, transport: request.transport
        )
        let result = RuleMatcher.evaluateWithCaveat(
            snapshot: CompiledRoutingSnapshot(config: config),
            identity: identity(config: config, request: request), destination: destination
        )
        let label: String
        switch result.decision.verdict {
        case .passthrough: label = "系统默认"
        case .reject: label = "拦截"
        case .relay(let id, _): label = outletLabel(.proxy(id), config: config)
        case .inspectSNI(let fallback, _):
            label = "待识别域名（回退至\(outletLabel(fallback, config: config))）"
        }
        return DryRunResult(
            decision: result.decision, outletLabel: label, destinationScope: destination.scope,
            unknownHostnameCaveat: result.unknownHostname
        )
    }

    private static func outletLabel(_ outlet: Outlet, config: RoutingConfig) -> String {
        switch outlet {
        case .systemDefault: "系统默认"
        case .reject: "拦截"
        case .proxy(let id): config.proxy(id: id)?.name ?? "代理不存在"
        }
    }

    /// Only a name-only preview synthesizes an identity. Never broaden an explicit path or signing ID.
    private static func identity(config: RoutingConfig, request: DryRunRequest) -> IdentityResolution {
        var path = request.executablePath?.trimmingCharacters(in: .whitespacesAndNewlines)
        var signing = request.signingIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        if (path ?? "").isEmpty && (signing ?? "").isEmpty {
            let name = request.appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !name.isEmpty else { return .unresolved(reason: "未指定应用") }
            let rule = config.appRules.first { $0.isEnabled && $0.displayName.lowercased() == name }
            switch rule?.target {
            case .bundlePrefix(let bundle, _, let identifier):
                path = bundle + "/Contents/MacOS/DryRun"
                signing = identifier
            case .executablePath(let executable, let identifier):
                path = executable
                signing = identifier
            case .signingIdentifier(let identifier): signing = identifier
            case nil: break // An unlisted app can still match a global domain rule.
            }
        }
        return .resolved(ProcessIdentity(
            pid: 0, uid: config.ownerUID, executablePath: path, signingIdentifier: signing
        ))
    }
}
