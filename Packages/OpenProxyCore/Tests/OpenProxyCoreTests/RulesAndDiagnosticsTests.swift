import Foundation
import Testing
import OpenProxyCore

private func destination(
    _ ip: String? = "203.0.113.8",
    host: String? = nil,
    port: UInt16 = 443,
    transport: TransportProtocol = .tcp
) -> DestinationContext {
    DestinationClassifier.classify(remoteIP: ip, remoteHostname: host, port: port, transport: transport)
}

@Suite("DestinationClassifier")
struct DestinationClassifierTests {
    @Test("IPv4 networks include both endpoints and exclude adjacent ranges")
    func ipv4Boundaries() {
        let samples: [(DestinationScope, [String])] = [
            (.loopback, ["127.0.0.0", "127.255.255.255"]),
            (.linkLocal, ["169.254.0.0", "169.254.255.255"]),
            (.privateLAN, [
                "10.0.0.0", "10.255.255.255", "172.16.0.0", "172.31.255.255",
                "192.168.0.0", "192.168.255.255"
            ]),
            (.tailscaleCGNAT, ["100.64.0.0", "100.127.255.255"]),
            (.multicastOrBroadcast, ["224.0.0.0", "239.255.255.255", "255.255.255.255"]),
            (.fakeIP, ["198.18.0.0", "198.19.255.255"]),
            (.publicInternet, [
                "126.255.255.255", "128.0.0.0", "169.253.255.255", "169.255.0.0",
                "9.255.255.255", "11.0.0.0", "172.15.255.255", "172.32.0.0",
                "192.167.255.255", "192.169.0.0", "100.63.255.255", "100.128.0.0",
                "223.255.255.255", "240.0.0.0", "255.255.255.254", "203.0.113.255",
                "198.17.255.255", "198.20.0.0", "203.0.113.8"
            ])
        ]
        for (scope, ips) in samples {
            for ip in ips {
                let plain = destination(ip)
                #expect(plain.remoteIP == ip)
                #expect(plain.scope == scope, "\(ip)")
                #expect(destination("[::FFFF:\(ip)%en0]") == plain)
            }
        }
    }

    @Test("IPv6 prefix lengths and Tailscale precedence within ULA")
    func ipv6Boundaries() {
        let samples: [(DestinationScope, [String])] = [
            (.loopback, ["::1", "[0:0:0:0:0:0:0:1]"]),
            (.linkLocal, ["fe80::", "FEBF:ffff:ffff:ffff:ffff:ffff:ffff:ffff"]),
            (.privateLAN, [
                "fc00::", "fdff:ffff:ffff:ffff:ffff:ffff:ffff:ffff",
                "fd7a:115c:a1df:ffff:ffff:ffff:ffff:ffff", "fd7a:115c:a1e1::"
            ]),
            (.tailscaleCGNAT, ["fd7a:115c:a1e0::", "FD7A:115C:A1E0:ffff:ffff:ffff:ffff:ffff"]),
            (.multicastOrBroadcast, ["ff00::", "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff"]),
            (.publicInternet, ["::2", "2001:db8::1", "fbff::", "fe00::", "fe7f::1", "fec0::1", "feff::"])
        ]
        for (scope, ips) in samples {
            for ip in ips {
                let context = destination(ip)
                #expect(context.remoteIP != nil, "\(ip)")
                #expect(context.scope == scope, "\(ip)")
            }
        }
    }

    @Test("Canonical literals, interface scopes and preferred dial target")
    func normalization() {
        #expect(DestinationClassifier.normalizeIP(" [FE80:0:0:0:0:0:0:12%en5] ") == "fe80::12")
        #expect(DestinationClassifier.normalizeIP("fe80::12%9") == "fe80::12")
        #expect(DestinationClassifier.normalizeIP("[::FFFF:7F00:1]") == "127.0.0.1")
        #expect(DestinationClassifier.normalizeIP(" [192.0.2.5] ") == "192.0.2.5")
        let scoped = destination("[fe80::1%en0]", host: " \t", port: 53, transport: .udp)
        #expect(scoped.preferredDialTarget == .ip("fe80::1", 53))
        #expect(scoped.transport == .udp)
        #expect(scoped.scope == .linkLocal)
        let named = destination("198.19.2.3", host: " api.example.com\n", port: 8443)
        #expect(named.scope == .fakeIP)
        #expect(named.preferredDialTarget == .host("api.example.com", 8443))
        #expect(destination(nil, host: "example.org").preferredDialTarget == .host("example.org", 443))
        #expect(destination(nil, host: "LocalHost.").scope == .loopback)
        #expect(destination(nil, host: "[::ffff:10.0.0.1]") == destination("10.0.0.1"))
        #expect(destination("198.18.1.1", host: "198.18.1.1").remoteHostname == nil)
    }

