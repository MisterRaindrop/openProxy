import Foundation
import Testing
@testable import OpenProxyCore

@Suite("Core Contracts")
struct ContractsTests {
    @Test("PathNormalizer strips Data volume prefix and enforces bundle boundary")
    func pathNormalization() {
        let stripped = PathNormalizer.normalize("/System/Volumes/Data/Applications/ExampleApp.app/", resolveSymlinks: false)
        #expect(stripped == "/Applications/ExampleApp.app")

        #expect(PathNormalizer.isExecutable(
            "/Applications/ExampleApp.app/Contents/MacOS/ExampleApp",
            insideBundle: "/Applications/ExampleApp.app"
        ))
        #expect(!PathNormalizer.isExecutable(
            "/Applications/ExampleAppHelper.app/Contents/MacOS/ExampleAppHelper",
            insideBundle: "/Applications/ExampleApp.app"
        ))
        #expect(PathNormalizer.isAppTranslocated("/private/var/folders/xx/AppTranslocation/123/d/Foo.app"))
    }

    @Test("RoutingConfig round-trips with schemaVersion and revision")
    func configCodableRoundTrip() throws {
        let proxy = ProxyEndpoint(name: "Local SOCKS5", proto: .socks5, host: "127.0.0.1", port: 1080)
        let rule = AppRule(
            displayName: "ExampleApp",
            target: .bundlePrefix(bundlePath: "/Applications/ExampleApp.app", bundleIdentifier: "com.example.app", signingIdentifier: "com.example.app"),
            outlet: .proxy(proxy.id)
        )
        let config = RoutingConfig(revision: 7, ownerUID: 501, isMasterEnabled: true, proxies: [proxy], appRules: [rule])
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(RoutingConfig.self, from: data)
        #expect(decoded == config)
        #expect(decoded.hasAnyEnabledProxyRule)
    }

    @Test("Legacy traffic baselines decode and IPC preserves the new session counters and expiry")
    func trafficBaselineCompatibility() throws {
        let proxyID = UUID()
        let json = """
        {"proxyID":"\(proxyID.uuidString)","periodKey":"2026-12-01","bytesUp":100,"bytesDown":200,
         "flowCount":3,"isQuotaBypassed":true}
        """
        let legacy = try JSONDecoder().decode(ProxyTrafficBaseline.self, from: Data(json.utf8))
        #expect(legacy.proxyID == proxyID && legacy.periodKey == "2026-12-01")
        #expect(legacy.bytesUp == 100 && legacy.bytesDown == 200 && legacy.flowCount == 3)
        #expect(legacy.isQuotaBypassed)
        #expect(legacy.sessionID == nil && legacy.validUntil == nil)
        #expect(legacy.sessionWatermarkUp == 0 && legacy.sessionWatermarkDown == 0)

        var current = legacy
        current.sessionID = UUID()
        current.sessionWatermarkUp = 17
        current.sessionWatermarkDown = 42
        current.validUntil = Date(timeIntervalSince1970: 1_798_761_600)
        let envelope = IPCEnvelope(payload: .syncTrafficBaselines([current]))
        let data = try JSONEncoder().encode(envelope)
        #expect(try JSONDecoder().decode(IPCEnvelope.self, from: data) == envelope)
    }

    @Test("ProxyEndpoint.isLoopbackHost rejects spoofed 127. hostnames")
    func loopbackHostValidation() {
        #expect(ProxyEndpoint(name: "Local", proto: .socks5, host: "127.0.0.1", port: 1080).isLoopbackHost)
        #expect(ProxyEndpoint(name: "Local", proto: .socks5, host: "127.255.255.254", port: 1080).isLoopbackHost)
        #expect(ProxyEndpoint(name: "Local", proto: .socks5, host: "::1", port: 1080).isLoopbackHost)
        #expect(ProxyEndpoint(name: "Local", proto: .socks5, host: "[::1]", port: 1080).isLoopbackHost)
        #expect(ProxyEndpoint(name: "Local", proto: .socks5, host: "localhost", port: 1080).isLoopbackHost)
        #expect(!ProxyEndpoint(name: "Spoof", proto: .socks5, host: "127.example.com", port: 1080).isLoopbackHost)
        #expect(!ProxyEndpoint(name: "Remote", proto: .socks5, host: "192.0.2.10", port: 1080).isLoopbackHost)
    }

    @Test("hasAnyEnabledUDPRule activates UDP interception for any-transport block and proxy domain rules")
    func anyTransportDomainRuleEnablesUDP() {
        let proxy = ProxyEndpoint(name: "Local SOCKS5", proto: .socks5, host: "127.0.0.1", port: 1080)
        let blockAny = DomainRule(name: "Block Any", hostPatterns: ["*.example.com"], transport: .any, outlet: .reject, isEnabled: true)
        let proxyAny = DomainRule(name: "Proxy Any", hostPatterns: ["api.example.com"], transport: .any, outlet: .proxy(proxy.id), isEnabled: true)
        let directAny = DomainRule(name: "Direct Any", hostPatterns: ["direct.example.com"], transport: .any, outlet: .systemDefault, isEnabled: true)

        #expect(RoutingConfig(isMasterEnabled: true, proxies: [proxy], domainRules: [blockAny]).hasAnyEnabledUDPRule)
        #expect(RoutingConfig(isMasterEnabled: true, proxies: [proxy], domainRules: [proxyAny]).hasAnyEnabledUDPRule)
        #expect(!RoutingConfig(isMasterEnabled: true, proxies: [proxy], domainRules: [directAny]).hasAnyEnabledUDPRule)
    }

    @Test("SSHTunnelConfig round-trips, sanitizes exports, and auto-bypasses remote SSH endpoint")
    func sshTunnelConfigContractsAndBypass() throws {
        let ssh = SSHTunnelConfig(
            remoteHost: "203.0.113.10",
            remotePort: 22,
            username: "alice",
            identityFilePath: "~/.ssh/id_ed25519",
            serverAliveInterval: 20
        )
        let proxy = ProxyEndpoint(
            name: "Cloud Region A",
            proto: .socks5,
            host: "127.0.0.1",
            port: 1080,
            sshTunnel: ssh
        )
        let sshBinaryRule = AppRule(
            displayName: "ssh",
            target: .executablePath(path: "/usr/bin/ssh", signingIdentifier: "com.apple.ssh"),
            outlet: .proxy(proxy.id)
        )
        let config = RoutingConfig(
            revision: 3,
            ownerUID: 501,
            isMasterEnabled: true,
            proxies: [proxy],
            appRules: [sshBinaryRule]
        )

        // Codable round-trip
        let encoded = try ConfigCodec.encode(config)
        let decoded = try ConfigCodec.decode(encoded)
        #expect(decoded == config)
        #expect(decoded.proxies[0].isSSHTunnel)
        #expect(decoded.proxies[0].sshTunnel?.displayTarget == "alice@203.0.113.10")

        // Sanitized export strips SSH username & local key path while preserving remote host/port
        let exported = try ConfigCodec.exportSanitizedJSON(config)
        let sanitized = try ConfigCodec.decode(exported)
        #expect(sanitized.proxies[0].sshTunnel?.remoteHost == "203.0.113.10")
        #expect(sanitized.proxies[0].sshTunnel?.remotePort == 22)
        #expect(sanitized.proxies[0].sshTunnel?.username == "")
        #expect(sanitized.proxies[0].sshTunnel?.identityFilePath == "")

        // Anti-loop: even if /usr/bin/ssh is matched by an AppRule, dialing the SSH tunnel remote must bypass
        let snapshot = CompiledRoutingSnapshot(config: config)
        let sshIdentity = IdentityResolution.resolved(
            ProcessIdentity(pid: 123, uid: 501, executablePath: "/usr/bin/ssh", signingIdentifier: "com.apple.ssh")
        )
        let toRemoteSSH = DestinationClassifier.classify(
            remoteIP: "203.0.113.10", remoteHostname: nil, port: 22, transport: .tcp
        )
        let decision = RuleMatcher.evaluate(snapshot: snapshot, identity: sshIdentity, destination: toRemoteSSH)
        #expect(decision.verdict == .passthrough(.upstreamProxyEndpoint))
    }
}
