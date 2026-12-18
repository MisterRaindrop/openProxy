import Foundation
import Network
import OpenProxyCore

private let usage = """
Usage:
  openproxy-cli status
  openproxy-cli list-apps
  openproxy-cli list-proxies [--show-remote-hosts]
  openproxy-cli list-rules
  openproxy-cli traffic-stats
  openproxy-cli dry-run --app NAME --host HOST --port PORT --proto tcp|udp
  openproxy-cli export-sanitized
  openproxy-cli export-redacted
  openproxy-cli --mcp

Read-only CLI for querying the local OpenProxy configuration as JSON.
list-proxies uses listing-local labels and hides non-loopback hosts by default.
export-sanitized preserves routing targets for migration. Use export-redacted for public reports.
traffic-stats reports saved current-period usage and the five busiest apps per proxy.
Dry-run evaluates rules offline without opening network connections.
--mcp runs a newline-delimited JSON-RPC 2.0 MCP server over stdio.
Both MCP export tools return privacy-redacted JSON. openproxy_list_rules returns the configured rules without redaction.
"""

private typealias Object = [String: Any]
private enum QueryError: Error { case invalidArguments, unreadableConfig, unreadableLedger }

private func encodeJSON(_ value: some Encodable) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(value)
}

private func validHost(_ host: String) -> Bool {
    guard !host.isEmpty, host.utf8.count <= 255 else { return false }
    if host.contains(":") {
        let bracketed = host.hasPrefix("[") && host.hasSuffix("]")
        return IPv6Address(bracketed ? String(host.dropFirst().dropLast()) : host) != nil
    }
    return host.unicodeScalars.allSatisfy {
        CharacterSet.alphanumerics.contains($0) || ".-_".unicodeScalars.contains($0)
    }
}

// Read afresh for every MCP call. Decode only the routing model, never forward the source JSON
// or decoding errors (which could contain imported, unrecognized fields).
private func loadConfig() throws -> RoutingConfig? {
    let url = URL.applicationSupportDirectory.appending(path: "OpenProxy/routing.json")
    do {
        var config = try ConfigCodec.decode(Data(contentsOf: url))
        for i in config.proxies.indices {
            // Defend against hand-edited files containing an authenticated URL in a display field.
            let host = config.proxies[i].host.trimmingCharacters(in: .whitespacesAndNewlines)
            if !validHost(host) { config.proxies[i].host = "[redacted]" }
            let name = config.proxies[i].name
            if name.contains("@") && name.contains(":") { config.proxies[i].name = "[redacted]" }
            if let sshHost = config.proxies[i].sshTunnel?.remoteHost.trimmingCharacters(in: .whitespacesAndNewlines),
               !validHost(sshHost) {
                config.proxies[i].sshTunnel?.remoteHost = "[redacted]"
            }
            if let host = config.proxies[i].hysteria2?.serverHost, !validHost(host) {
                config.proxies[i].hysteria2?.serverHost = "[redacted]"
            }
            if let host = config.proxies[i].vlessReality?.serverHost, !validHost(host) {
                config.proxies[i].vlessReality?.serverHost = "[redacted]"
            }
        }
        return config
    } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
        return nil
    } catch {
        throw QueryError.unreadableConfig
    }
}

private func loadTrafficLedger() throws -> TrafficLedger {
    let url = URL.applicationSupportDirectory.appending(path: "OpenProxy/traffic-ledger.json")
    do {
        let ledger = try JSONDecoder().decode(TrafficLedger.self, from: Data(contentsOf: url))
        guard ledger.schemaVersion == TrafficLedger.currentSchemaVersion else { throw QueryError.unreadableLedger }
        return ledger
    } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
        return TrafficLedger()
    } catch {
        throw QueryError.unreadableLedger
    }
}

// IDs can contain home paths, and proxy names can embed hosts. Export only the
// proxy UUID, counters and plain app labels, even for hand-edited ledgers.
private func trafficAppSummary(_ app: AppTrafficRecord) -> Object {
    let safeCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_+()"))
    let isPlainName = app.displayName.unicodeScalars.allSatisfy { safeCharacters.contains($0) }
    return [
        "displayName": isPlainName ? app.displayName : "[redacted]",
        "bytesUp": app.bytesUp, "bytesDown": app.bytesDown,
        "totalBytes": app.totalBytes, "flowCount": app.flowCount
    ]
}