    @Test("Malformed literals cannot accidentally match an address prefix")
    func invalidLiterals() {
        for raw in ["", "  ", "127.evil.example", "127.0.0.1\0suffix", "10.0.0.256", "fe80:::1", "[::1]:80"] {
            let result = destination(raw)
            #expect(result.remoteIP == nil, "\(raw)")
            #expect(result.scope == .publicInternet)
            #expect(result.preferredDialTarget == nil)
        }
    }
}

private func process(
    _ path: String? = "/Applications/Example.app/Contents/MacOS/Example",
    signing: String? = "org.example",
    uid: UInt32 = 502
) -> IdentityResolution {
    .resolved(ProcessIdentity(
        pid: 84, uid: uid, executablePath: path,
        signingIdentifier: signing, bundleIdentifier: "org.example"
    ))
}

@Suite("Rules and hard bypass")
struct RulesTests {
    private let proxy = ProxyEndpoint(name: "Local", proto: .socks5, host: "127.0.0.1", port: 1080)
    private let bundle = AppTarget.bundlePrefix(
        bundlePath: "/System/Volumes/Data/Applications/Example.app/",
        bundleIdentifier: "org.example", signingIdentifier: "org.example"
    )
    private var rule: AppRule {
        AppRule(displayName: "Example", target: bundle, outlet: .proxy(proxy.id))
    }

    private func config(_ rules: [AppRule]) -> RoutingConfig {
        RoutingConfig(ownerUID: 502, isMasterEnabled: true, proxies: [proxy], appRules: rules)
    }

    private func evaluate(
        _ snapshot: CompiledRoutingSnapshot,
        _ identity: IdentityResolution = process(),
        _ target: DestinationContext = destination()
    ) -> MatchDecision {
        RuleMatcher.evaluate(snapshot: snapshot, identity: identity, destination: target)
    }

    @Test("Hard bypass reasons take priority even for an otherwise rejected flow")
    func bypassPriority() {
        var deny = rule
        deny.outlet = .reject
        var settings = config([deny])
        settings.bypassedLocalProxyTargets = [.signingIdentifier("org.local"), bundle]
        let endpoint = destination("127.0.0.1", port: 1080, transport: .udp)
        let unknown = IdentityResolution.unresolved(reason: "No audit token")
        let otherUser = process("/bin/tool", uid: 501)

        func snapshot(_ config: RoutingConfig) -> CompiledRoutingSnapshot {
            CompiledRoutingSnapshot(
                config: config, selfSigningIdentifiers: ["org.self"],
                selfBundlePrefixes: ["", "/Applications/OpenProxy.app/"]
            )
        }
        settings.isMasterEnabled = false
        #expect(evaluate(snapshot(settings), process(signing: "org.self"), endpoint).verdict == .passthrough(.masterDisabled))
        settings.isMasterEnabled = true
        let enabled = snapshot(settings)
        #expect(evaluate(enabled, process(signing: "org.self", uid: 501), endpoint).verdict == .passthrough(.selfProcess))
        #expect(evaluate(enabled, process("/applications/OpenProxy.app/Helper", signing: nil)).verdict == .passthrough(.selfProcess))
        #expect(evaluate(enabled, process("/Applications/OpenProxy.app.old/Helper")).verdict == .passthrough(.noMatchingRule))
        #expect(evaluate(enabled, process(uid: 501), endpoint).verdict == .passthrough(.registeredLocalProxyProcess))
        #expect(evaluate(enabled, process(nil, signing: "org.local")).verdict == .passthrough(.registeredLocalProxyProcess))
        #expect(evaluate(enabled, otherUser, endpoint).verdict == .passthrough(.upstreamProxyEndpoint))
        #expect(evaluate(enabled, unknown, endpoint).verdict == .passthrough(.upstreamProxyEndpoint))
        let localUDP = destination("127.0.0.2", transport: .udp)
        #expect(evaluate(enabled, otherUser, localUDP).verdict == .passthrough(.differentOwnerUID))
        #expect(evaluate(enabled, unknown, localUDP).verdict == .passthrough(.unresolvedIdentity))
        #expect(evaluate(enabled, process("/bin/tool"), localUDP).verdict == .passthrough(.loopbackDestination))
    }

