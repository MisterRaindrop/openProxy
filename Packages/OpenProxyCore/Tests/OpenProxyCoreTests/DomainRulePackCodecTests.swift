import Foundation
import Testing
@testable import OpenProxyCore

@Suite("Domain Rule Pack Import and Export")
struct DomainRulePackCodecTests {
    @Test("Decodes standard openproxy-rules JSON and deduplicates patterns case-insensitively")
    func decodesStandardEnvelope() throws {
        let json = """
        {
          "format": "openproxy-rules",
          "version": 1,
          "rules": [
            {
              "name": "Internal LAN",
              "hostPatterns": ["10.20.0.0/16", "intranet.example.com", "INTRANET.EXAMPLE.COM"],
              "ports": [443, 8443, 443],
              "transport": "tcp",
              "outletHint": "systemDefault",
              "appScope": "com.example.browser",
              "priority": "top",
              "isEnabled": true
            }
          ]
        }
        """

        let entries = try DomainRulePackCodec.decode(from: json)
        #expect(entries.count == 1)
        #expect(entries[0].name == "Internal LAN")
        #expect(entries[0].hostPatterns == ["10.20.0.0/16", "intranet.example.com"])
        #expect(entries[0].ports == [443, 8443])
        #expect(entries[0].transport == .tcp)
        #expect(entries[0].outletHint == "systemDefault")
        #expect(entries[0].appScope == "com.example.browser")
        #expect(entries[0].priority == .top)
        #expect(entries[0].isEnabled == true)
        #expect(!entries[0].hasBroadCIDR)
    }

    @Test("Strips Markdown JSON fences and accepts bare arrays with domain alias")
    func stripsMarkdownFenceAndBareArray() throws {
        let pasted = """
        ```json
        [
          {
            "name": "Dev Registries",
            "domains": ["registry.example.org", "*.pkg.example.org", "0.0.0.0/0"],
            "outletHint": "defaultProxy"
          }
        ]
        ```
        """

        let entries = try DomainRulePackCodec.decode(from: pasted)
        #expect(entries.count == 1)
        #expect(entries[0].name == "Dev Registries")
        #expect(entries[0].hostPatterns == ["registry.example.org", "*.pkg.example.org", "0.0.0.0/0"])
        #expect(entries[0].transport == .any)
        #expect(entries[0].priority == .normal)
        #expect(entries[0].hasBroadCIDR)
    }

