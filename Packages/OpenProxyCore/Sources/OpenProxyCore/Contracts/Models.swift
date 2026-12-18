import Foundation

public typealias ProxyID = UUID
public typealias RuleID = UUID

public enum ProxyProtocol: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case socks5
    case httpConnect
}

public enum ProtocolPolicy: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    /// Handle TCP flows only; UDP remains on the macOS default network path.
    case tcpOnly
    /// Route both TCP and UDP (via SOCKS5 UDP ASSOCIATE).
    case tcpAndUDP
    /// Route TCP via proxy and reject UDP 443 to encourage QUIC -> TCP fallback.
    case blockUDP443
}

public enum Outlet: Codable, Sendable, Equatable, Hashable {
    case proxy(ProxyID)
    /// Hands the flow back to macOS (`return false`), keeping existing VPN/system proxy behavior.
    case systemDefault
    /// Takes ownership (`return true`) and closes the flow with an error.
    case reject
}

public struct ProxyEndpoint: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let id: ProxyID
    public var name: String
    public var proto: ProxyProtocol
    public var host: String
    public var port: UInt16
    public var username: String?
    /// Non-secret Keychain reference key (never stores the actual password).
    public var credentialKey: String?
    public var isDefault: Bool
    /// Explicit user acknowledgement required when sending plaintext auth to a non-loopback host.
    public var allowPlaintextRemoteAuth: Bool
    /// Optional failover proxy tried only if the primary fails before any application bytes are transferred.
    public var fallbackProxyID: ProxyID?

    public init(
        id: ProxyID = UUID(),
        name: String,
        proto: ProxyProtocol,
        host: String,
        port: UInt16,
        username: String? = nil,
        credentialKey: String? = nil,
        isDefault: Bool = true,
        allowPlaintextRemoteAuth: Bool = false,
        fallbackProxyID: ProxyID? = nil
    ) {
        self.id = id
        self.name = name
        self.proto = proto
        self.host = host
        self.port = port
        self.username = username
        self.credentialKey = credentialKey
        self.isDefault = isDefault
        self.allowPlaintextRemoteAuth = allowPlaintextRemoteAuth
        self.fallbackProxyID = fallbackProxyID
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, proto, host, port, username, credentialKey, isDefault, allowPlaintextRemoteAuth, fallbackProxyID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ProxyID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        proto = try c.decode(ProxyProtocol.self, forKey: .proto)
        host = try c.decode(String.self, forKey: .host)
        port = try c.decode(UInt16.self, forKey: .port)
        username = try c.decodeIfPresent(String.self, forKey: .username)
        credentialKey = try c.decodeIfPresent(String.self, forKey: .credentialKey)
        isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
        allowPlaintextRemoteAuth = try c.decodeIfPresent(Bool.self, forKey: .allowPlaintextRemoteAuth) ?? false
        fallbackProxyID = try c.decodeIfPresent(ProxyID.self, forKey: .fallbackProxyID)
    }

    public var requiresAuth: Bool {
        if let u = username, !u.isEmpty { return true }
        if let k = credentialKey, !k.isEmpty { return true }
        return false
    }

    public var isLoopbackHost: Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return DestinationClassifier.dnsKey(trimmed) == "localhost"
            || DestinationClassifier.parseIP(trimmed)?.scope == .loopback
    }
}

/// Held strictly in memory inside the System Extension; never persisted to `providerConfiguration`.
public struct ProxyCredentials: Sendable, Equatable {
    public let proxyID: ProxyID
    public let username: String
    public let password: String

    public init(proxyID: ProxyID, username: String, password: String) {
        self.proxyID = proxyID
        self.username = username
        self.password = password
    }
}

/// Frozen identity target enum for matching an application without requiring Team ID.
public enum AppTarget: Codable, Sendable, Equatable, Hashable {
    /// Matches any executable whose normalized path lies inside the `.app` bundle (covers Helpers).
    case bundlePrefix(bundlePath: String, bundleIdentifier: String?, signingIdentifier: String?)
    /// Matches a single exact normalized executable path (e.g. standalone CLI or outside-/Applications app).
    case executablePath(path: String, signingIdentifier: String?)
    /// Matches solely by code-signing identifier (only used when path is translocated or unavailable).
    case signingIdentifier(String)
}

