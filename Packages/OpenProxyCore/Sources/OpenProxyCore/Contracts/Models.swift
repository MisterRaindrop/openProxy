import Foundation

public typealias ProxyID = UUID
public typealias RuleID = UUID

public enum ProxyProtocol: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case socks5
    case httpConnect
}

/// Managed local SSH dynamic SOCKS5 tunnel (`ssh -N -D 127.0.0.1:<localPort> ...`).
/// Stores only non-secret connection parameters and key file path; never stores private key material or passphrases.
public struct SSHTunnelConfig: Codable, Sendable, Equatable, Hashable {
    public var remoteHost: String
    public var remotePort: UInt16
    public var username: String
    public var identityFilePath: String
    public var serverAliveInterval: UInt16

    public init(
        remoteHost: String,
        remotePort: UInt16 = 22,
        username: String,
        identityFilePath: String = "",
        serverAliveInterval: UInt16 = 20
    ) {
        self.remoteHost = remoteHost
        self.remotePort = remotePort
        self.username = username
        self.identityFilePath = identityFilePath
        self.serverAliveInterval = serverAliveInterval
    }

    private enum CodingKeys: String, CodingKey {
        case remoteHost, remotePort, username, identityFilePath, serverAliveInterval
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        remoteHost = try c.decode(String.self, forKey: .remoteHost)
        remotePort = try c.decodeIfPresent(UInt16.self, forKey: .remotePort) ?? 22
        username = try c.decode(String.self, forKey: .username)
        identityFilePath = try c.decodeIfPresent(String.self, forKey: .identityFilePath) ?? ""
        serverAliveInterval = try c.decodeIfPresent(UInt16.self, forKey: .serverAliveInterval) ?? 20
    }

    public var displayTarget: String {
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHost = remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let userPrefix = trimmedUser.isEmpty ? "" : "\(trimmedUser)@"
        return remotePort == 22 ? "\(userPrefix)\(trimmedHost)" : "\(userPrefix)\(trimmedHost):\(remotePort)"
    }
}

public struct Hysteria2Config: Codable, Sendable, Equatable, Hashable {
    public var serverHost: String
    public var serverPort: UInt16
    public var password: String
    public var sni: String
    public var insecureSkipVerify: Bool
    public var upMbps: Int
    public var downMbps: Int

    public init(
        serverHost: String,
        serverPort: UInt16 = 443,
        password: String = "",
        sni: String = "",
        insecureSkipVerify: Bool = false,
        upMbps: Int = 50,
        downMbps: Int = 200
    ) {
        self.serverHost = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        self.serverPort = serverPort
        self.password = password
        self.sni = sni.trimmingCharacters(in: .whitespacesAndNewlines)
        self.insecureSkipVerify = insecureSkipVerify
        self.upMbps = max(1, min(upMbps, 10000))
        self.downMbps = max(1, min(downMbps, 10000))
    }

    private enum CodingKeys: String, CodingKey {
        case serverHost, serverPort, password, sni, insecureSkipVerify, upMbps, downMbps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            serverHost: c.decode(String.self, forKey: .serverHost),
            serverPort: c.decodeIfPresent(UInt16.self, forKey: .serverPort) ?? 443,
            password: c.decodeIfPresent(String.self, forKey: .password) ?? "",
            sni: c.decodeIfPresent(String.self, forKey: .sni) ?? "",
            insecureSkipVerify: c.decodeIfPresent(Bool.self, forKey: .insecureSkipVerify) ?? false,
            upMbps: c.decodeIfPresent(Int.self, forKey: .upMbps) ?? 50,
            downMbps: c.decodeIfPresent(Int.self, forKey: .downMbps) ?? 200
        )
    }

    public var effectiveSNI: String {
        let trimmed = sni.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? serverHost : trimmed
    }

    public var displayTarget: String {
        "\(serverHost):\(serverPort)"
    }
}

public struct VLESSRealityConfig: Codable, Sendable, Equatable, Hashable {
    public var serverHost: String
    public var serverPort: UInt16
    public var uuid: String
    public var sni: String
    public var publicKey: String
    public var shortID: String
    public var fingerprint: String
    public var flow: String