    @Test("Normalized dynamic IPs, literal and DNS endpoints, exact ports")
    func upstreamExclusions() {
        let selected = rule
        var settings = config([selected])
        settings.destinationScopePolicy.bypassLoopback = false
        settings.proxies += [
            ProxyEndpoint(name: "V6", proto: .socks5, host: "[2001:0DB8::9]", port: 1234),
            ProxyEndpoint(name: "DNS", proto: .httpConnect, host: "Proxy.Example.", port: 3128)
        ]
        let snapshot = CompiledRoutingSnapshot(config: settings, dynamicUpstreamIPs: ["::ffff:203.0.113.22", "[2001:db8::10]"])
        for target in [
            destination("::ffff:127.0.0.1", port: 1080), destination("2001:db8::9", port: 1234),
            destination(host: "proxy.example", port: 3128), destination("203.0.113.22"), destination("2001:db8::10")
        ] {
            #expect(evaluate(snapshot, process(), target).verdict == .passthrough(.upstreamProxyEndpoint))
        }
        for target in [
            destination("127.0.0.1", port: 1081), destination("2001:db8::9"),
            destination(host: "proxy.example"), destination(host: "other.proxy.example", port: 3128)
        ] {
            #expect(evaluate(snapshot, process(), target).verdict == .relay(proxy.id, selected.id))
        }
    }

    @Test("UDP respects scope bypass and applies the selected app's protocol policy")
    func udp() {
        for policy in ProtocolPolicy.allCases {
            var selected = rule
            selected.protocolPolicy = policy
            let snapshot = CompiledRoutingSnapshot(config: config([selected]))
            let unmanaged = FlowVerdict.passthrough(.udpNotManagedInP0)
            let blocked = FlowVerdict.reject(selected.id, .udpBlockedForQUICFallback)
            let expected: (fake: FlowVerdict, internet: FlowVerdict) = switch policy {
            case .tcpOnly: (unmanaged, unmanaged)
            case .tcpAndUDP: (.reject(selected.id, .fakeIPWithoutHostname), .relay(proxy.id, selected.id))
            case .blockUDP443: (blocked, blocked)
            }
            #expect(evaluate(snapshot, process(), destination("198.18.0.1", transport: .udp)).verdict == expected.fake)
            #expect(evaluate(snapshot, process(), destination("10.0.0.5", transport: .udp)).verdict == .passthrough(.privateLANDestination))
            #expect(evaluate(snapshot, process(), destination("203.0.113.1", transport: .udp)).verdict == expected.internet)
        }
    }

    @Test("Each destination bypass switch is independent")
    func scopePolicy() {
        let selected = rule
        let settings = config([selected])
        let defaults = CompiledRoutingSnapshot(config: settings)
        let samples: [(String, BypassReason, WritableKeyPath<DestinationScopePolicy, Bool>)] = [
            ("127.0.0.12", .loopbackDestination, \.bypassLoopback),
            ("fe80::1%en0", .linkLocalDestination, \.bypassLinkLocal),
            ("fd00::2", .privateLANDestination, \.bypassPrivateLAN),
            ("fd7a:115c:a1e0::2", .tailscaleDestination, \.bypassTailscaleCGNAT),
            ("255.255.255.255", .multicastOrBroadcast, \.bypassMulticastAndBroadcast)
        ]
        for (ip, reason, toggle) in samples {
            #expect(evaluate(defaults, process(), destination(ip)).verdict == .passthrough(reason))
            var custom = settings
            custom.destinationScopePolicy[keyPath: toggle] = false
            let snapshot = CompiledRoutingSnapshot(config: custom)
            for (otherIP, otherReason, _) in samples {
                let expected: FlowVerdict = ip == otherIP ? .relay(proxy.id, selected.id) : .passthrough(otherReason)
                #expect(evaluate(snapshot, process(), destination(otherIP)).verdict == expected)
            }
        }
    }

