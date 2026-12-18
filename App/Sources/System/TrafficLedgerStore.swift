import Foundation
import OpenProxyCore

public actor TrafficLedgerStore: TrafficLedgerStoring {
    private enum StoreError: LocalizedError {
        case unsupportedSchema

        var errorDescription: String? { "不支持此流量账本格式" }
    }

    private let fileURL: URL

    public init(fileURL: URL = URL.applicationSupportDirectory
        .appending(path: "OpenProxy", directoryHint: .isDirectory)
        .appending(path: "traffic-ledger.json")) {
        self.fileURL = fileURL
    }

    public func loadLedger() throws -> TrafficLedger {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && error.code == NSFileReadNoSuchFileError {
            return TrafficLedger()
        }
        var ledger = try JSONDecoder().decode(TrafficLedger.self, from: data)
        guard ledger.schemaVersion == TrafficLedger.currentSchemaVersion else {
            throw StoreError.unsupportedSchema
        }
        let homeLower = FileManager.default.homeDirectoryForCurrentUser.path.lowercased()
        func expandKey(_ key: String) -> String {
            for prefix in ["bundle:", "exec:"] {
                guard key.hasPrefix(prefix) else { continue }
                let rest = String(key.dropFirst(prefix.count))
                if rest == "~" { return prefix + homeLower }
                if rest.hasPrefix("~/") { return prefix + homeLower + rest.dropFirst(1) }
            }
            return key
        }
        for (entryKey, entry) in ledger.entries {
            var expandedApps: [String: AppTrafficRecord] = [:]
            expandedApps.reserveCapacity(entry.apps.count)
            for (appKey, app) in entry.apps {
                let restoredKey = expandKey(appKey)
                var record = app
                record.id = expandKey(app.id)
                expandedApps[restoredKey] = record
            }
            ledger.entries[entryKey]?.apps = expandedApps
        }
        for (sessionKey, wm) in ledger.sessionWatermarks {
            var expanded: [String: TrafficLedger.AppWatermark] = [:]
            expanded.reserveCapacity(wm.apps.count)
            for (appKey, appWM) in wm.apps {
                expanded[expandKey(appKey)] = appWM
            }
            ledger.sessionWatermarks[sessionKey]?.apps = expanded
        }
        return ledger
    }

    public func saveLedger(_ ledger: TrafficLedger) throws {
        guard ledger.schemaVersion == TrafficLedger.currentSchemaVersion else {
            throw StoreError.unsupportedSchema
        }
        let manager = FileManager.default
        let home = manager.homeDirectoryForCurrentUser.path
        let homeLower = home.lowercased()
        func displayPath(_ path: String) -> String {
            if path == home { return "~" }
            guard path.hasPrefix(home + "/") else { return path }
            return "~" + path.dropFirst(home.count)
        }
        func redactKey(_ key: String) -> String {
            for prefix in ["bundle:", "exec:"] {
                guard key.hasPrefix(prefix) else { continue }
                let rest = String(key.dropFirst(prefix.count))
                if rest == homeLower { return prefix + "~" }
                if rest.hasPrefix(homeLower + "/") {
                    return prefix + "~" + rest.dropFirst(homeLower.count)
                }
            }
            return key
        }

        // Redact user home prefix in both display paths and persisted attribution/watermark keys.
        var sanitized = ledger
        for (key, entry) in ledger.entries {
            var redactedApps: [String: AppTrafficRecord] = [:]
            redactedApps.reserveCapacity(entry.apps.count)
            for (appKey, app) in entry.apps {
                let rKey = redactKey(appKey)
                var record = app
                record.id = redactKey(app.id)
                record.bundlePath = app.bundlePath.map(displayPath)
                record.processPath = app.processPath.map(displayPath)
                redactedApps[rKey] = record
            }
            sanitized.entries[key]?.apps = redactedApps
        }
        for (sessionKey, wm) in ledger.sessionWatermarks {
            var redactedWM: [String: TrafficLedger.AppWatermark] = [:]
            redactedWM.reserveCapacity(wm.apps.count)
            for (appKey, appWM) in wm.apps {
                redactedWM[redactKey(appKey)] = appWM
            }
            sanitized.sessionWatermarks[sessionKey]?.apps = redactedWM
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(sanitized)
        try manager.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try data.write(to: fileURL, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
