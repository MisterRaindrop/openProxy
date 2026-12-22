import Foundation
import OpenProxyCore
import Testing

@Suite("Domain and Network Pattern Rules")
struct P1DomainRulesTests {
    @Test("Exact domains, suffix boundaries, wildcard apex, case and trailing dot")
    func domains() {
        for pattern in ["*.Example.com.", ".example.com"] {
            for host in ["example.com", "a.Example.com.", "a.b.example.com"] {
                #expect(DomainPatternMatcher.matches(pattern: pattern, hostname: host, ip: nil))
            }
            for host in ["not-example.com", "example.com.invalid", "a..example.com", "example.com\0", ""] {
                #expect(!DomainPatternMatcher.matches(pattern: pattern, hostname: host, ip: nil))
            }
        }
        #expect(DomainPatternMatcher.matches(pattern: " API.EXAMPLE. ", hostname: "api.example", ip: "192.0.2.8"))
        #expect(!DomainPatternMatcher.matches(pattern: "api.example", hostname: "x.api.example", ip: nil))
        #expect(!DomainPatternMatcher.matches(pattern: "*.example", hostname: nil, ip: "192.0.2.8"))
    }

    @Test("IP literals and CIDRs respect address families and partial prefix bytes")
    func networks() {
        let samples: [(String, String, Bool)] = [
            ("192.168.0.0/16", "192.168.255.255", true),
            ("192.168.0.0/16", "::ffff:192.168.0.1", true),
            ("192.168.0.0/16", "192.169.0.0", false),
            ("192.0.2.129/25", "192.0.2.128", true),
            ("192.0.2.129/25", "192.0.2.127", false),
            ("192.0.2.1/32", "192.0.2.2", false),
            ("192.0.2.8", "192.0.2.8", true),
            ("0.0.0.0/0", "203.0.113.5", true),
            ("0.0.0.0/0", "2001:db8::1", false),
            ("fd00::/8", "[FDFF:1234::1]", true),
            ("fd00::/8", "fcff::1", false),
            ("2001:db8:0:0:8000::/65", "2001:db8::ffff:0:0:1", true),
            ("2001:db8:0:0:8000::/65", "2001:db8::7fff:0:0:1", false),
            ("2001:db8::1/128", "2001:0DB8::1", true),
            ("2001:db8::1", "2001:db8::2", false),
            ("::/0", "fd12::8", true), ("::/0", "192.0.2.1", false)
        ]
        for (pattern, ip, expected) in samples {
            #expect(DomainPatternMatcher.matches(pattern: pattern, hostname: "site.example", ip: ip) == expected,
                    "\(pattern) / \(ip)")
        }
        for pattern in ["", "*", "*.", "*.example/*", "192.0.2.1/33", "192.0.2.1/-1", "192.0.2.1/+0",
                        "192.0.2.1/", "192.0.2.1/0/0", "fd00::/129", "bad/0", "192.0.2.1\0/0"] {
            #expect(!DomainPatternMatcher.matches(pattern: pattern, hostname: "site.example", ip: "192.0.2.1"))
        }
    }
}

private func vector(_ bytes: [UInt8], width: Int = 2) -> [UInt8] {
    let size = (0..<width).reversed().map { UInt8(truncatingIfNeeded: bytes.count >> (8 * $0)) }
    return size + bytes
}

private func sni(_ name: String) -> [UInt8] {
    let list = vector([0] + vector(Array(name.utf8)))
    return [0, 0] + vector(list)
}

private func clientHello(extensions: [UInt8]?) -> [UInt8] {
    var hello: [UInt8] = [3, 3] // legacy_version
    hello += Array(0..<32) // random
    hello += vector([0xde, 0xad, 0xbe, 0xef], width: 1)
    hello += vector([0x13, 1, 0xc0, 0x2f])
    hello += [1, 0] // null compression
    if let extensions { hello += vector(extensions) }
    return [1] + vector(hello, width: 3)
}

private func tlsRecord(_ bytes: [UInt8]) -> Data {
    Data([0x16, 3, 1] + vector(bytes))
}

@Suite("TLS SNI and HTTP Host Extraction")
struct P1SNITests {
    private let versions: [UInt8] = [0, 43, 0, 5, 4, 3, 4, 3, 3]
    private let groups: [UInt8] = [0, 10, 0, 4, 0, 2, 0, 29]