public struct AppRule: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let id: RuleID
    public var displayName: String
    public var target: AppTarget
    public var outlet: Outlet
    public var protocolPolicy: ProtocolPolicy
    public var isEnabled: Bool
    public var isCustomPath: Bool

    public init(
        id: RuleID = UUID(),
        displayName: String,
        target: AppTarget,
        outlet: Outlet,
        protocolPolicy: ProtocolPolicy = .tcpOnly,
        isEnabled: Bool = true,
        isCustomPath: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.target = target
        self.outlet = outlet
        self.protocolPolicy = protocolPolicy
        self.isEnabled = isEnabled
        self.isCustomPath = isCustomPath
    }
}

public enum UnresolvedIdentityPolicy: String, Codable, Sendable, Equatable {
    /// Safe default behavior: return `false` to macOS so system/unknown flows are never disrupted.
    case passthrough
}

public struct DestinationScopePolicy: Codable, Sendable, Equatable, Hashable {
    public var bypassLoopback: Bool
    public var bypassLinkLocal: Bool
    public var bypassPrivateLAN: Bool
    public var bypassTailscaleCGNAT: Bool
    public var bypassMulticastAndBroadcast: Bool

    public init(
        bypassLoopback: Bool = true,
        bypassLinkLocal: Bool = true,
        bypassPrivateLAN: Bool = true,
        bypassTailscaleCGNAT: Bool = true,
        bypassMulticastAndBroadcast: Bool = true
    ) {
        self.bypassLoopback = bypassLoopback
        self.bypassLinkLocal = bypassLinkLocal
        self.bypassPrivateLAN = bypassPrivateLAN
        self.bypassTailscaleCGNAT = bypassTailscaleCGNAT
        self.bypassMulticastAndBroadcast = bypassMulticastAndBroadcast
    }
}

public enum RuleTransportFilter: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case any
    case tcp
    case udp
}

/// Ordered fine-grained routing rule evaluated ahead of per-app fallback (supports same-browser per-site routing).
public struct DomainRule: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let id: RuleID
    public var name: String
    /// `nil` applies to any app; non-nil restricts the rule to flows matching the referenced `AppRule.id`.
    public var appRuleID: RuleID?
    /// Exact domains, wildcard suffixes (`*.chatgpt.com`), or IPv4/IPv6 CIDR (`192.168.0.0/16`).
    public var hostPatterns: [String]
    /// Empty means match any destination port.
    public var ports: [UInt16]
    public var transport: RuleTransportFilter
    public var outlet: Outlet
    public var isEnabled: Bool

    public init(
        id: RuleID = UUID(),
        name: String,
        appRuleID: RuleID? = nil,
        hostPatterns: [String],
        ports: [UInt16] = [],
        transport: RuleTransportFilter = .any,
        outlet: Outlet,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.appRuleID = appRuleID
        self.hostPatterns = hostPatterns
        self.ports = ports
        self.transport = transport
        self.outlet = outlet
        self.isEnabled = isEnabled
    }
}

/// Named routing scenario (e.g., Office / Home / Travel) with optional Wi-Fi SSID triggers.
public struct RoutingProfile: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let id: UUID
    public var name: String
    public var ssidTriggers: [String]
    public var isMasterEnabled: Bool
    public var appRules: [AppRule]
    public var domainRules: [DomainRule]
    public var defaultProxyID: ProxyID?

    public init(
        id: UUID = UUID(),
        name: String,
        ssidTriggers: [String] = [],
        isMasterEnabled: Bool = true,
        appRules: [AppRule] = [],
        domainRules: [DomainRule] = [],
        defaultProxyID: ProxyID? = nil
    ) {
        self.id = id
        self.name = name
        self.ssidTriggers = ssidTriggers
        self.isMasterEnabled = isMasterEnabled
        self.appRules = appRules
        self.domainRules = domainRules
        self.defaultProxyID = defaultProxyID
    }
}

public struct DryRunRequest: Codable, Sendable, Equatable {
    public var appName: String
    public var executablePath: String?
    public var signingIdentifier: String?
    public var host: String
    public var port: UInt16
    public var transport: TransportProtocol

    public init(
        appName: String,
        executablePath: String? = nil,
        signingIdentifier: String? = nil,
        host: String,
        port: UInt16 = 443,
        transport: TransportProtocol = .tcp
    ) {
        self.appName = appName
        self.executablePath = executablePath
        self.signingIdentifier = signingIdentifier
        self.host = host
        self.port = port
        self.transport = transport
    }
}

