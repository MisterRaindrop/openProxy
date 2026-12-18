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
        let ledger = try JSONDecoder().decode(TrafficLedger.self, from: data)
        guard ledger.schemaVersion == TrafficLedger.currentSchemaVersion else {
            throw StoreError.unsupportedSchema
        }
        return ledger
    }

    public func saveLedger(_ ledger: TrafficLedger) throws {
        guard ledger.schemaVersion == TrafficLedger.currentSchemaVersion else {
            throw StoreError.unsupportedSchema
        }
        let manager = FileManager.default
        let home = manager.homeDirectoryForCurrentUser.path
        func displayPath(_ path: String) -> String {
            if path == home { return "~" }
            guard path.hasPrefix(home + "/") else { return path }
            return "~" + path.dropFirst(home.count)
        }

        // App IDs and dictionary keys must still match the session watermarks after a reload.
        var sanitized = ledger
        for (key, entry) in ledger.entries {
            sanitized.entries[key]?.apps = entry.apps.mapValues { app in
                var record = app
                record.bundlePath = app.bundlePath.map(displayPath)
                record.processPath = app.processPath.map(displayPath)
                return record
            }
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
