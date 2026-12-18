import Foundation

public enum ConfigCodec {
    public enum CodecError: Error, Equatable {
        case unsupportedSchemaVersion(Int)
    }

    public static func encode(_ config: RoutingConfig) throws -> Data {
        try validate(config)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(config)
    }

    public static func decode(_ data: Data) throws -> RoutingConfig {
        // Synthesized Decodable ignores unknown keys, including keys on nested endpoints.
        let config = try JSONDecoder().decode(RoutingConfig.self, from: data)
        try validate(config)
        return config
    }

    /// For migration. Removes credentials and Wi-Fi triggers but preserves hosts, SNIs and routing rules.
    public static func exportSanitizedJSON(_ config: RoutingConfig) throws -> Data {
        try encode(sanitizedForExport(config))
    }

    /// For public reports. Keep rule structure and proxy references while removing private targets.
    public static func exportPrivacyRedactedJSON(_ config: RoutingConfig) throws -> Data {
        var redacted = sanitizedForExport(config)
        redacted.ownerUID = 0
        let host = "redacted.invalid"
        for index in redacted.proxies.indices {
            redacted.proxies[index].name = "proxy-\(index + 1)"
            redacted.proxies[index].host = host
            redacted.proxies[index].sshTunnel?.remoteHost = host
            redacted.proxies[index].hysteria2?.serverHost = host
            redacted.proxies[index].hysteria2?.sni = host
            redacted.proxies[index].vlessReality?.serverHost = host
            redacted.proxies[index].vlessReality?.sni = host
            redacted.proxies[index].vlessReality?.flow = ""
            redacted.proxies[index].vlessReality?.fingerprint = "chrome"
        }
        redacted.appRules = redactedRules(config.appRules)
        redacted.domainRules = []
        redacted.bypassedLocalProxyTargets = config.bypassedLocalProxyTargets.enumerated().map { index, target in
            redactedTarget(target, name: "local-proxy-\(index + 1)")
        }
        for index in redacted.profiles.indices {
            redacted.profiles[index].name = "profile-\(index + 1)"
            redacted.profiles[index].appRules = redactedRules(config.profiles[index].appRules)
            redacted.profiles[index].domainRules = []
        }
        return try encode(redacted)
    }

    private static func sanitizedForExport(_ config: RoutingConfig) -> RoutingConfig {
        var sanitized = config
        sanitized.proxies = config.proxies.map { endpoint in
            var proxy = endpoint.strippingSingBoxSecrets()
            proxy.username = nil
            proxy.credentialKey = nil
            // Consent to send plaintext credentials must not transfer to a new installation.
            proxy.allowPlaintextRemoteAuth = false
            proxy.sshTunnel?.username = ""
            proxy.sshTunnel?.identityFilePath = ""
            return proxy
        }
        for index in sanitized.profiles.indices {
            sanitized.profiles[index].ssidTriggers = []
        }
        return sanitized
    }

    private static func redactedRules(_ rules: [AppRule]) -> [AppRule] {
        rules.enumerated().map { index, rule in
            var copy = rule
            copy.displayName = "app-\(index + 1)"
            copy.target = redactedTarget(rule.target, name: copy.displayName)
            return copy
        }
    }

    private static func redactedTarget(_ target: AppTarget, name: String) -> AppTarget {
        switch target {
        case .bundlePrefix:
            .bundlePrefix(bundlePath: "/redacted/\(name).app", bundleIdentifier: nil, signingIdentifier: nil)
        case .executablePath:
            .executablePath(path: "/redacted/\(name)", signingIdentifier: nil)
        case .signingIdentifier:
            .signingIdentifier("redacted.\(name)")
        }
    }

    private static func validate(_ config: RoutingConfig) throws {
        guard config.schemaVersion == RoutingConfig.currentSchemaVersion else {
            throw CodecError.unsupportedSchemaVersion(config.schemaVersion)
        }
    }
}