    @Test("Rejects invalid format, unsupported versions, wrong JSON field types, and full config files")
    func rejectsMalformedFieldsAndTypes() {
        #expect(throws: DomainRulePackError.invalidFormat("other-format")) {
            _ = try DomainRulePackCodec.decode(from: #"{"format":"other-format","version":1,"rules":[{"name":"A","hostPatterns":["example.com"]}]}"#)
        }
        #expect(throws: DomainRulePackError.unsupportedVersion(99)) {
            _ = try DomainRulePackCodec.decode(from: #"{"version": 99, "rules": []}"#)
        }
        #expect(throws: DomainRulePackError.invalidJSON) {
            _ = try DomainRulePackCodec.decode(from: #"{"version": true, "rules": [{"name":"A","hostPatterns":["example.com"]}]}"#)
        }
        #expect(throws: DomainRulePackError.invalidJSON) {
            _ = try DomainRulePackCodec.decode(from: #"{"domainRules": [{"name":"A","hostPatterns":["example.com"]}]}"#)
        }
        #expect(throws: DomainRulePackError.emptyRuleList) {
            _ = try DomainRulePackCodec.decode(from: #"{"version": 1, "rules": []}"#)
        }
        // Wrong field types must error instead of silently falling back
        let badPayloads = [
            #"[{"name":"BadPort","hostPatterns":["example.com"],"ports":[70000]}]"#,
            #"[{"name":"BoolPort","hostPatterns":["example.com"],"ports":[true]}]"#,
            #"[{"name":"StrPorts","hostPatterns":["example.com"],"ports":"443"}]"#,
            #"[{"name":"NonStrPattern","hostPatterns":["example.com", 123]}]"#,
            #"[{"name":"BadTransport","hostPatterns":["example.com"],"transport":123}]"#,
            #"[{"name":"BadPriority","hostPatterns":["example.com"],"priority":"urgent"}]"#,
            #"[{"name":"IntEnabled","hostPatterns":["example.com"],"isEnabled":1}]"#,
            #"[{"name":"BadHint","hostPatterns":["example.com"],"outletHint":42}]"#,
            #"[{"name":"BadScope","hostPatterns":["example.com"],"appScope":true}]"#,
        ]
        for payload in badPayloads {
            #expect(throws: DomainRulePackError.self) {
                _ = try DomainRulePackCodec.decode(from: payload)
            }
        }
    }

    @Test("Rejects runtime-invalid patterns, bare wildcard, control characters, and NUL bytes")
    func rejectsInvalidPatternsAndControlChars() {
        let invalidPatterns = [
            "*",
            "*.",
            "bad/999",
            "192.0.2.1/33",
            "example.com\u{0000}",
            "example.com\nother.example.com",
            "  ",
        ]
        for bad in invalidPatterns {
            let escaped = bad
                .replacingOccurrences(of: "\u{0000}", with: "\\u0000")
                .replacingOccurrences(of: "\n", with: "\\n")
            let json = #"[{"name":"Bad","hostPatterns":["\#(escaped)"]}]"#
            #expect(throws: DomainRulePackError.self) {
                _ = try DomainRulePackCodec.decode(from: json)
            }
        }
        #expect(!DomainPatternMatcher.isValidPattern("*"))
        #expect(!DomainPatternMatcher.isValidPattern("*."))
        #expect(!DomainPatternMatcher.isValidPattern("bad/999"))
        #expect(!DomainPatternMatcher.isValidPattern("example.com\0"))
        #expect(DomainPatternMatcher.isValidPattern("*.example.com"))
        #expect(DomainPatternMatcher.isValidPattern("10.20.0.0/16"))
        #expect(DomainPatternMatcher.isBroadCIDR("0.0.0.0/0"))
        #expect(DomainPatternMatcher.isBroadCIDR("::/0"))
        #expect(!DomainPatternMatcher.isBroadCIDR("10.0.0.0/8"))
    }

    @Test("Enforces 512 KiB payload cap, 200 rule limit, and 2000 pattern limit")
    func enforcesSizeAndCountLimits() throws {
        let oversized = String(repeating: "a", count: DomainRulePackCodec.maxPayloadBytes + 1)
        #expect(throws: DomainRulePackError.payloadTooLarge(maxBytes: DomainRulePackCodec.maxPayloadBytes)) {
            _ = try DomainRulePackCodec.decode(from: oversized)
        }
        #expect(throws: DomainRulePackError.payloadTooLarge(maxBytes: DomainRulePackCodec.maxPayloadBytes)) {
            _ = try DomainRulePackCodec.decode(from: Data(oversized.utf8))
        }

        let maxRules = (0..<DomainRulePackCodec.maxRulesCount).map { i in
            #"{"name":"R\#(i)","hostPatterns":["r\#(i).example.com"]}"#
        }.joined(separator: ",")
        let ok200 = try DomainRulePackCodec.decode(from: "[\(maxRules)]")
        #expect(ok200.count == DomainRulePackCodec.maxRulesCount)

        let overRules = maxRules + #",{"name":"R200","hostPatterns":["r200.example.com"]}"#
        #expect(throws: DomainRulePackError.tooManyRules(max: DomainRulePackCodec.maxRulesCount)) {
            _ = try DomainRulePackCodec.decode(from: "[\(overRules)]")
        }

        let maxPatterns = (0..<DomainRulePackCodec.maxPatternsPerRule).map { #""h\#($0).example.com""# }.joined(separator: ",")
        let ok2000 = try DomainRulePackCodec.decode(from: #"[{"name":"Big","hostPatterns":[\#(maxPatterns)]}]"#)
        #expect(ok2000[0].hostPatterns.count == DomainRulePackCodec.maxPatternsPerRule)

        let overPatterns = maxPatterns + #","extra.example.com""#
        #expect(throws: DomainRulePackError.self) {
            _ = try DomainRulePackCodec.decode(from: #"[{"name":"TooBig","hostPatterns":[\#(overPatterns)]}]"#)
        }
    }

    @Test("Exports anonymous proxy aliases and portable appScope without leaking UUIDs or server hostnames")
    func exportsPortableAndPreservesAppScope() throws {
        // Proxy name intentionally contains a server address to verify export never leaks it
        let proxyA = ProxyEndpoint(name: "SOCKS5 203.0.113.10:1080", proto: .socks5, host: "203.0.113.10", port: 1080, isDefault: true)
        let proxyB = ProxyEndpoint(name: "Relay 198.51.100.20:8080", proto: .httpConnect, host: "198.51.100.20", port: 8080, isDefault: false)
        let browserApp = AppRule(
            displayName: "Example Browser",
            target: .bundlePrefix(bundlePath: "/Applications/ExampleBrowser.app", bundleIdentifier: "com.example.browser", signingIdentifier: "com.example.browser"),
            outlet: .systemDefault
        )
        let rules = [
            DomainRule(name: "Subnet Direct", hostPatterns: ["192.168.0.0/16"], outlet: .systemDefault),
            DomainRule(name: "Browser Only", appRuleID: browserApp.id, hostPatterns: ["*.example.org"], ports: [443], transport: .tcp, outlet: .proxy(proxyB.id)),
            DomainRule(name: "Telemetry Block", hostPatterns: ["metrics.example.net"], outlet: .reject),
        ]

        let exportedData = try DomainRulePackCodec.encode(rules: rules, proxies: [proxyA, proxyB], appRules: [browserApp])
        let exportedString = String(decoding: exportedData, as: UTF8.self)
        #expect(!exportedString.contains(proxyA.id.uuidString))
        #expect(!exportedString.contains(proxyB.id.uuidString))
        #expect(!exportedString.contains("203.0.113.10"))
        #expect(!exportedString.contains("198.51.100.20"))
        #expect(!exportedString.contains("/Applications/ExampleBrowser.app"))

        let decoded = try DomainRulePackCodec.decode(from: exportedData)
        #expect(decoded.count == 3)
        #expect(decoded[0].outletHint == "systemDefault")
        #expect(decoded[0].appScope == nil)
        #expect(decoded[1].outletHint == "proxy-2")
        #expect(decoded[1].appScope == "com.example.browser")
        #expect(decoded[2].outletHint == "reject")

        // App scope resolves cleanly when matching local app exists and requires binding when absent
        #expect(DomainRulePackCodec.resolveAppScope(decoded[1].appScope, appRules: [browserApp]) == .resolved([browserApp.id]))
        #expect(DomainRulePackCodec.resolveAppScope(decoded[1].appScope, appRules: []) == .needsBinding(resolved: [], unresolved: ["com.example.browser"]))
        #expect(DomainRulePackCodec.resolveAppScope(decoded[0].appScope, appRules: [browserApp]) == .global)

        // Anonymous alias and unknown/ambiguous names require explicit local outlet binding
        #expect(DomainRulePackCodec.resolveOutletHint(decoded[0].outletHint, proxies: [proxyA, proxyB], defaultProxyID: proxyA.id) == .resolved(.systemDefault))
        #expect(DomainRulePackCodec.resolveOutletHint(decoded[1].outletHint, proxies: [proxyA, proxyB], defaultProxyID: proxyA.id) == .needsBinding(hint: "proxy-2"))
        #expect(DomainRulePackCodec.resolveOutletHint(decoded[2].outletHint, proxies: [proxyA, proxyB], defaultProxyID: proxyA.id) == .resolved(.reject))
        #expect(DomainRulePackCodec.resolveOutletHint("defaultProxy", proxies: [proxyA, proxyB], defaultProxyID: proxyA.id) == .resolved(.proxy(proxyA.id)))
        #expect(DomainRulePackCodec.resolveOutletHint("defaultProxy", proxies: [], defaultProxyID: nil) == .needsBinding(hint: "defaultProxy"))

        let dup1 = ProxyEndpoint(name: "Shared", proto: .socks5, host: "127.0.0.1", port: 1080)
        let dup2 = ProxyEndpoint(name: "Shared", proto: .socks5, host: "127.0.0.1", port: 1081)
        #expect(DomainRulePackCodec.resolveOutletHint("Shared", proxies: [dup1, dup2], defaultProxyID: nil) == .needsBinding(hint: "Shared"))
    }

    @Test("Merge planner preserves routing semantics across conflict modes and intra-pack duplicates")
    func mergePlannerSemantics() {
        let proxyID = UUID()
        let otherProxyID = UUID()
        let existingAllPorts = DomainRule(name: "Web", hostPatterns: ["a.example.com"], ports: [], transport: .tcp, outlet: .proxy(proxyID), isEnabled: true)
        let existingDisabled = DomainRule(name: "Paused", hostPatterns: ["p.example.com"], ports: [], transport: .any, outlet: .proxy(proxyID), isEnabled: false)

        // Compatible merge: same scope, ports, transport, outlet, enabled state
        let compatEntry = DomainRulePackEntry(name: "web", hostPatterns: ["b.example.com", "A.EXAMPLE.COM"], ports: [], transport: .tcp, isEnabled: true)
        let compatPlan = DomainRuleMergePlanner.plan(
            existing: [existingAllPorts, existingDisabled],
            incoming: [DomainRuleImportPlanItem(entry: compatEntry, outlet: .proxy(proxyID), insertAtTop: true)],
            conflictMode: .mergeCompatible
        )
        #expect(compatPlan.mergedCount == 1)
        #expect(compatPlan.addedCount == 0)
        #expect(compatPlan.resultingRules[0].hostPatterns == ["a.example.com", "b.example.com"])

        // Incompatible port/outlet/enabled conflict must NOT mutate existing rule under mergeCompatible
        let portEntry = DomainRulePackEntry(name: "Web", hostPatterns: ["c.example.com"], ports: [443], transport: .tcp, isEnabled: true)
        let outletEntry = DomainRulePackEntry(name: "Web", hostPatterns: ["d.example.com"], ports: [], transport: .tcp, isEnabled: true)
        let enabledEntry = DomainRulePackEntry(name: "Paused", hostPatterns: ["q.example.com"], ports: [], transport: .any, isEnabled: true)
        let conflictPlan = DomainRuleMergePlanner.plan(
            existing: [existingAllPorts, existingDisabled],
            incoming: [
                DomainRuleImportPlanItem(entry: portEntry, outlet: .proxy(proxyID)),
                DomainRuleImportPlanItem(entry: outletEntry, outlet: .proxy(otherProxyID)),
                DomainRuleImportPlanItem(entry: enabledEntry, outlet: .proxy(proxyID)),
            ],
            conflictMode: .mergeCompatible
        )
        #expect(conflictPlan.mergedCount == 0)
        #expect(conflictPlan.addedCount == 3)
        #expect(conflictPlan.resultingRules[0].ports.isEmpty)
        #expect(conflictPlan.resultingRules[1].isEnabled == false)
        #expect(conflictPlan.itemOutcomes[portEntry.id] == .incompatibleNameConflict(existingName: "Web"))
        #expect(conflictPlan.itemOutcomes[enabledEntry.id] == .incompatibleNameConflict(existingName: "Paused"))

        // Replace mode explicitly updates existing rule in place and honors insertAtTop
        let replacePlan = DomainRuleMergePlanner.plan(
            existing: [existingAllPorts, existingDisabled],
            incoming: [DomainRuleImportPlanItem(entry: enabledEntry, outlet: .proxy(proxyID), insertAtTop: true)],
            conflictMode: .replaceExisting
        )
        #expect(replacePlan.replacedCount == 1)
        #expect(replacePlan.resultingRules[0].name == "Paused")
        #expect(replacePlan.resultingRules[0].isEnabled == true)
    }

    @Test("BoundedFileReader enforces maxBytes before loading oversized files")
    func boundedFileReaderRejectsOversized() throws {
        let dir = FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent("openproxy-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        let big = Data(repeating: 0x20, count: 1025)
        try big.write(to: url)
        #expect(throws: DomainRulePackError.payloadTooLarge(maxBytes: 1024)) {
            _ = try BoundedFileReader.read(url: url, maxBytes: 1024)
        }
        let ok = try BoundedFileReader.read(url: url, maxBytes: 2048)
        #expect(ok.count == 1025)
        #expect(throws: DomainRulePackError.self) {
            _ = try BoundedFileReader.read(url: dir, maxBytes: 2048)
        }
    }

    @Test("Rejects explicit JSON nulls, empty appScope, and protects anonymous proxy aliases from name collisions")
    func strictNullsAndAliasCollisionProtection() throws {
        let badNullPayloads = [
            #"{"format": null, "version": 1, "rules": [{"name":"A","hostPatterns":["example.com"]}]}"#,
            #"{"format": "openproxy-rules", "version": null, "rules": [{"name":"A","hostPatterns":["example.com"]}]}"#,
            #"[{"name":"A","hostPatterns":["example.com"],"ports":null}]"#,
            #"[{"name":"A","hostPatterns":["example.com"],"isEnabled":null}]"#,
            #"[{"name":"A","hostPatterns":["example.com"],"appScope":"   "}]"#,
        ]
        for payload in badNullPayloads {
            #expect(throws: DomainRulePackError.self) {
                _ = try DomainRulePackCodec.decode(from: payload)
            }
        }

        // A local proxy literally named "proxy-1" must NOT be silently matched by an exported anonymous alias.
        let literalAliasProxy = ProxyEndpoint(name: "proxy-1", proto: .socks5, host: "127.0.0.1", port: 1080)
        #expect(DomainRulePackCodec.resolveOutletHint("proxy-1", proxies: [literalAliasProxy], defaultProxyID: nil) == .needsBinding(hint: "proxy-1"))
        #expect(DomainRulePackCodec.resolveOutletHint("unresolved-proxy", proxies: [literalAliasProxy], defaultProxyID: literalAliasProxy.id) == .needsBinding(hint: "unresolved-proxy"))

        // Exporting an app-scoped rule whose app has a blank displayName never widens to nil/global,
        // and exporting a rule whose proxy was deleted never falls back to defaultProxy.
        let blankApp = AppRule(displayName: "   ", target: .executablePath(path: "/usr/local/bin/tool", signingIdentifier: nil), outlet: .systemDefault)
        let scopedRule = DomainRule(name: "Scoped", appRuleID: blankApp.id, hostPatterns: ["example.com"], outlet: .proxy(UUID()))
        let encoded = try DomainRulePackCodec.encode(rules: [scopedRule], proxies: [literalAliasProxy], appRules: [blankApp])
        let decoded = try DomainRulePackCodec.decode(from: encoded)
        #expect(decoded[0].appScope == "unresolved-app")
        #expect(decoded[0].outletHint == "unresolved-proxy")
        #expect(DomainRulePackCodec.resolveAppScope(decoded[0].appScope, appRules: [blankApp]) == .needsBinding(resolved: [], unresolved: ["unresolved-app"]))
    }

    @Test("Supports multi-app appScopes export, decode, partial resolution, and order-independent merge matching")
    func multiAppScopesPackAndMerge() throws {
        let proxyA = ProxyEndpoint(name: "SOCKS5", proto: .socks5, host: "127.0.0.1", port: 1080, isDefault: true)
        let browserApp = AppRule(
            displayName: "Example Browser",
            target: .bundlePrefix(bundlePath: "/Applications/ExampleBrowser.app", bundleIdentifier: "com.example.browser", signingIdentifier: "com.example.browser"),
            outlet: .systemDefault
        )
        let ideApp = AppRule(
            displayName: "Example IDE",
            target: .bundlePrefix(bundlePath: "/Applications/ExampleIDE.app", bundleIdentifier: "com.example.ide", signingIdentifier: "com.example.ide"),
            outlet: .systemDefault
        )
        let multiRule = DomainRule(
            name: "Shared Dev Hosts",
            appRuleIDs: [browserApp.id, ideApp.id],
            hostPatterns: ["*.dev.example.org"],
            outlet: .proxy(proxyA.id)
        )

        let exportedData = try DomainRulePackCodec.encode(rules: [multiRule], proxies: [proxyA], appRules: [browserApp, ideApp])
        let decoded = try DomainRulePackCodec.decode(from: exportedData)
        #expect(decoded.count == 1)
        #expect(decoded[0].appScopes == ["com.example.browser", "com.example.ide"])
        #expect(decoded[0].appScope == nil)

        // Full resolution and partial resolution (must stay needsBinding, never silently drop unresolved apps)
        #expect(DomainRulePackCodec.resolveAppScopes(decoded[0].appScopes, appRules: [browserApp, ideApp]) == .resolved([browserApp.id, ideApp.id]))
        #expect(DomainRulePackCodec.resolveAppScopes(decoded[0].appScopes, appRules: [browserApp]) == .needsBinding(resolved: [browserApp.id], unresolved: ["com.example.ide"]))

        // Reject invalid appScopes payloads
        let badMultiScopePayloads = [
            #"[{"name":"EmptyElem","hostPatterns":["example.com"],"appScopes":["com.example.browser","   "]}]"#,
            #"[{"name":"NonStrElem","hostPatterns":["example.com"],"appScopes":[123]}]"#,
            #"[{"name":"WrongType","hostPatterns":["example.com"],"appScopes":"com.example.browser"}]"#,
        ]
        for payload in badMultiScopePayloads {
            #expect(throws: DomainRulePackError.self) {
                _ = try DomainRulePackCodec.decode(from: payload)
            }
        }

        // Empty appScopes array represents global scope
        let emptyScopes = try DomainRulePackCodec.decode(from: #"[{"name":"Global","hostPatterns":["example.com"],"appScopes":[]}]"#)
        #expect(emptyScopes[0].appScopes.isEmpty)
        #expect(DomainRulePackCodec.resolveAppScopes(emptyScopes[0].appScopes, appRules: [browserApp]) == .global)

        // Merge planner matches identical multi-app sets regardless of order, and rejects subset/global mismatch
        let reorderedEntry = DomainRulePackEntry(name: "Shared Dev Hosts", hostPatterns: ["api.dev.example.org"])
        let compatPlan = DomainRuleMergePlanner.plan(
            existing: [multiRule],
            incoming: [DomainRuleImportPlanItem(entry: reorderedEntry, outlet: .proxy(proxyA.id), appRuleIDs: [ideApp.id, browserApp.id])],
            conflictMode: .mergeCompatible
        )
        #expect(compatPlan.mergedCount == 1)
        #expect(compatPlan.addedCount == 0)
        #expect(compatPlan.resultingRules[0].hostPatterns == ["*.dev.example.org", "api.dev.example.org"])

        let subsetEntry = DomainRulePackEntry(name: "Shared Dev Hosts", hostPatterns: ["sub.dev.example.org"])
        let mismatchPlan = DomainRuleMergePlanner.plan(
            existing: [multiRule],
            incoming: [DomainRuleImportPlanItem(entry: subsetEntry, outlet: .proxy(proxyA.id), appRuleIDs: [browserApp.id])],
            conflictMode: .mergeCompatible
        )
        #expect(mismatchPlan.mergedCount == 0)
        #expect(mismatchPlan.addedCount == 1)
        #expect(mismatchPlan.itemOutcomes[subsetEntry.id] == .addNew)
    }

    @Test("AI prompt templates include schema marker in both Chinese and English")
    func promptTemplatesValid() {
        let zh = DomainRulePackCodec.aiPromptTemplate(isEnglish: false)
        let en = DomainRulePackCodec.aiPromptTemplate(isEnglish: true)
        #expect(zh.contains("openproxy-rules"))
        #expect(en.contains("openproxy-rules"))
    }
}