    @Test("Bundle helpers match by path component, metadata cannot broaden a path rule")
    func bundleMatching() {
        let selected = rule
        let snapshot = CompiledRoutingSnapshot(config: config([selected]))
        let helper = process("/System/Volumes/Data/applications/EXAMPLE.app/Contents/Helpers/Helper", signing: "org.helper")
        let matched = evaluate(snapshot, helper)
        #expect(matched.verdict == .relay(proxy.id, selected.id))
        #expect(matched.matchedRuleName == selected.displayName)
        #expect(!matched.explanation.isEmpty)
        #expect(evaluate(snapshot, process(signing: nil)).verdict == .relay(proxy.id, selected.id))
        for path in [
            "/Applications/Example.app", "/Applications/Example.app.backup/Contents/MacOS/Example",
            "/Applications/Example.app/../Other.app/Contents/MacOS/Other", "/tmp/Example.app/Example"
        ] {
            #expect(evaluate(snapshot, process(path)).verdict == .passthrough(.noMatchingRule), "\(path)")
        }
        #expect(evaluate(snapshot, process(nil)).verdict == .passthrough(.noMatchingRule))
    }

    @Test("CLI and registered local proxy require an exact executable path")
    func executablePath() {
        var cli = rule
        cli.target = .executablePath(path: "/System/Volumes/Data/opt/bin/Tool", signingIdentifier: "org.example")
        var settings = config([cli])
        let snapshot = CompiledRoutingSnapshot(config: settings)
        let exact = process("/opt/bin/tool", signing: nil)
        #expect(evaluate(snapshot, exact).verdict == .relay(proxy.id, cli.id))
        for path in ["/opt/bin/tool-2", "/opt/bin/tool/main", "/usr/bin/tool"] {
            #expect(evaluate(snapshot, process(path)).verdict == .passthrough(.noMatchingRule))
        }
        settings.bypassedLocalProxyTargets = [cli.target]
        let bypass = CompiledRoutingSnapshot(config: settings)
        #expect(evaluate(bypass, exact).verdict == .passthrough(.registeredLocalProxyProcess))
        #expect(evaluate(bypass, process("/opt/bin/tool2")).verdict == .passthrough(.noMatchingRule))
    }

    @Test("Explicit signing identifiers are exact and empty targets cannot match")
    func signingIdentifier() {
        var selected = rule
        selected.target = .signingIdentifier("org.example")
        let snapshot = CompiledRoutingSnapshot(config: config([selected]))
        for identity in [process(nil), process("/tmp/AppTranslocation/123/d/Test.app/Contents/MacOS/Test")] {
            #expect(evaluate(snapshot, identity).verdict == .relay(proxy.id, selected.id))
        }
        for id in ["org.example.extra", "ORG.EXAMPLE", "", nil] {
            #expect(evaluate(snapshot, process(signing: id)).verdict == .passthrough(.noMatchingRule))
        }
        let empty: [AppTarget] = [
            .bundlePrefix(bundlePath: "", bundleIdentifier: nil, signingIdentifier: nil),
            .executablePath(path: "", signingIdentifier: nil), .signingIdentifier("")
        ]
        for target in empty {
            selected.target = target
            let invalid = CompiledRoutingSnapshot(config: config([selected]))
            #expect(evaluate(invalid, process("", signing: "")).verdict == .passthrough(.noMatchingRule))
        }
    }

    @Test("First enabled match wins, with distinct no-match, system default and reject decisions")
    func orderedRules() {
        var off = rule
        off.isEnabled = false
        var direct = rule
        direct.displayName = "Use system"
        direct.outlet = .systemDefault
        var deny = rule
        deny.outlet = .reject
        let snapshot = CompiledRoutingSnapshot(config: config([off, direct, deny]))
        let decision = evaluate(snapshot)
        #expect(decision.verdict == .passthrough(.explicitSystemDefaultRule))
        #expect(decision.matchedRuleName == direct.displayName)
        #expect(evaluate(CompiledRoutingSnapshot(config: config([off]))).verdict == .passthrough(.noMatchingRule))
        let blocked = evaluate(CompiledRoutingSnapshot(config: config([deny, direct])))
        #expect(blocked.verdict == .reject(deny.id, .rejectedByRule))
        #expect(blocked.matchedRuleName == deny.displayName)
    }

