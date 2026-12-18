import Darwin
import Foundation
import NetworkExtension
import OpenProxyCore
import Synchronization

final class ProcessIdentityResolver: Sendable {
    // Darwin exposes the C declarations but does not autolink libbsm. Bind
    // the SDK functions once at provider construction, before any flow arrives.
    // Keep the system library loaded for the lifetime of these function pointers.
    private struct Audit: Sendable {
        typealias PID = @convention(c) (audit_token_t) -> pid_t
        typealias Version = @convention(c) (audit_token_t) -> Int32
        typealias UID = @convention(c) (audit_token_t) -> uid_t
        let audit_token_to_pid: PID
        let audit_token_to_pidversion: Version
        let audit_token_to_euid: UID

        static let shared = Audit()

        private init?() {
            guard let library = dlopen("/usr/lib/libbsm.0.dylib", RTLD_NOW | RTLD_LOCAL) else { return nil }
            guard let pid = dlsym(library, "audit_token_to_pid"),
                  let version = dlsym(library, "audit_token_to_pidversion"),
                  let uid = dlsym(library, "audit_token_to_euid") else {
                dlclose(library)
                return nil
            }
            audit_token_to_pid = unsafeBitCast(pid, to: PID.self)
            audit_token_to_pidversion = unsafeBitCast(version, to: Version.self)
            audit_token_to_euid = unsafeBitCast(uid, to: UID.self)
        }
    }

    private struct Key: Hashable {
        let pid: pid_t
        let version: Int32
    }

    private struct Entry {
        let identity: ProcessIdentity
        var lastUse: UInt64
    }

    private struct Cache {
        var entries: [Key: Entry] = [:]
        var clock: UInt64 = 0
    }

    private let cache = Mutex(Cache())
    private let capacity: Int
    private let audit = Audit.shared

    var isAvailable: Bool { audit != nil }

    init(capacity: Int = 512) {
        self.capacity = max(1, capacity)
    }

    func resolve(_ metadata: NEFlowMetaData) -> IdentityResolution {
        guard let audit, let bytes = metadata.sourceAppAuditToken,
              bytes.count == MemoryLayout<audit_token_t>.size else {
            return .unresolved(reason: "Missing or invalid audit token")
        }

        var token = bytes.withUnsafeBytes { $0.loadUnaligned(as: audit_token_t.self) }
        let key = Key(pid: audit.audit_token_to_pid(token), version: audit.audit_token_to_pidversion(token))
        let uid = audit.audit_token_to_euid(token)
        guard key.pid > 0, uid != uid_t.max else {
            return .unresolved(reason: "Invalid source process")
        }
        let signingID = metadata.sourceAppSigningIdentifier
        let signature = signingID.isEmpty ? nil : signingID

        // Recheck euid even on a hit. A process can change its effective UID.
        if let hit = cache.withLock({ cache -> ProcessIdentity? in
            guard let identity = cache.entries[key]?.identity,
                  identity.uid == uid, identity.signingIdentifier == signature else { return nil }
            cache.clock &+= 1
            cache.entries[key]?.lastUse = cache.clock
            return identity
        }) {
            return .resolved(hit)
        }

        // The token-aware syscall checks the PID generation. Never fall back to a bare PID.
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath_audittoken(&token, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(validating: buffer.prefix { $0 != 0 }, as: UTF8.self) : nil
        guard path != nil || signature != nil else {
            return .unresolved(reason: "No executable path or signing identifier")
        }
        let identity = ProcessIdentity(
            pid: key.pid, pidVersion: key.version, uid: uid,
            executablePath: path, signingIdentifier: signature
        )
        // Do not cache a transient path lookup failure. Scan for the LRU only on eviction.
        if path != nil {
            cache.withLock { cache in
                if cache.entries[key] == nil, cache.entries.count >= capacity,
                   let oldest = cache.entries.min(by: { $0.value.lastUse < $1.value.lastUse }) {
                    cache.entries.removeValue(forKey: oldest.key)
                }
                cache.clock &+= 1
                cache.entries[key] = Entry(identity: identity, lastUse: cache.clock)
            }
        }
        return .resolved(identity)
    }
}