    @Test("TLS 1.2/1.3 ClientHello, fragmented handshake headers and records, all TCP splits")
    func splitClientHello() {
        let serverName = sni("Api.Example.com")
        let hello = clientHello(extensions: versions + serverName + groups)
        let fragmented = tlsRecord(Array(hello.prefix(2))) + tlsRecord(Array(hello[2..<70]))
            + tlsRecord(Array(hello.dropFirst(70)))
        for bytes in [tlsRecord(clientHello(extensions: serverName)), tlsRecord(hello), fragmented] {
            for n in 0..<bytes.count {
                #expect(TLSSNIExtractor.extractHostname(from: bytes.prefix(n)) == .needMoreBytes, "split \(n)")
            }
            #expect(TLSSNIExtractor.extractHostname(from: bytes) == .found("api.example.com"))
            let slice = (Data([0, 0]) + bytes + Data([0x17, 3, 3])).dropFirst(2)
            #expect(TLSSNIExtractor.extractHostname(from: slice) == .found("api.example.com"))
        }
    }

    @Test("Complete malformed fields cannot borrow bytes from another extension or record")
    func malformedTLS() {
        let valid = sni("example.com")
        for index in [2, 4, 7] { // extension, server_name_list, host_name
            var bad = valid
            bad[index] = 0xff
            let bytes = tlsRecord(clientHello(extensions: bad + groups)) + tlsRecord(clientHello(extensions: valid))
            #expect(TLSSNIExtractor.extractHostname(from: bytes) == .notApplicable)
        }
        for fields in [versions, valid + valid, valid + [0], sni(""), sni("127.0.0.1"), sni("a\0b"),
                       sni("a/b"), sni("a..b"), sni(String(repeating: "x", count: 64) + ".example")] {
            #expect(TLSSNIExtractor.extractHostname(from: tlsRecord(clientHello(extensions: fields))) == .notApplicable)
        }
        for bytes in [Data([0x17, 3, 3]), Data([0x16, 1]), Data([0x16, 3, 3, 0x40, 1]),
                      tlsRecord([]), tlsRecord([2, 0, 0, 0]), tlsRecord([2, 0, 0, 0]).prefix(6),
                      tlsRecord([1, 0xff, 0xff, 0xff]),
                      tlsRecord(clientHello(extensions: nil)), tlsRecord([1, 0]) + Data([0x17])] {
            #expect(TLSSNIExtractor.extractHostname(from: bytes) == .notApplicable)
        }
    }

    @Test("A partial field inside a complete ClientHello cannot request more stream bytes")
    func incompleteFields() {
        let body = clientHello(extensions: versions + sni("example.com") + groups).dropFirst(4)
        for n in 0..<body.count {
            let truncated = tlsRecord([1] + vector(Array(body.prefix(n)), width: 3))
            #expect(TLSSNIExtractor.extractHostname(from: truncated) == .notApplicable, "length \(n)")
        }
        // A byte per TLS record, including splits inside every length prefix.
        let hello = clientHello(extensions: versions + sni("example.com"))
        let bytes = hello.reduce(into: Data()) { $0.append(tlsRecord([$1])) }
        #expect(TLSSNIExtractor.extractHostname(from: bytes) == .found("example.com"))
    }

    @Test("HTTP headers split anywhere, mixed case, OWS, ports, IPv6 and binary body")
    func httpHost() {
        let request = Data("POST /path HTTP/1.1\r\nX-Host: wrong\r\nhOsT:\tApi.Example.com.:8080 \r\n\r\n".utf8)
        for n in 0..<request.count {
            #expect(TLSSNIExtractor.extractHostname(from: request.prefix(n)) == .needMoreBytes, "split \(n)")
        }
        let slice = (Data([0, 0]) + request + Data([0xff, 0])).dropFirst(2)
        #expect(TLSSNIExtractor.extractHostname(from: slice) == .found("api.example.com"))
        let ipv6 = Data("GET / HTTP/1.0\r\nHost: [2001:0DB8::1]:80\r\n\r\n".utf8)
        #expect(TLSSNIExtractor.extractHostname(from: ipv6) == .found("2001:db8::1"))
        let custom = Data("CHECKOUT /resource HTTP/1.1\r\nHost: example.org\r\n\r\n".utf8)
        #expect(TLSSNIExtractor.extractHostname(from: custom.prefix(12)) == .needMoreBytes)
        #expect(TLSSNIExtractor.extractHostname(from: custom) == .found("example.org"))
    }