    @Test("Fake-IP diagnostic precedes proxy validation, while unselected flows stay untouched")
    func fakeIP() {
        let selected = rule
        let snapshot = CompiledRoutingSnapshot(config: config([selected]))
        let fake = destination("198.18.1.1")
        for target in [fake, destination("198.19.1.1", host: "   "), destination("198.19.1.1", host: "198.19.1.1")] {
            let result = evaluate(snapshot, process(), target)
            #expect(result.verdict == .reject(selected.id, .fakeIPWithoutHostname))
            #expect(result.explanation == ProxyFailureReason.fakeIPWithoutHostname.userFacingSummary)
        }
        let named = destination("198.19.1.1", host: "example.org")
        #expect(evaluate(snapshot, process(), named).verdict == .relay(proxy.id, selected.id))
        let unselected = evaluate(snapshot, process("/bin/unselected"), fake)
        #expect(unselected.verdict == .passthrough(.noMatchingRule))
        #expect(unselected.explanation.contains(ProxyFailureReason.fakeIPWithoutHostname.userFacingSummary))
        var direct = selected
        direct.outlet = .systemDefault
        let system = CompiledRoutingSnapshot(config: config([direct]))
        let passthrough = evaluate(system, process(), fake)
        #expect(passthrough.verdict == .passthrough(.explicitSystemDefaultRule))
        #expect(passthrough.explanation.contains(ProxyFailureReason.fakeIPWithoutHostname.userFacingSummary))
        var broken = selected
        broken.outlet = .proxy(UUID())
        let missing = CompiledRoutingSnapshot(config: config([broken]))
        #expect(evaluate(missing, process(), fake).verdict == .reject(broken.id, .fakeIPWithoutHostname))
        #expect(evaluate(missing).verdict == .reject(broken.id, .missingProxyReference))
        #expect(evaluate(snapshot, process(), destination(nil)).verdict == .reject(selected.id, .missingDialTarget))
    }

    @Test("Plaintext consent checks actual loopback addresses, for both protocols and either auth field")
    func plaintextAuth() {
        let selected = rule
        var settings = config([selected])
        for proto in ProxyProtocol.allCases {
            settings.proxies[0].proto = proto
            settings.proxies[0].username = proto == .socks5 ? "account" : nil
            settings.proxies[0].credentialKey = proto == .httpConnect ? "key" : nil
            for remote in ["proxy.example", "127.proxy.example", "192.168.1.2", "fd00::7"] {
                settings.proxies[0].host = remote
                settings.proxies[0].allowPlaintextRemoteAuth = false
                let denied = evaluate(CompiledRoutingSnapshot(config: settings))
                #expect(denied.verdict == .reject(selected.id, .plaintextRemoteAuthNotAllowed))
                settings.proxies[0].allowPlaintextRemoteAuth = true
                #expect(evaluate(CompiledRoutingSnapshot(config: settings)).verdict == .relay(proxy.id, selected.id))
            }
            settings.proxies[0].allowPlaintextRemoteAuth = false
            for local in ["localhost", "LOCALHOST.", "127.33.2.1", "[::1]", "[::ffff:127.1.1.1]"] {
                settings.proxies[0].host = local
                #expect(evaluate(CompiledRoutingSnapshot(config: settings)).verdict == .relay(proxy.id, selected.id))
            }
        }
        settings.proxies[0].host = "proxy.example"
        settings.proxies[0].credentialKey = nil
        #expect(evaluate(CompiledRoutingSnapshot(config: settings)).verdict == .relay(proxy.id, selected.id))
    }
}

@Suite("ConfigCodec")
struct ConfigCodecTests {
    private var config: RoutingConfig {
        let endpoint = ProxyEndpoint(
            name: "Remote", proto: .httpConnect, host: "proxy.example.org", port: 8080,
            username: "account-one", credentialKey: "ref-one", allowPlaintextRemoteAuth: true
        )
        let backup = ProxyEndpoint(
            name: "Backup", proto: .socks5, host: "::1", port: 1080,
            username: "account-two", credentialKey: "ref-two", isDefault: false
        )
        let rule = AppRule(displayName: "CLI", target: .executablePath(path: "/bin/test", signingIdentifier: nil),
                           outlet: .proxy(endpoint.id))
        return RoutingConfig(
            revision: 77, ownerUID: 502, isMasterEnabled: true, proxies: [endpoint, backup],
            appRules: [rule], bypassedLocalProxyTargets: [.signingIdentifier("org.local")],
            destinationScopePolicy: DestinationScopePolicy(bypassPrivateLAN: false)
        )
    }