private func trafficStatsJSON(for config: RoutingConfig) throws -> Data {
    let ledger = try loadTrafficLedger()
    let now = Date()
    let proxies = config.proxies.sorted { $0.id.uuidString < $1.id.uuidString }
    let rows = try proxies.map { proxy -> Object in
        let summary = ledger.summary(for: proxy, now: now)
        let period = TrafficBillingPeriod.current(resetDay: proxy.quotaPolicy?.resetDayOfMonth ?? 1, now: now)
        guard summary.periodKey == period.periodKey, summary.proxyID == proxy.id else { throw QueryError.unreadableLedger }
        let quota = proxy.quotaPolicy.flatMap { $0.isEnabled ? $0 : nil }
        let exceeded = summary.bypassedForPeriodKey != summary.periodKey
            && quota?.isExceeded(bytesUp: summary.bytesUp, bytesDown: summary.bytesDown) == true
        return [
            "proxyID": proxy.id.uuidString, "periodKey": summary.periodKey,
            "bytesUp": summary.bytesUp, "bytesDown": summary.bytesDown, "totalBytes": summary.totalBytes,
            "quotaLimitBytes": quota?.monthlyLimitBytes as Any, "quotaDirection": quota?.direction.rawValue as Any,
            "isQuotaExceeded": exceeded,
            "topApps": summary.sortedAppsByTotal.prefix(5).map(trafficAppSummary)
        ]
    }
    return try JSONSerialization.data(withJSONObject: rows, options: .sortedKeys)
}

private enum ExtensionStatus: String {
    case enabled, disabled, requiresApproval, needsRestart, installed, notInstalled, unavailable

    static func inspect() -> Self {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/systemextensionsctl")
        process.arguments = ["list"]
        process.environment = ["LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        do {
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
            defer { timeout.cancel() }
            let data = try output.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return .unavailable }
            return parse(String(decoding: data, as: UTF8.self))
        } catch {
            return .unavailable
        }
    }

    // Never expose raw systemextensionsctl lines, signing teams or unrelated extension names.
    static func parse(_ listing: String) -> Self {
        let exactID = ProcessInfo.processInfo.environment["OPENPROXY_EXTENSION_BUNDLE_ID"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        var status = Self.notInstalled
        for line in listing.lowercased().split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            let matched: Bool
            if let exactID, !exactID.isEmpty {
                matched = fields.contains(where: { $0 == exactID })
            } else {
                matched = fields.contains(where: {
                    $0.hasSuffix(".openproxy.extension") || $0 == "openproxy.extension"
                        || $0 == "openproxyextension"
                })
            }
            guard matched else { continue }
            if line.contains("[activated enabled]") { return .enabled }
            if line.contains("waiting for user") { status = .requiresApproval }
            else if line.contains("on reboot") { status = .needsRestart }
            else if line.contains("disabled") { status = .disabled }
            else { status = .installed }
        }
        return status
    }
}

private func statusSummary() throws -> Data {
    var result: Object = ["systemExtension": ExtensionStatus.inspect().rawValue]
    do {
        if let config = try loadConfig() {
            result["configuration"] = "loaded"
            result["schemaVersion"] = config.schemaVersion
            result["revision"] = config.revision
            result["isMasterEnabled"] = config.isMasterEnabled
            result["hasAnyEnabledProxyRule"] = config.hasAnyEnabledProxyRule
            result["hasAnyEnabledUDPRule"] = config.hasAnyEnabledUDPRule
            result["proxyCount"] = config.proxies.count
            result["appRuleCount"] = config.appRules.count
            result["domainRuleCount"] = config.domainRules.count
            result["profileCount"] = config.profiles.count
        } else {
            result["configuration"] = "missing"
        }
    } catch {
        result["configuration"] = "unreadable"
    }
    return try JSONSerialization.data(withJSONObject: result, options: .sortedKeys)
}

// JSONSerialization bridges both booleans and integers to NSNumber.
private func integer(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    return Int(exactly: number)
}

private func dryRunRequest(_ arguments: Object) throws -> DryRunRequest {
    guard arguments.count == 4,
          let app = arguments["app"] as? String, !app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          let host = arguments["host"] as? String, validHost(host),
          let number = integer(arguments["port"]), let port = UInt16(exactly: number), port > 0,
          let proto = arguments["proto"] as? String, let transport = TransportProtocol(rawValue: proto)
    else { throw QueryError.invalidArguments }
    return DryRunRequest(appName: app, host: host, port: port, transport: transport)
}