    @Test("Non-HTTP, response, body, duplicate or invalid Host never supply a name")
    func nonRequests() {
        for text in ["SSH-2.0", "not http", "HTTP/1.1 200 OK\r\nHost: example.org\r\n\r\n",
                     "GET / HTTP/1.1\r\nX: bad\0value\r\nHost: example.org\r\n\r\n",
                     "GET / HTTP/1.1\r\nHost : wrong\r\nHost: example.org\r\n\r\n",
                     "GET / HTTP/1.1\r\n\r\nHost: body.example\r\n", "GET / bad\r\nHost: injected\r\n\r\n"] {
            #expect(TLSSNIExtractor.extractHostname(from: Data(text.utf8)) == .notApplicable)
        }
        for value in ["", ":80", "bad host", "a@host", "host:70000", "[::1", "a\0b", "a\r\nHost: b"] {
            let data = Data("GET / HTTP/1.1\r\nHost: \(value)\r\n\r\n".utf8)
            #expect(TLSSNIExtractor.extractHostname(from: data) == .notApplicable)
        }
    }
}

@Suite("Domain Routing and Offline Previews")
struct P1RulesTests {
    private let socks = ProxyEndpoint(name: "SOCKS", proto: .socks5, host: "127.0.0.1", port: 1080)
    private let http = ProxyEndpoint(name: "HTTP", proto: .httpConnect, host: "proxy.example", port: 3128)
    private var browser: AppRule {
        AppRule(displayName: "Browser", target: .signingIdentifier("org.browser"),
                outlet: .proxy(socks.id), protocolPolicy: .blockUDP443)
    }

    private func config(_ apps: [AppRule], _ domains: [DomainRule] = []) -> RoutingConfig {
        RoutingConfig(ownerUID: 502, isMasterEnabled: true, proxies: [socks, http], appRules: apps, domainRules: domains)
    }

    private func evaluate(
        _ config: RoutingConfig, app: String = "org.browser", host: String? = nil, ip: String? = "203.0.113.8",
        port: UInt16 = 443, transport: TransportProtocol = .tcp
    ) -> MatchDecision {
        RuleMatcher.evaluate(
            snapshot: CompiledRoutingSnapshot(config: config),
            identity: .resolved(ProcessIdentity(pid: 10, uid: 502, executablePath: nil, signingIdentifier: app)),
            destination: DestinationClassifier.classify(remoteIP: ip, remoteHostname: host, port: port, transport: transport)
        )
    }

    @Test("QUIC fallback is restricted to the selected app and UDP port 443")
    func quic() {
        let selected = browser
        var messenger = AppRule(displayName: "ExampleMessenger", target: .signingIdentifier("com.example.messenger"),
                                outlet: .proxy(http.id), protocolPolicy: .blockUDP443, isEnabled: false)
        let scoped = DomainRule(name: "Only Browser", appRuleID: selected.id, hostPatterns: ["203.0.113.0/24"],
                                transport: .udp, outlet: .reject, isEnabled: false)
        let settings = config([selected, messenger], [scoped])
        #expect(evaluate(settings, transport: .udp).verdict == .reject(selected.id, .udpBlockedForQUICFallback))
        #expect(evaluate(settings, port: 80, transport: .udp).verdict == .passthrough(.udpNotManagedInP0))
        #expect(evaluate(settings).verdict == .relay(socks.id, selected.id))
        #expect(evaluate(settings, app: "com.example.messenger", transport: .udp).verdict == .passthrough(.noMatchingRule))
        #expect(evaluate(config([]), transport: .udp).verdict == .passthrough(.noMatchingRule))
        messenger.isEnabled = true
        messenger.protocolPolicy = .tcpOnly
        let tcpOnly = config([selected, messenger])
        #expect(evaluate(tcpOnly, app: "com.example.messenger", transport: .udp).verdict == .passthrough(.udpNotManagedInP0))
    }

    @Test("SOCKS UDP, HTTP rejection, and explicit UDP domain overrides")
    func udpRouting() {
        var app = browser
        app.protocolPolicy = .tcpAndUDP
        #expect(evaluate(config([app]), transport: .udp).verdict == .relay(socks.id, app.id))
        app.outlet = .proxy(http.id)
        #expect(evaluate(config([app]), transport: .udp).verdict == .reject(app.id, .udpUnsupportedByHTTPProxy))
        let dns = DomainRule(name: "DNS", appRuleID: app.id, hostPatterns: ["203.0.113.0/24"],
                             ports: [53], transport: .udp, outlet: .proxy(socks.id))
        let scoped = config([app], [dns])
        #expect(evaluate(scoped, port: 53, transport: .udp).verdict == .relay(socks.id, dns.id))
        #expect(evaluate(scoped, app: "com.example.messenger", port: 53, transport: .udp).verdict == .passthrough(.noMatchingRule))
        #expect(evaluate(scoped, port: 53).verdict == .relay(http.id, app.id))
        let global = DomainRule(name: "UDP", hostPatterns: ["203.0.113.8"], transport: .udp, outlet: .proxy(http.id))
        #expect(evaluate(config([], [global]), transport: .udp).verdict == .reject(global.id, .udpUnsupportedByHTTPProxy))
    }

