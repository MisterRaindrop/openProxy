import Foundation
import OpenProxyCore

actor ConfigStore: ConfigEditing {
    private enum StoreError: LocalizedError {
        case revisionExhausted, unsupportedSchema, invalidHost

        var errorDescription: String? {
            switch self {
            case .revisionExhausted: "配置版本号已达上限"
            case .unsupportedSchema: "不支持此配置格式"
            case .invalidHost: "请将认证信息与代理主机分开填写"
            }
        }
    }

    private let fileURL: URL

    init(fileURL: URL = URL.applicationSupportDirectory
        .appending(path: "OpenProxy", directoryHint: .isDirectory)
        .appending(path: "routing.json")) {
        self.fileURL = fileURL
    }

    func loadConfig() throws -> RoutingConfig {
        do {
            var config = try ConfigCodec.decode(Data(contentsOf: fileURL))
            config.ownerUID = getuid()
            return config
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && error.code == NSFileReadNoSuchFileError {
            return RoutingConfig(ownerUID: getuid())
        }
    }

    // Keep read, increment and atomic replacement in one actor turn, including for stale UI drafts.
    func saveConfig(_ config: RoutingConfig) throws -> RoutingConfig {
        let previous = try loadConfig().revision
        guard previous < UInt64.max else { throw StoreError.revisionExhausted }
        var next = config
        next.ownerUID = getuid()
        next.revision = max(previous + 1, config.revision)
        let data = try Self.encode(next)
        let manager = FileManager.default
        try manager.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try data.write(to: fileURL, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        return next
    }

    // Persist only the typed routing model. Reject URL userinfo pasted into the host field.
    static func encode(_ config: RoutingConfig) throws -> Data {
        guard config.schemaVersion == RoutingConfig.currentSchemaVersion else {
            throw StoreError.unsupportedSchema
        }
        guard !config.proxies.contains(where: { $0.host.contains("@") }) else {
            throw StoreError.invalidHost
        }
        return try ConfigCodec.encode(config)
    }
}