public struct DryRunResult: Codable, Sendable, Equatable {
    public let decision: MatchDecision
    public let outletLabel: String
    public let destinationScope: DestinationScope
    public let unknownHostnameCaveat: Bool

    public init(
        decision: MatchDecision,
        outletLabel: String,
        destinationScope: DestinationScope,
        unknownHostnameCaveat: Bool = false
    ) {
        self.decision = decision
        self.outletLabel = outletLabel
        self.destinationScope = destinationScope
        self.unknownHostnameCaveat = unknownHostnameCaveat
    }
}

/// Non-secret configuration persisted to `providerConfiguration` and pushed atomically via IPC.
public struct RoutingConfig: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var revision: UInt64
    /// Single-owner UID isolation: flows belonging to other logged-in UIDs always passthrough.
    public var ownerUID: UInt32
    public var isMasterEnabled: Bool
    public var proxies: [ProxyEndpoint]
    public var appRules: [AppRule]
    public var domainRules: [DomainRule]
    public var profiles: [RoutingProfile]
    public var activeProfileID: UUID?
    /// Explicitly registered local proxy processes whose outbound traffic must always be bypassed.
    public var bypassedLocalProxyTargets: [AppTarget]
    public var destinationScopePolicy: DestinationScopePolicy
    public var unresolvedIdentityPolicy: UnresolvedIdentityPolicy

    public init(
        schemaVersion: Int = RoutingConfig.currentSchemaVersion,
        revision: UInt64 = 1,
        ownerUID: UInt32 = 501,
        isMasterEnabled: Bool = false,
        proxies: [ProxyEndpoint] = [],
        appRules: [AppRule] = [],
        domainRules: [DomainRule] = [],
        profiles: [RoutingProfile] = [],
        activeProfileID: UUID? = nil,
        bypassedLocalProxyTargets: [AppTarget] = [],
        destinationScopePolicy: DestinationScopePolicy = DestinationScopePolicy(),
        unresolvedIdentityPolicy: UnresolvedIdentityPolicy = .passthrough
    ) {
        self.schemaVersion = schemaVersion
        self.revision = revision
        self.ownerUID = ownerUID
        self.isMasterEnabled = isMasterEnabled
        self.proxies = proxies
        self.appRules = appRules
        self.domainRules = domainRules
        self.profiles = profiles
        self.activeProfileID = activeProfileID
        self.bypassedLocalProxyTargets = bypassedLocalProxyTargets
        self.destinationScopePolicy = destinationScopePolicy
        self.unresolvedIdentityPolicy = unresolvedIdentityPolicy
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, revision, ownerUID, isMasterEnabled, proxies, appRules
        case domainRules, profiles, activeProfileID
        case bypassedLocalProxyTargets, destinationScopePolicy, unresolvedIdentityPolicy
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        revision = try c.decode(UInt64.self, forKey: .revision)
        ownerUID = try c.decode(UInt32.self, forKey: .ownerUID)
        isMasterEnabled = try c.decode(Bool.self, forKey: .isMasterEnabled)
        proxies = try c.decode([ProxyEndpoint].self, forKey: .proxies)
        appRules = try c.decode([AppRule].self, forKey: .appRules)
        domainRules = try c.decodeIfPresent([DomainRule].self, forKey: .domainRules) ?? []
        profiles = try c.decodeIfPresent([RoutingProfile].self, forKey: .profiles) ?? []
        activeProfileID = try c.decodeIfPresent(UUID.self, forKey: .activeProfileID)
        bypassedLocalProxyTargets = try c.decodeIfPresent([AppTarget].self, forKey: .bypassedLocalProxyTargets) ?? []
        destinationScopePolicy = try c.decodeIfPresent(DestinationScopePolicy.self, forKey: .destinationScopePolicy) ?? DestinationScopePolicy()
        unresolvedIdentityPolicy = try c.decodeIfPresent(UnresolvedIdentityPolicy.self, forKey: .unresolvedIdentityPolicy) ?? .passthrough
    }

    public var defaultProxy: ProxyEndpoint? {
        proxies.first(where: { $0.isDefault }) ?? proxies.first
    }

    public var hasAnyEnabledProxyRule: Bool {
        guard isMasterEnabled else { return false }
        let appHasActive = appRules.contains { rule in
            guard rule.isEnabled else { return false }
            if case .systemDefault = rule.outlet { return false }
            return true
        }
        if appHasActive { return true }
        return domainRules.contains { rule in
            guard rule.isEnabled else { return false }
            if case .systemDefault = rule.outlet { return false }
            return true
        }
    }

    public var hasAnyEnabledUDPRule: Bool {
        guard isMasterEnabled else { return false }
        let appNeedsUDP = appRules.contains { rule in
            guard rule.isEnabled else { return false }
            if case .systemDefault = rule.outlet { return false }
            return rule.protocolPolicy == .tcpAndUDP || rule.protocolPolicy == .blockUDP443
        }
        if appNeedsUDP { return true }
        return domainRules.contains { rule in
            guard rule.isEnabled else { return false }
            if case .systemDefault = rule.outlet { return false }
            return rule.transport == .udp || rule.transport == .any
        }
    }

    public var hasAnyEnabledDomainRule: Bool {
        isMasterEnabled && domainRules.contains { $0.isEnabled }
    }

    public func proxy(id: ProxyID) -> ProxyEndpoint? {
        proxies.first(where: { $0.id == id })
    }
}

