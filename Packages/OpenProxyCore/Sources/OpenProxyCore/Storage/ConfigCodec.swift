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

    public static func exportSanitizedJSON(_ config: RoutingConfig) throws -> Data {
        var sanitized = config
        for index in sanitized.proxies.indices {
            sanitized.proxies[index].username = nil
            sanitized.proxies[index].credentialKey = nil
            // Consent to send plaintext credentials must not transfer to a new installation.
            sanitized.proxies[index].allowPlaintextRemoteAuth = false
            if sanitized.proxies[index].sshTunnel != nil {
                sanitized.proxies[index].sshTunnel?.username = ""
                sanitized.proxies[index].sshTunnel?.identityFilePath = ""
            }
            sanitized.proxies[index].hysteria2?.password = ""
            sanitized.proxies[index].vlessReality?.uuid = ""
            sanitized.proxies[index].vlessReality?.publicKey = ""
            sanitized.proxies[index].vlessReality?.shortID = ""
        }
        return try encode(sanitized)
    }

    private static func validate(_ config: RoutingConfig) throws {
        guard config.schemaVersion == RoutingConfig.currentSchemaVersion else {
            throw CodecError.unsupportedSchemaVersion(config.schemaVersion)
        }
    }
}