    public init(
        serverHost: String,
        serverPort: UInt16 = 443,
        uuid: String = "",
        sni: String = "",
        publicKey: String = "",
        shortID: String = "",
        fingerprint: String = "chrome",
        flow: String = "xtls-rprx-vision"
    ) {
        self.serverHost = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        self.serverPort = serverPort
        self.uuid = uuid.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sni = sni.trimmingCharacters(in: .whitespacesAndNewlines)
        self.publicKey = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.shortID = shortID.trimmingCharacters(in: .whitespacesAndNewlines)
        let fp = fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        self.fingerprint = fp.isEmpty ? "chrome" : fp
        self.flow = flow.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private enum CodingKeys: String, CodingKey {
        case serverHost, serverPort, uuid, sni, publicKey, shortID, fingerprint, flow
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            serverHost: c.decode(String.self, forKey: .serverHost),
            serverPort: c.decodeIfPresent(UInt16.self, forKey: .serverPort) ?? 443,
            uuid: c.decodeIfPresent(String.self, forKey: .uuid) ?? "",
            sni: c.decodeIfPresent(String.self, forKey: .sni) ?? "",
            publicKey: c.decodeIfPresent(String.self, forKey: .publicKey) ?? "",
            shortID: c.decodeIfPresent(String.self, forKey: .shortID) ?? "",
            fingerprint: c.decodeIfPresent(String.self, forKey: .fingerprint) ?? "chrome",
            flow: c.decodeIfPresent(String.self, forKey: .flow) ?? "xtls-rprx-vision"
        )
    }

    public var displayTarget: String {
        "\(serverHost):\(serverPort)"
    }
}

/// Keychain payload for the app-managed tunnel, separate from proxy authentication.
public struct ManagedTunnelSecrets: Codable, Sendable, Equatable {
    public var hysteria2Password: String?
    public var vlessUUID: String?
    public var vlessPublicKey: String?
    public var vlessShortID: String?

    public init(
        hysteria2Password: String? = nil,
        vlessUUID: String? = nil,
        vlessPublicKey: String? = nil,
        vlessShortID: String? = nil
    ) {
        self.hysteria2Password = hysteria2Password
        self.vlessUUID = vlessUUID
        self.vlessPublicKey = vlessPublicKey
        self.vlessShortID = vlessShortID
    }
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

public enum TrafficQuotaDirection: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case total
    case downloadOnly
}

public enum QuotaExceededAction: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case blockProxy
    case blockAndStopSSH
}

public enum TrafficDisplayMode: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case both
    case totalOnly
    case splitOnly
}

public struct ProxyQuotaPolicy: Codable, Sendable, Equatable, Hashable {
    public var isEnabled: Bool
    public var monthlyLimitBytes: UInt64
    public var direction: TrafficQuotaDirection
    public var resetDayOfMonth: Int {
        didSet { resetDayOfMonth = Self.clampedResetDay(resetDayOfMonth) }
    }
    public var warningThresholds: [Int]
    public var exceededAction: QuotaExceededAction

    public init(
        isEnabled: Bool = false,
        monthlyLimitBytes: UInt64 = 5_000_000_000,
        direction: TrafficQuotaDirection = .total,
        resetDayOfMonth: Int = 1,
        warningThresholds: [Int] = [80, 95],
        exceededAction: QuotaExceededAction = .blockAndStopSSH
    ) {
        self.isEnabled = isEnabled
        self.monthlyLimitBytes = monthlyLimitBytes
        self.direction = direction
        self.resetDayOfMonth = Self.clampedResetDay(resetDayOfMonth)
        self.warningThresholds = warningThresholds
        self.exceededAction = exceededAction
    }

    private static func clampedResetDay(_ day: Int) -> Int {
        min(28, max(1, day))
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, monthlyLimitBytes, direction, resetDayOfMonth, warningThresholds, exceededAction
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self()
        try self.init(
            isEnabled: c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? defaults.isEnabled,
            monthlyLimitBytes: c.decodeIfPresent(UInt64.self, forKey: .monthlyLimitBytes) ?? defaults.monthlyLimitBytes,
            direction: c.decodeIfPresent(TrafficQuotaDirection.self, forKey: .direction) ?? defaults.direction,
            resetDayOfMonth: c.decodeIfPresent(Int.self, forKey: .resetDayOfMonth) ?? defaults.resetDayOfMonth,
            warningThresholds: c.decodeIfPresent([Int].self, forKey: .warningThresholds) ?? defaults.warningThresholds,
            exceededAction: c.decodeIfPresent(QuotaExceededAction.self, forKey: .exceededAction) ?? defaults.exceededAction
        )
    }

    public func countedBytes(bytesUp: UInt64, bytesDown: UInt64) -> UInt64 {
        switch direction {
        case .total:
            let (total, overflow) = bytesUp.addingReportingOverflow(bytesDown)
            return overflow ? .max : total
        case .downloadOnly:
            return bytesDown
        }
    }