/// Resolved identity of a process initiating a network flow.
public struct ProcessIdentity: Codable, Sendable, Equatable, Hashable {
    public let pid: Int32
    public let pidVersion: Int32
    public let uid: UInt32
    public let executablePath: String?
    public let signingIdentifier: String?
    public let bundleIdentifier: String?

    public init(
        pid: Int32,
        pidVersion: Int32 = 0,
        uid: UInt32,
        executablePath: String?,
        signingIdentifier: String?,
        bundleIdentifier: String? = nil
    ) {
        self.pid = pid
        self.pidVersion = pidVersion
        self.uid = uid
        self.executablePath = executablePath.map { PathNormalizer.normalize($0, resolveSymlinks: false) }
        self.signingIdentifier = signingIdentifier
        self.bundleIdentifier = bundleIdentifier
    }
}

public enum IdentityResolution: Sendable, Equatable {
    case resolved(ProcessIdentity)
    case unresolved(reason: String)
}

public enum TransportProtocol: String, Codable, Sendable, Equatable, Hashable {
    case tcp
    case udp
}

public enum DialTarget: Codable, Sendable, Equatable, Hashable {
    case host(String, UInt16)
    case ip(String, UInt16)

    public var hostString: String {
        switch self {
        case .host(let h, _), .ip(let h, _): return h
        }
    }

    public var port: UInt16 {
        switch self {
        case .host(_, let p), .ip(_, let p): return p
        }
    }

    public var displayString: String {
        if hostString.contains(":") && !hostString.hasPrefix("[") {
            return "[\(hostString)]:\(port)"
        }
        return "\(hostString):\(port)"
    }
}

public enum DestinationScope: String, Codable, Sendable, Equatable, Hashable {
    case loopback
    case linkLocal
    case privateLAN
    case tailscaleCGNAT
    case multicastOrBroadcast
    /// 198.18.0.0/15 frequently used by other tools' Fake-IP DNS engines.
    case fakeIP
    case publicInternet
}

public struct DestinationContext: Codable, Sendable, Equatable, Hashable {
    public let transport: TransportProtocol
    /// Normalized IP literal if known (IPv4-mapped IPv6 normalized to IPv4).
    public let remoteIP: String?
    /// `remoteHostname` supplied by macOS NE when available.
    public let remoteHostname: String?
    public let port: UInt16
    public let scope: DestinationScope

    public init(
        transport: TransportProtocol,
        remoteIP: String?,
        remoteHostname: String?,
        port: UInt16,
        scope: DestinationScope = .publicInternet
    ) {
        self.transport = transport
        self.remoteIP = remoteIP
        self.remoteHostname = remoteHostname
        self.port = port
        self.scope = scope
    }

    /// Preferred dial target for SOCKS5 / HTTP CONNECT: hostname first when present, else IP.
    public var preferredDialTarget: DialTarget? {
        if let host = remoteHostname?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty {
            return .host(host, port)
        }
        if let ip = remoteIP?.trimmingCharacters(in: .whitespacesAndNewlines), !ip.isEmpty {
            return .ip(ip, port)
        }
        return nil
    }
}