private func proxyListing(_ proxies: [ProxyEndpoint], showRemoteHosts: Bool) throws -> Data {
    func listedHost(_ host: String, port: UInt16) -> String {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validHost(host) else { return "[redacted]" }
        let destination = DestinationClassifier.classify(
            remoteIP: nil, remoteHostname: host, port: port, transport: .tcp
        )
        return showRemoteHosts || destination.scope == .loopback ? host : "[redacted]"
    }

    // Generated names can contain hosts. Keep fallback links without emitting names or UUIDs.
    let labels = Dictionary(
        proxies.enumerated().map { ($0.element.id, "proxy-\($0.offset + 1)") },
        uniquingKeysWith: { first, _ in first }
    )
    let rows = proxies.map { proxy -> Object in
        var entry: Object = [
            "id": labels[proxy.id] as Any, "name": labels[proxy.id] as Any, "proto": proxy.proto.rawValue,
            "host": listedHost(proxy.host, port: proxy.port), "port": proxy.port, "isDefault": proxy.isDefault,
            "requiresAuth": proxy.requiresAuth, "isSSHTunnel": proxy.isSSHTunnel,
            "isHysteria2": proxy.isHysteria2, "isVLESSReality": proxy.isVLESSReality
        ]
        if let host = proxy.managedRemoteHost, let port = proxy.managedRemotePort {
            let remoteHost = listedHost(host, port: port)
            entry["remoteHost"] = remoteHost
            entry["remotePort"] = port
            if proxy.isSSHTunnel {
                entry["sshRemoteHost"] = remoteHost
                entry["sshRemotePort"] = port
            }
        }
        entry["fallbackProxyID"] = proxy.fallbackProxyID.flatMap { labels[$0] }
        return entry
    }
    return try JSONSerialization.data(withJSONObject: rows, options: .sortedKeys)
}

private enum Command: String {
    case status
    case listApps = "list-apps"
    case listProxies = "list-proxies"
    case listRules = "list-rules"
    case trafficStats = "traffic-stats"
    case dryRun = "dry-run"
    case exportSanitized = "export-sanitized"
    case exportRedacted = "export-redacted"

    func run(_ arguments: Object, showRemoteHosts: Bool = false) throws -> Data {
        guard self == .dryRun || arguments.isEmpty else { throw QueryError.invalidArguments }
        // Match ConfigStore's empty first-run configuration without creating any files.
        func config() throws -> RoutingConfig {
            try loadConfig() ?? RoutingConfig(ownerUID: getuid())
        }
        switch self {
        case .status:
            return try statusSummary()
        case .listApps:
            return try encodeJSON(config().appRules)
        case .listProxies:
            return try proxyListing(config().proxies, showRemoteHosts: showRemoteHosts)
        case .listRules:
            return try encodeJSON(config().domainRules)
        case .trafficStats:
            return try trafficStatsJSON(for: config())
        case .dryRun:
            // Authentication policy affects matching. Only the resulting decision leaves this process.
            let request = try dryRunRequest(arguments)
            return try encodeJSON(DryRunEvaluator.evaluate(config: config(), request: request))
        case .exportSanitized:
            return try ConfigCodec.exportSanitizedJSON(config())
        case .exportRedacted:
            return try ConfigCodec.exportPrivacyRedactedJSON(config())
        }
    }
}

private enum MCP {
    // Explicit allowlist: adding another CLI command never exposes it to MCP.
    private static let tools: [(name: String, command: Command, description: String)] = [
        ("openproxy_status", .status, "Query saved OpenProxy configuration summary and system extension installation state"),
        ("openproxy_list_rules", .listRules, "List routing rules in evaluation order, including unredacted domains, IP/CIDR targets, and ports."),
        ("openproxy_dry_run", .dryRun, "Evaluate routing rules offline for an app and target host/port/protocol without network access"),
        ("openproxy_export_redacted", .exportRedacted, "Export privacy-redacted JSON for public reports. Removes credentials and domain rules and masks proxy hosts, app paths, and signing IDs."),
        ("openproxy_export_sanitized", .exportRedacted, "Alias of openproxy_export_redacted. Returns the same privacy-redacted JSON. Use the local CLI export-sanitized command for migration.")
    ]

    private static func schema(for command: Command) -> Object {
        var properties: Object = [:]
        if command == .dryRun {
            properties = [
                "app": ["type": "string", "minLength": 1, "description": "Application display name or bundle/signing identifier"],
                "host": ["type": "string", "minLength": 1, "description": "Target domain name or IP address"],
                "port": ["type": "integer", "minimum": 1, "maximum": 65535],
                "proto": ["type": "string", "enum": ["tcp", "udp"]]
            ]
        }
        return [
            "type": "object", "properties": properties,
            "required": properties.keys.sorted(), "additionalProperties": false
        ]
    }