    @Test("First eligible site wins across applications, proxies, filters and multiple host patterns")
    func orderedSites() {
        let app = browser
        let other = AppRule(displayName: "Other", target: .signingIdentifier("org.other"), outlet: .proxy(http.id))
        let site = DomainRule(name: "Site", appRuleID: app.id, hostPatterns: ["other.example.org", "*.example.com"],
                              ports: [80, 443], transport: .tcp, outlet: .proxy(http.id))
        let global = DomainRule(name: "Global", hostPatterns: ["*.example.com"], outlet: .systemDefault)
        let filters = [
            DomainRule(name: "Off", hostPatterns: ["*.example.com"], outlet: .reject, isEnabled: false),
            DomainRule(name: "Unknown app", appRuleID: UUID(), hostPatterns: ["*.example.com"], outlet: .reject),
            DomainRule(name: "Port", hostPatterns: ["*.example.com"], ports: [8443], outlet: .reject),
            DomainRule(name: "UDP", hostPatterns: ["*.example.com"], transport: .udp, outlet: .reject)
        ]
        let settings = config([app, other], filters + [site, global])
        let result = evaluate(settings, host: "a.Example.com.")
        #expect(result.verdict == .relay(http.id, site.id))
        #expect(result.matchedRuleName == site.name)
        #expect(evaluate(settings, host: "www.example").verdict == .relay(socks.id, app.id))
        #expect(evaluate(settings, app: "org.other", host: "www.example").verdict == .relay(http.id, other.id))
        #expect(evaluate(settings, host: "example.com", port: 8443).verdict == .reject(filters[2].id, .rejectedByRule))
        #expect(evaluate(settings, host: "example.com", transport: .udp).verdict == .reject(filters[3].id, .rejectedByRule))
        for id in ["org.other", "org.unlisted"] {
            let direct = evaluate(settings, app: id, host: "example.com")
            #expect(direct.verdict == .passthrough(.explicitSystemDefaultRule))
            #expect(direct.matchedRuleName == global.name)
        }
        #expect(evaluate(config([app], filters)).verdict == .relay(socks.id, app.id))
    }

    @Test("Inspect only for unresolved eligible names, preserving order before and after SNI")
    func inspectSNI() {
        let app = browser
        var site = DomainRule(name: "Site", appRuleID: app.id, hostPatterns: ["*.example.com"], outlet: .proxy(http.id))
        let ip = DomainRule(name: "IP", hostPatterns: ["203.0.113.0/24"], outlet: .reject)
        let settings = config([app], [site])
        #expect(evaluate(settings).verdict == .inspectSNI(fallbackOutlet: app.outlet, appRuleID: app.id))
        #expect(evaluate(settings, app: "org.other").verdict == .passthrough(.noMatchingRule))
        #expect(evaluate(settings, host: "other.example").verdict == .relay(socks.id, app.id))
        #expect(evaluate(settings, transport: .udp).verdict == .reject(app.id, .udpBlockedForQUICFallback))

        let firstIP = config([app], [ip, site])
        #expect(evaluate(firstIP).verdict == .reject(ip.id, .rejectedByRule))
        let firstName = config([app], [site, ip])
        #expect(evaluate(firstName).verdict == .inspectSNI(fallbackOutlet: .reject, appRuleID: app.id))
        let bytes = tlsRecord(clientHello(extensions: sni("api.example.com")))
        guard case .found(let host) = TLSSNIExtractor.extractHostname(from: bytes) else {
            Issue.record("Missing ClientHello name")
            return
        }
        #expect(evaluate(firstName, host: host).verdict == .relay(http.id, site.id))
        #expect(evaluate(firstName, host: "other.example").verdict == .reject(ip.id, .rejectedByRule))
        site.appRuleID = nil
        #expect(evaluate(config([], [site])).verdict == .inspectSNI(fallbackOutlet: .systemDefault, appRuleID: nil))
        site.hostPatterns = ["192.0.2.0/24", "2001:db8::1", "bad/999", "", "*."]
        #expect(evaluate(config([app], [site])).verdict == .relay(socks.id, app.id))
    }