    public func usageRatio(bytesUp: UInt64, bytesDown: UInt64) -> Double {
        guard monthlyLimitBytes > 0 else { return 0 }
        return Double(countedBytes(bytesUp: bytesUp, bytesDown: bytesDown)) / Double(monthlyLimitBytes)
    }

    public func isExceeded(bytesUp: UInt64, bytesDown: UInt64) -> Bool {
        isEnabled && monthlyLimitBytes > 0 && countedBytes(bytesUp: bytesUp, bytesDown: bytesDown) >= monthlyLimitBytes
    }

    /// A reset-day change can invalidate a bypass before its original expiry.
    public func isBypassValid(for baseline: ProxyTrafficBaseline, now: Date, calendar: Calendar = .current) -> Bool {
        guard baseline.isQuotaBypassed, let until = baseline.validUntil, now < until else { return false }
        return baseline.periodKey == TrafficBillingPeriod.current(
            resetDay: resetDayOfMonth, now: now, calendar: calendar
        ).periodKey
    }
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
    /// Optional managed SSH dynamic SOCKS5 tunnel configuration.
    /// When present, the host app supervises `/usr/bin/ssh -N -D 127.0.0.1:<port>` while the extension dials `127.0.0.1:<port>`.
    public var sshTunnel: SSHTunnelConfig?
    public var quotaPolicy: ProxyQuotaPolicy?
    public var hysteria2: Hysteria2Config?
    public var vlessReality: VLESSRealityConfig?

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
        fallbackProxyID: ProxyID? = nil,
        sshTunnel: SSHTunnelConfig? = nil,
        quotaPolicy: ProxyQuotaPolicy? = nil,
        hysteria2: Hysteria2Config? = nil,
        vlessReality: VLESSRealityConfig? = nil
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
        self.sshTunnel = sshTunnel
        self.quotaPolicy = quotaPolicy
        self.hysteria2 = hysteria2
        self.vlessReality = vlessReality
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, proto, host, port, username, credentialKey, isDefault, allowPlaintextRemoteAuth
        case fallbackProxyID, sshTunnel, quotaPolicy, hysteria2, vlessReality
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
        sshTunnel = try c.decodeIfPresent(SSHTunnelConfig.self, forKey: .sshTunnel)
        quotaPolicy = try c.decodeIfPresent(ProxyQuotaPolicy.self, forKey: .quotaPolicy)
        hysteria2 = try c.decodeIfPresent(Hysteria2Config.self, forKey: .hysteria2)
        vlessReality = try c.decodeIfPresent(VLESSRealityConfig.self, forKey: .vlessReality)
    }

    public var isSSHTunnel: Bool {
        sshTunnel != nil
    }

    public var isHysteria2: Bool { hysteria2 != nil }
    public var isVLESSReality: Bool { vlessReality != nil }
    public var isSingBoxTunnel: Bool { hysteria2 != nil || vlessReality != nil }
    public var isManagedTunnel: Bool { isSSHTunnel || isSingBoxTunnel }

    public var hasEmbeddedManagedSecrets: Bool {
        !(hysteria2?.password ?? "").isEmpty || !(vlessReality?.uuid ?? "").isEmpty
            || !(vlessReality?.publicKey ?? "").isEmpty || !(vlessReality?.shortID ?? "").isEmpty
    }

    /// Safe to persist after the legacy credentials have been saved to Keychain.
    public func strippingSingBoxSecrets() -> ProxyEndpoint {
        var copy = self
        copy.hysteria2?.password = ""
        copy.vlessReality?.uuid = ""
        copy.vlessReality?.publicKey = ""
        copy.vlessReality?.shortID = ""
        return copy
    }

    /// The extension dials the local listener and needs remote endpoints for loop prevention.
    public func redactedForExtension() -> ProxyEndpoint {
        guard isManagedTunnel else { return self }
        return ProxyEndpoint(
            id: id, name: "proxy-\(id.uuidString.prefix(8))", proto: proto, host: host, port: port,
            isDefault: false, fallbackProxyID: fallbackProxyID,
            sshTunnel: sshTunnel.map {
                SSHTunnelConfig(remoteHost: $0.remoteHost, remotePort: $0.remotePort, username: "")
            },
            quotaPolicy: quotaPolicy,
            hysteria2: hysteria2.map {
                Hysteria2Config(serverHost: $0.serverHost, serverPort: $0.serverPort)
            },
            vlessReality: vlessReality.map {
                VLESSRealityConfig(serverHost: $0.serverHost, serverPort: $0.serverPort, sni: "")
            }
        )
    }

    public var managedRemoteHost: String? {
        sshTunnel?.remoteHost ?? hysteria2?.serverHost ?? vlessReality?.serverHost
    }

    public var managedRemotePort: UInt16? {
        sshTunnel?.remotePort ?? hysteria2?.serverPort ?? vlessReality?.serverPort
    }

    public var managedDisplayTarget: String? {
        sshTunnel?.displayTarget ?? hysteria2?.displayTarget ?? vlessReality?.displayTarget
    }

    public var requiresAuth: Bool {
        !isManagedTunnel && (username?.isEmpty == false || credentialKey != nil)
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
    /// Empty means global (applies to any app); non-empty restricts the rule to flows matching any referenced `AppRule.id`.
    public var appRuleIDs: [RuleID]
    /// Exact domains, wildcard suffixes (`*.example.com`), or IPv4/IPv6 CIDR (`192.168.0.0/16`).
    public var hostPatterns: [String]
    /// Empty means match any destination port.
    public var ports: [UInt16]
    public var transport: RuleTransportFilter
    public var outlet: Outlet
    public var isEnabled: Bool

    /// Convenience accessor for legacy single-app callers (`nil` when global or scoped to multiple apps).
    public var appRuleID: RuleID? {
        get { appRuleIDs.count == 1 ? appRuleIDs[0] : nil }
        set { appRuleIDs = newValue.map { [$0] } ?? [] }
    }

    public var isGlobalScope: Bool { appRuleIDs.isEmpty }

    public init(
        id: RuleID = UUID(),
        name: String,
        appRuleIDs: [RuleID],
        hostPatterns: [String],
        ports: [UInt16] = [],
        transport: RuleTransportFilter = .any,
        outlet: Outlet,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        var seen = Set<RuleID>()
        self.appRuleIDs = appRuleIDs.filter { seen.insert($0).inserted }
        self.hostPatterns = hostPatterns
        self.ports = ports
        self.transport = transport
        self.outlet = outlet
        self.isEnabled = isEnabled
    }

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
        self.init(
            id: id,
            name: name,
            appRuleIDs: appRuleID.map { [$0] } ?? [],
            hostPatterns: hostPatterns,
            ports: ports,
            transport: transport,
            outlet: outlet,
            isEnabled: isEnabled
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, appRuleID, appRuleIDs, hostPatterns, ports, transport, outlet, isEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decodeIfPresent(RuleID.self, forKey: .id) ?? UUID()
        let name = try c.decode(String.self, forKey: .name)
        let resolvedAppRuleIDs: [RuleID]
        if let list = try c.decodeIfPresent([RuleID].self, forKey: .appRuleIDs) {
            resolvedAppRuleIDs = list
        } else if let single = try c.decodeIfPresent(RuleID.self, forKey: .appRuleID) {
            resolvedAppRuleIDs = [single]
        } else {
            resolvedAppRuleIDs = []
        }
        let hostPatterns = try c.decodeIfPresent([String].self, forKey: .hostPatterns) ?? []
        let ports = try c.decodeIfPresent([UInt16].self, forKey: .ports) ?? []
        let transport = try c.decodeIfPresent(RuleTransportFilter.self, forKey: .transport) ?? .any
        let outlet = try c.decode(Outlet.self, forKey: .outlet)
        let isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.init(
            id: id,
            name: name,
            appRuleIDs: resolvedAppRuleIDs,
            hostPatterns: hostPatterns,
            ports: ports,
            transport: transport,
            outlet: outlet,
            isEnabled: isEnabled
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        if !appRuleIDs.isEmpty {
            try c.encode(appRuleIDs, forKey: .appRuleIDs)
        }
        if appRuleIDs.count == 1 {
            try c.encode(appRuleIDs[0], forKey: .appRuleID)
        }
        try c.encode(hostPatterns, forKey: .hostPatterns)
        try c.encode(ports, forKey: .ports)
        try c.encode(transport, forKey: .transport)
        try c.encode(outlet, forKey: .outlet)
        try c.encode(isEnabled, forKey: .isEnabled)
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

/// Use `redactedForExtension()` before sending this configuration to the provider.
/// For public bug reports, use `ConfigCodec.exportPrivacyRedactedJSON(_:)`.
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

    public func redactedForExtension() -> RoutingConfig {
        var copy = self
        copy.proxies = proxies.map { $0.redactedForExtension() }
        // The active rules are already on the configuration. Profile selection stays in the app.
        copy.profiles = []
        copy.activeProfileID = nil
        return copy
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