    private static func failure(_ code: Int, _ message: String, id: Any = NSNull()) -> Object {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    static func reply(to line: String, initialized: inout Bool) -> Object? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed)
        else { return failure(-32700, "Parse error") }
        guard let request = json as? Object, request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else { return failure(-32600, "Invalid Request") }
        // Notifications (including notifications/initialized) never receive a response.
        guard let id = request["id"] else { return nil }
        guard id is String || integer(id) != nil else { return failure(-32600, "Invalid Request") }
        guard let params = (request["params"] ?? Object()) as? Object else {
            return failure(-32602, "Invalid params", id: id)
        }

        let result: Object
        switch method {
        case "initialize":
            initialized = true
            let preferred = "2025-11-25"
            let versions = ["2024-11-05", "2025-03-26", "2025-06-18", preferred]
            let version = params["protocolVersion"] as? String ?? preferred
            result = [
                "protocolVersion": versions.contains(version) ? version : preferred,
                "serverInfo": ["name": "openproxy-cli", "version": "0.1.0"],
                "capabilities": ["tools": ["listChanged": false]]
            ]
        case "ping":
            result = [:]
        case "tools/list":
            guard initialized else { return failure(-32002, "Server not initialized", id: id) }
            result = ["tools": tools.map { tool -> Object in
                [
                    "name": tool.name, "description": tool.description,
                    "inputSchema": schema(for: tool.command),
                    "annotations": ["readOnlyHint": true, "destructiveHint": false, "openWorldHint": false]
                ]
            }]
        case "tools/call":
            guard initialized else { return failure(-32002, "Server not initialized", id: id) }
            guard let name = params["name"] as? String, let tool = tools.first(where: { $0.name == name }),
                  let arguments = (params["arguments"] ?? Object()) as? Object else {
                return failure(-32602, "Invalid tool or arguments", id: id)
            }
            do {
                let text = String(decoding: try tool.command.run(arguments), as: UTF8.self)
                result = ["content": [["type": "text", "text": text]], "isError": false]
            } catch QueryError.invalidArguments {
                return failure(-32602, "Invalid tool arguments", id: id)
            } catch {
                result = ["content": [["type": "text", "text": "Unable to read or export OpenProxy configuration"]], "isError": true]
            }
        default:
            return failure(-32601, "Method not found", id: id)
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func serve() throws {
        var initialized = false
        while let line = readLine() {
            try autoreleasepool {
                guard let response = reply(to: line, initialized: &initialized) else { return }
                let data = try JSONSerialization.data(withJSONObject: response, options: .withoutEscapingSlashes)
                try writeLine(data)
            }
        }
    }
}

private func writeLine(_ data: Data) throws {
    var line = data
    line.append(0x0a)
    try FileHandle.standardOutput.write(contentsOf: line)
}

private func runCLI(_ args: [String]) throws {
    if args.isEmpty || args == ["--help"] || args == ["-h"] {
        try writeLine(Data(usage.utf8))
        return
    }
    if args == ["--mcp"] {
        try MCP.serve()
        return
    }
    guard let command = Command(rawValue: args[0]) else { throw QueryError.invalidArguments }
    if command == .listProxies, args.dropFirst() == ["--show-remote-hosts"] {
        try writeLine(command.run([:], showRemoteHosts: true))
        return
    }
    var options: Object = [:]
    var iterator = args.dropFirst().makeIterator()
    while let flag = iterator.next() {
        guard ["--app", "--host", "--port", "--proto"].contains(flag),
              let value = iterator.next(), !value.hasPrefix("--") else { throw QueryError.invalidArguments }
        let key = String(flag.dropFirst(2))
        guard options[key] == nil else { throw QueryError.invalidArguments }
        if key == "port" {
            guard let port = UInt16(value) else { throw QueryError.invalidArguments }
            options[key] = port
        } else {
            options[key] = value
        }
    }
    try writeLine(command.run(options))
}

do {
    try runCLI(Array(CommandLine.arguments.dropFirst()))
} catch QueryError.invalidArguments {
    FileHandle.standardError.write(Data("Invalid arguments\n\(usage)\n".utf8))
    exit(2)
} catch QueryError.unreadableLedger {
    FileHandle.standardError.write(Data("Unable to read OpenProxy traffic ledger\n".utf8))
    exit(1)
} catch {
    FileHandle.standardError.write(Data("Unable to read OpenProxy configuration or write output\n".utf8))
    exit(1)
}