    @Test("Global domain rules cannot override hard bypass, UID, identity, scope or proxy validation")
    func globalGuards() {
        let site = DomainRule(name: "Global", hostPatterns: ["*.example", "192.168.0.0/16"], outlet: .proxy(http.id))
        var settings = config([browser], [site])
        settings.bypassedLocalProxyTargets = [.signingIdentifier("org.local")]
        let snapshot = CompiledRoutingSnapshot(config: settings, selfSigningIdentifiers: ["org.self"],
                                               dynamicUpstreamIPs: ["203.0.113.10"])
        for transport in [TransportProtocol.tcp, .udp] {
            let target = DestinationClassifier.classify(remoteIP: "203.0.113.8", remoteHostname: "a.example",
                                                        port: 443, transport: transport)
            func verdict(_ identity: IdentityResolution) -> FlowVerdict {
                RuleMatcher.evaluate(snapshot: snapshot, identity: identity, destination: target).verdict
            }
            #expect(verdict(.unresolved(reason: "missing")) == .passthrough(.unresolvedIdentity))
            let other = ProcessIdentity(pid: 8, uid: 501, executablePath: nil, signingIdentifier: "org.browser")
            #expect(verdict(.resolved(other)) == .passthrough(.differentOwnerUID))
            let own = ProcessIdentity(pid: 9, uid: 502, executablePath: nil, signingIdentifier: "org.self")
            #expect(verdict(.resolved(own)) == .passthrough(.selfProcess))
            let upstream = DestinationClassifier.classify(remoteIP: "203.0.113.10", remoteHostname: nil,
                                                          port: 443, transport: transport)
            let bypass = RuleMatcher.evaluate(snapshot: snapshot, identity: .resolved(other), destination: upstream)
            #expect(bypass.verdict == .passthrough(.upstreamProxyEndpoint))
            #expect(evaluate(settings, app: "org.local", transport: transport).verdict == .passthrough(.registeredLocalProxyProcess))
            #expect(evaluate(settings, host: "proxy.example", port: 3128, transport: transport).verdict == .passthrough(.upstreamProxyEndpoint))
            #expect(evaluate(settings, ip: "192.168.2.3", transport: transport).verdict == .passthrough(.privateLANDestination))
        }
        settings.destinationScopePolicy.bypassPrivateLAN = false
        #expect(evaluate(settings, ip: "192.168.2.3").verdict == .relay(http.id, site.id))
        settings.proxies[1].username = "user"
        #expect(evaluate(settings, host: "a.example").verdict == .reject(site.id, .plaintextRemoteAuthNotAllowed))
        settings.proxies.removeLast()
        #expect(evaluate(settings, host: "a.example").verdict == .reject(site.id, .missingProxyReference))
        settings.isMasterEnabled = false
        #expect(evaluate(settings).verdict == .passthrough(.masterDisabled))
    }

    @Test("Dry run reuses live decisions, labels, IP scope and unknown-name caveats")
    func dryRun() {
        let app = browser
        let site = DomainRule(name: "Site", appRuleID: app.id, hostPatterns: ["*.example.com"], outlet: .proxy(http.id))
        let settings = config([app], [site])
        func preview(_ host: String, _ transport: TransportProtocol = .tcp) -> DryRunResult {
            DryRunEvaluator.evaluate(config: settings, request: DryRunRequest(appName: "browser", host: host, transport: transport))
        }
        let named = preview("a.example.com")
        #expect(named.decision == evaluate(settings, host: "a.example.com", ip: nil))
        #expect(named.outletLabel == http.name)
        #expect(named.destinationScope == .publicInternet)
        #expect(!named.unknownHostnameCaveat)
        let unknown = preview("203.0.113.8")
        #expect(unknown.decision == evaluate(settings))
        #expect(unknown.unknownHostnameCaveat)
        #expect(unknown.decision.explanation.contains("SNI"))
        #expect(unknown.outletLabel.contains(socks.name))
        let udp = preview("203.0.113.8", .udp)
        #expect(udp.decision == evaluate(settings, transport: .udp))
        #expect(udp.decision.verdict == .reject(app.id, .udpBlockedForQUICFallback))
        #expect(udp.unknownHostnameCaveat)
        #expect(udp.decision.explanation.contains("域名未知"))
        #expect(udp.outletLabel == "拦截")
        let local = preview("[fd00::1]")
        #expect(local.destinationScope == .privateLAN)
        #expect(local.decision.verdict == .passthrough(.privateLANDestination))
        #expect(!local.unknownHostnameCaveat)
        #expect(local.outletLabel == "系统默认")
    }