    @Test("Round trip preserves credentials locally and ignores future root and nested fields")
    func roundTrip() throws {
        let original = config
        let data = try ConfigCodec.encode(original)
        #expect(try ConfigCodec.decode(data) == original)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var endpoints = try #require(json["proxies"] as? [[String: Any]])
        endpoints[0]["password"] = "foreign-secret"
        json["proxies"] = endpoints
        json["futureField"] = ["nested": true]
        let extended = try JSONSerialization.data(withJSONObject: json)
        let decoded = try ConfigCodec.decode(extended)
        #expect(decoded == original)
        let exported = try ConfigCodec.exportSanitizedJSON(decoded)
        #expect(!String(decoding: exported, as: UTF8.self).contains("foreign-secret"))
    }

    @Test("Missing, invalid and unsupported schema versions never load silently")
    func schema() throws {
        for version in [-1, 0, RoutingConfig.currentSchemaVersion + 1] {
            var invalid = config
            invalid.schemaVersion = version
            let data = try JSONEncoder().encode(invalid)
            let error = ConfigCodec.CodecError.unsupportedSchemaVersion(version)
            #expect(throws: error) { try ConfigCodec.decode(data) }
            #expect(throws: error) { try ConfigCodec.encode(invalid) }
            #expect(throws: error) { try ConfigCodec.exportSanitizedJSON(invalid) }
        }
        let data = try ConfigCodec.encode(config)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["schemaVersion"] = nil
        let missing = try JSONSerialization.data(withJSONObject: json)
        #expect(throws: DecodingError.self) { try ConfigCodec.decode(missing) }
        #expect(throws: DecodingError.self) { try ConfigCodec.decode(Data("{".utf8)) }
    }

    @Test("Sanitized export is importable and strips all usernames, credential references and consent")
    func sanitizedExport() throws {
        let original = config
        let exported = try ConfigCodec.exportSanitizedJSON(original)
        let text = String(decoding: exported, as: UTF8.self)
        for sensitive in ["credentialKey", "username", "account-one", "account-two", "ref-one", "ref-two"] {
            #expect(!text.contains(sensitive))
        }
        var expected = original
        for index in expected.proxies.indices {
            expected.proxies[index].username = nil
            expected.proxies[index].credentialKey = nil
            expected.proxies[index].allowPlaintextRemoteAuth = false
        }
        #expect(try ConfigCodec.decode(exported) == expected)
        #expect(original.proxies.allSatisfy { $0.requiresAuth })
    }
}

@Suite("Diagnostics")
struct DiagnosticsTests {
    private let draft = ConnectionEventDraft(
        appName: "private-app", signingIdentifier: "org.private.app", processPath: "/Users/example/tool",
        transport: .tcp, destination: "internal.example:8443", destinationSource: "sensitive-source",
        action: .failed, outletLabel: "user:pass@192.168.0.1", reason: "password=private\nsecond line",
        failureReason: .proxyAuthFailed, latencyMs: 42
    )

    @Test("Raw local history preserves every field, exported summary uses only typed values")
    func redaction() {
        let buffer = ConnectionLogBuffer()
        let first = buffer.append(draft)
        #expect(first.sequence == 1)
        #expect(first.appName == draft.appName)
        #expect(first.signingIdentifier == draft.signingIdentifier)
        #expect(first.processPath == draft.processPath)
        #expect(first.transport == draft.transport)
        #expect(first.destination == draft.destination)
        #expect(first.destinationSource == draft.destinationSource)
        #expect(first.action == draft.action)
        #expect(first.outletLabel == draft.outletLabel)
        #expect(first.reason == draft.reason)
        #expect(first.failureReason == draft.failureReason)
        #expect(first.latencyMs == draft.latencyMs)
        let second = buffer.append(ConnectionEventDraft(
            appName: "named-app", transport: .udp, destination: "10.5.2.1:53",
            action: .systemDefault, outletLabel: "private", reason: BypassReason.udpNotManagedInP0.rawValue
        ))
        #expect(first.id != second.id)
        #expect(second.destinationSource == "hostname")
        let page = buffer.fetch(sinceCursor: 0, maxEvents: 2)
        #expect(page.events == [first, second])
        let summary = ConnectionLogBuffer.redactedSummary(events: page.events)
        #expect(summary == "#1 tcp failed proxyAuthFailed 42ms\n#2 udp systemDefault udpNotManagedInP0")
        #expect(ConnectionLogBuffer.redactedSummary(events: []).isEmpty)
    }

