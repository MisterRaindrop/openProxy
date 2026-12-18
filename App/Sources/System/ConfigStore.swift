import Darwin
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
        try Self.writePrivateAtomically(data, to: fileURL)
        return next
    }

    private static func writePrivateAtomically(_ data: Data, to url: URL) throws {
        let staging = url.path + ".tmp." + UUID().uuidString
        let fd = Darwin.open(staging, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var closed = false
        defer {
            if !closed { Darwin.close(fd) }
        }
        do {
            guard Darwin.fchmod(fd, 0o600) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            try data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var written = 0
                while written < raw.count {
                    let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                    written += n
                }
            }
            guard Darwin.close(fd) == 0 else {
                closed = true
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            closed = true
            guard Darwin.rename(staging, url.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } catch {
            if !closed {
                Darwin.close(fd)
                closed = true
            }
            Darwin.unlink(staging)
            throw error
        }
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