    @Test("App name simulates bundle and CLI paths only in the absence of explicit identity")
    func dryRunIdentity() {
        let bundle = AppRule(displayName: "Editor", target: .bundlePrefix(
            bundlePath: "/Applications/Editor.app", bundleIdentifier: nil, signingIdentifier: nil
        ), outlet: .proxy(http.id))
        let cli = AppRule(displayName: "CLI", target: .executablePath(path: "/opt/bin/tool", signingIdentifier: nil),
                          outlet: .proxy(socks.id))
        let app = browser
        let settings = config([bundle, cli, app])
        func run(_ name: String, path: String? = nil, signing: String? = nil) -> DryRunResult {
            let request = DryRunRequest(appName: name, executablePath: path, signingIdentifier: signing, host: "203.0.113.8")
            return DryRunEvaluator.evaluate(config: settings, request: request)
        }
        #expect(run("Editor").decision.verdict == .relay(http.id, bundle.id))
        #expect(run("CLI").decision.verdict == .relay(socks.id, cli.id))
        #expect(!run("CLI").unknownHostnameCaveat)
        #expect(run("Editor", path: "/opt/bin/tool").decision.verdict == .relay(socks.id, cli.id))
        #expect(run("CLI", signing: "org.browser").decision.verdict == .relay(socks.id, app.id))
        #expect(run("Editor", path: "/other").decision.verdict == .passthrough(.noMatchingRule))
        #expect(run("").decision.verdict == .passthrough(.unresolvedIdentity))
    }

    @Test("Multi-app domain rules match all selected apps, preserve SNI inspection, and decode legacy single appRuleID JSON")
    func multiAppDomainRuleAndLegacyCodable() throws {
        let appA = browser
        let appB = AppRule(displayName: "IDE", target: .signingIdentifier("org.ide"), outlet: .systemDefault)
        let appC = AppRule(displayName: "Chat", target: .signingIdentifier("org.chat"), outlet: .systemDefault)

        let multi = DomainRule(
            name: "Dev Tools",
            appRuleIDs: [appA.id, appB.id, appA.id],
            hostPatterns: ["*.example.org"],
            outlet: .proxy(http.id)
        )
        #expect(multi.appRuleIDs == [appA.id, appB.id])
        #expect(!multi.isGlobalScope)

        let settings = config([appA, appB, appC], [multi])
        #expect(evaluate(settings, app: "org.browser", host: "git.example.org").verdict == .relay(http.id, multi.id))
        #expect(evaluate(settings, app: "org.ide", host: "git.example.org").verdict == .relay(http.id, multi.id))
        #expect(evaluate(settings, app: "org.chat", host: "git.example.org").verdict == .passthrough(.explicitSystemDefaultRule))
        #expect(evaluate(settings, app: "org.unlisted", host: "git.example.org").verdict == .passthrough(.noMatchingRule))

        // Unresolved hostname triggers SNI inspection for both selected apps, not for unselected apps
        #expect(evaluate(settings, app: "org.browser").verdict == .inspectSNI(fallbackOutlet: appA.outlet, appRuleID: appA.id))
        #expect(evaluate(settings, app: "org.ide").verdict == .inspectSNI(fallbackOutlet: appB.outlet, appRuleID: appB.id))
        #expect(evaluate(settings, app: "org.chat").verdict == .passthrough(.explicitSystemDefaultRule))

        // Round-trip multi-app JSON
        let encoded = try JSONEncoder().encode(multi)
        let roundTripped = try JSONDecoder().decode(DomainRule.self, from: encoded)
        #expect(roundTripped.appRuleIDs == [appA.id, appB.id])

        // Backward-compatible decoding of legacy single appRuleID JSON
        let legacyJSON = """
        {
          "id": "\(UUID().uuidString)",
          "name": "Legacy Rule",
          "appRuleID": "\(appB.id.uuidString)",
          "hostPatterns": ["legacy.example.com"],
          "ports": [],
          "transport": "any",
          "outlet": { "systemDefault": {} },
          "isEnabled": true
        }
        """
        let decodedLegacy = try JSONDecoder().decode(DomainRule.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.appRuleIDs == [appB.id])
        #expect(decodedLegacy.appRuleID == appB.id)
        #expect(!decodedLegacy.isGlobalScope)
    }
}