    @Test("Repeated wrap, stale cursors, partial pages and cursor continuity across clear")
    func paging() {
        let buffer = ConnectionLogBuffer(capacity: 3)
        let empty = buffer.fetch(sinceCursor: 0, maxEvents: 1)
        #expect(empty.events.isEmpty)
        #expect(empty.nextCursor == 0)
        #expect(empty.droppedCount == 0)
        for i in 1...8 {
            let event = buffer.append(draft)
            #expect(event.sequence == UInt64(i))
        }
        let first = buffer.fetch(sinceCursor: 1, maxEvents: 2)
        #expect(first.events.map(\.sequence) == [6, 7])
        #expect(first.nextCursor == 7)
        #expect(first.droppedCount == 5)
        buffer.append(draft)
        let next = buffer.fetch(sinceCursor: first.nextCursor, maxEvents: .max)
        #expect(next.events.map(\.sequence) == [8, 9])
        #expect(next.nextCursor == 9)
        #expect(next.droppedCount == 6)
        let end = buffer.fetch(sinceCursor: next.nextCursor, maxEvents: 5)
        #expect(end.events.isEmpty)
        #expect(end.nextCursor == 9)
        buffer.clear()
        let cleared = buffer.fetch(sinceCursor: 0, maxEvents: .max)
        #expect(cleared.events.isEmpty)
        #expect(cleared.droppedCount == 0)
        let after = buffer.append(draft)
        #expect(after.sequence == 10)
        #expect(buffer.fetch(sinceCursor: 9, maxEvents: 1).events == [after])
    }

    @Test("Zero and negative limits, large cursors, disabled and single-slot storage")
    func bounds() {
        for capacity in [0, -1] {
            let buffer = ConnectionLogBuffer(capacity: capacity)
            buffer.append(draft)
            let page = buffer.fetch(sinceCursor: 0, maxEvents: 5)
            #expect(page.events.isEmpty)
            #expect(page.droppedCount == 1)
        }
        let one = ConnectionLogBuffer(capacity: 1)
        one.append(draft)
        let retained = one.append(draft)
        for limit in [Int.min, -1, 0] {
            let page = one.fetch(sinceCursor: 0, maxEvents: limit)
            #expect(page.events.isEmpty)
            #expect(page.nextCursor == 0)
        }
        let future = one.fetch(sinceCursor: .max, maxEvents: .max)
        #expect(future.events.isEmpty)
        #expect(future.nextCursor == .max)
        let page = one.fetch(sinceCursor: 0, maxEvents: .max)
        #expect(page.events == [retained])
        #expect(page.droppedCount == 1)
    }

    @Test("Concurrent producers and readers see monotonic bounded pages")
    func concurrentAccess() async {
        let buffer = ConnectionLogBuffer()
        let event = draft
        let sequences = await withTaskGroup(of: [UInt64].self) { group in
            for _ in 0..<8 {
                group.addTask {
                    var result = [UInt64]()
                    for _ in 0..<100 {
                        result.append(buffer.append(event).sequence)
                    }
                    let page = buffer.fetch(sinceCursor: 0, maxEvents: 15)
                    #expect(page.events.map(\.sequence) == Array((page.droppedCount + 1)...(page.droppedCount + 15)))
                    return result
                }
            }
            var all = [UInt64]()
            for await produced in group { all += produced }
            return all.sorted()
        }
        #expect(sequences == Array(UInt64(1)...800))
        let page = buffer.fetch(sinceCursor: 0, maxEvents: .max)
        #expect(page.events.map(\.sequence) == Array(UInt64(301)...800))
        #expect(page.nextCursor == 800)
        #expect(page.droppedCount == 300)
    }
}
