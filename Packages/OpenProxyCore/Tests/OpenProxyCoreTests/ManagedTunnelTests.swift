import Foundation
import OpenProxyCore
import Testing

@Suite("Managed tunnels")
struct ManagedTunnelTests {
    private let hy2 = ProxyEndpoint(
        name: "Hysteria 2", proto: .socks5, host: "127.0.0.1", port: 1081,
        hysteria2: Hysteria2Config(
            serverHost: " hy2.example ", serverPort: 8443, password: " test-password ",
            sni: " tls.example ", insecureSkipVerify: false, upMbps: 100, downMbps: 500
        )
    )
    private let vless = ProxyEndpoint(
        name: "VLESS+REALITY", proto: .socks5, host: "127.0.0.1", port: 1082,
        vlessReality: VLESSRealityConfig(
            serverHost: " vless.example ", serverPort: 9443, uuid: " test-uuid ",
            sni: " cover.example ", publicKey: " test-key ", shortID: " ab12cd34 ",
            fingerprint: " firefox ", flow: ""
        )
    )
    private let ssh = ProxyEndpoint(
        name: "SSH", proto: .socks5, host: "127.0.0.1", port: 1083,
        sshTunnel: SSHTunnelConfig(remoteHost: "ssh.example", username: "alice")
    )

    @Test("JSON round-trips both tunnel configs and preserves the managed remote targets")
    func roundTrip() throws {
        let config = RoutingConfig(proxies: [hy2, vless, ssh])
        let decoded = try ConfigCodec.decode(ConfigCodec.encode(config))
        #expect(decoded == config)
        #expect(hy2.isHysteria2 && !hy2.isVLESSReality)
        #expect(vless.isVLESSReality && !vless.isHysteria2)
        #expect(hy2.isSingBoxTunnel && vless.isSingBoxTunnel && !ssh.isSingBoxTunnel)
        #expect(decoded.proxies.allSatisfy { $0.isManagedTunnel })
        #expect(decoded.proxies.map(\.managedRemoteHost) == ["hy2.example", "vless.example", "ssh.example"])
        #expect(decoded.proxies.map(\.managedRemotePort) == [8443, 9443, 22])
        #expect(decoded.proxies.map(\.managedDisplayTarget) == [
            "hy2.example:8443", "vless.example:9443", "alice@ssh.example"
        ])
        #expect(hy2.hysteria2?.effectiveSNI == "tls.example")
        #expect(hy2.hysteria2?.password == " test-password ")
        #expect(vless.vlessReality?.uuid == "test-uuid")
        #expect(vless.vlessReality?.fingerprint == "firefox")
    }

    @Test("Legacy endpoints without either sing-box key remain unmanaged")
    func legacyEndpoint() throws {
        let json = """
        {"id":"\(UUID().uuidString)","name":"Legacy","proto":"socks5","host":"127.0.0.1","port":1080}
        """
        let proxy = try JSONDecoder().decode(ProxyEndpoint.self, from: Data(json.utf8))
        #expect(proxy.hysteria2 == nil && proxy.vlessReality == nil)
        #expect(!proxy.isManagedTunnel)
        #expect(proxy.managedRemoteHost == nil && proxy.managedRemotePort == nil)
        #expect(proxy.managedDisplayTarget == nil)
    }

    @Test("Partial configs use initializer defaults and normalize decoded values")
    func decodingDefaults() throws {
        let decoder = JSONDecoder()
        let minimal = Data(#"{"serverHost":" node.example ","serverPort":null}"#.utf8)
        let h = try decoder.decode(Hysteria2Config.self, from: minimal)
        let v = try decoder.decode(VLESSRealityConfig.self, from: minimal)
        #expect(h == Hysteria2Config(serverHost: "node.example"))
        #expect(h.effectiveSNI == "node.example")
        #expect(v == VLESSRealityConfig(serverHost: "node.example"))

        let bounds = Data(#"{"serverHost":"node.example","upMbps":0,"downMbps":10001}"#.utf8)
        let clamped = try decoder.decode(Hysteria2Config.self, from: bounds)
        #expect(clamped.upMbps == 1 && clamped.downMbps == 10000)
        let blank = Data(#"{"serverHost":"node.example","fingerprint":" ","flow":" "}"#.utf8)
        let normalized = try decoder.decode(VLESSRealityConfig.self, from: blank)
        #expect(normalized.fingerprint == "chrome" && normalized.flow.isEmpty)
    }

    @Test("Hysteria 2 verifies certificates by default and honors an explicit opt-out")
    func verificationDefaults() throws {
        #expect(!Hysteria2Config(serverHost: "node.example").insecureSkipVerify)
        let legacy = Data(#"{"serverHost":"node.example"}"#.utf8)
        let decoded = try JSONDecoder().decode(Hysteria2Config.self, from: legacy)
        #expect(!decoded.insecureSkipVerify)
        let explicit = Data(#"{"serverHost":"node.example","insecureSkipVerify":true}"#.utf8)
        let insecure = try JSONDecoder().decode(Hysteria2Config.self, from: explicit)
        #expect(insecure.insecureSkipVerify)
    }

    @Test("Managed Keychain references never require local proxy authentication")
    func managedCredentials() throws {
        let secrets = ManagedTunnelSecrets(
            hysteria2Password: hy2.hysteria2?.password, vlessUUID: vless.vlessReality?.uuid,
            vlessPublicKey: vless.vlessReality?.publicKey, vlessShortID: vless.vlessReality?.shortID
        )
        let data = try JSONEncoder().encode(secrets)
        #expect(try JSONDecoder().decode(ManagedTunnelSecrets.self, from: data) == secrets)
        for var proxy in [hy2, vless, ssh] {
            proxy.credentialKey = "openproxy.proxy.\(proxy.id.uuidString)"
            #expect(!proxy.requiresAuth)
            #expect(proxy.hasEmbeddedManagedSecrets == proxy.isSingBoxTunnel)
            let stored = proxy.strippingSingBoxSecrets()
            #expect(!stored.hasEmbeddedManagedSecrets)
            #expect(!stored.requiresAuth)
            #expect(stored.credentialKey == proxy.credentialKey)
            #expect(stored.sshTunnel == proxy.sshTunnel)
            #expect(stored.hysteria2?.sni == proxy.hysteria2?.sni)
            #expect(stored.vlessReality?.sni == proxy.vlessReality?.sni)
        }
    }

    @Test("Extension configuration keeps active rules and proxy auth without profiles or managed secrets")
    func extensionRedaction() throws {
        let ordinary = ProxyEndpoint(
            name: "Ordinary", proto: .httpConnect, host: "proxy.example", port: 3128,
            username: "proxy-user", credentialKey: "proxy-ref", allowPlaintextRemoteAuth: true
        )
        var managed = [hy2, vless, ssh]
        managed[0].fallbackProxyID = ordinary.id
        managed[1].quotaPolicy = ProxyQuotaPolicy(isEnabled: true)
        managed[2].sshTunnel?.identityFilePath = "/private/id_ed25519"
        for index in managed.indices {
            managed[index].username = "legacy-user"
            managed[index].credentialKey = "managed-ref"
            #expect(!managed[index].requiresAuth)
        }
        let rule = AppRule(displayName: "Browser", target: .signingIdentifier("test.browser"), outlet: .proxy(hy2.id))
        let active = RoutingProfile(name: "Home profile", ssidTriggers: ["Home Wi-Fi"], appRules: [rule])
        let inactive = RoutingProfile(name: "Work profile", ssidTriggers: ["Office Wi-Fi"])
        let config = RoutingConfig(
            ownerUID: 1234, proxies: managed + [ordinary], appRules: [rule],
            profiles: [active, inactive], activeProfileID: active.id
        )
        let redacted = config.redactedForExtension()
        #expect(redacted.profiles.isEmpty)
        #expect(redacted.activeProfileID == nil)
        #expect(redacted.appRules == [rule])
        #expect(redacted.ownerUID == config.ownerUID)
        let json = String(decoding: try ConfigCodec.encode(redacted), as: UTF8.self)
        for value in [
            active.id.uuidString, inactive.id.uuidString, active.name, inactive.name, "Home Wi-Fi", "Office Wi-Fi",
            "test-password", "test-uuid", "test-key", "ab12cd34", "tls.example", "cover.example",
            "alice", "id_ed25519", "legacy-user", "managed-ref"
        ] {
            #expect(!json.contains(value))
        }
        for original in managed {
            let proxy = try #require(redacted.proxy(id: original.id))
            #expect(proxy.host == original.host && proxy.port == original.port && proxy.proto == original.proto)
            #expect(proxy.managedRemoteHost == original.managedRemoteHost)
            #expect(proxy.managedRemotePort == original.managedRemotePort)
            #expect(proxy.fallbackProxyID == original.fallbackProxyID)
            #expect(proxy.quotaPolicy == original.quotaPolicy)
            #expect(proxy.credentialKey == nil && proxy.username == nil)
            #expect(!proxy.hasEmbeddedManagedSecrets && !proxy.requiresAuth)
        }
        #expect(redacted.proxies[0].hysteria2?.sni == "")
        #expect(redacted.proxies[1].vlessReality?.sni == "")
        #expect(redacted.proxies[2].sshTunnel?.username == "")
        #expect(redacted.proxies[2].sshTunnel?.identityFilePath == "")
        #expect(ordinary.requiresAuth)
        #expect(redacted.proxy(id: ordinary.id) == ordinary)
        #expect(config.proxies[0].hasEmbeddedManagedSecrets)
    }

    @Test("Sanitized JSON removes tunnel credentials and preserves the server, port and SNI")
    func sanitizedExport() throws {
        let config = RoutingConfig(proxies: [hy2, vless])
        let data = try ConfigCodec.exportSanitizedJSON(config)
        let json = String(decoding: data, as: UTF8.self)
        for secret in ["test-password", "test-uuid", "test-key", "ab12cd34"] {
            #expect(!json.contains(secret))
        }
        let sanitized = try ConfigCodec.decode(data)
        var expected = config
        expected.proxies[0].hysteria2?.password = ""
        expected.proxies[1].vlessReality?.uuid = ""
        expected.proxies[1].vlessReality?.publicKey = ""
        expected.proxies[1].vlessReality?.shortID = ""
        #expect(sanitized == expected)
    }

    @Test("Public reports redact the owner UID, proxy details, rule targets and nested profiles")
    func privacyExport() throws {
        let remote = ProxyEndpoint(
            name: "Office proxy", proto: .httpConnect, host: "office.example", port: 8080,
            username: "remote-user", credentialKey: "private-ref", allowPlaintextRemoteAuth: true
        )
        var tunnel = ssh
        tunnel.sshTunnel?.identityFilePath = "/Users/alice/.ssh/id_test"
        let app = AppRule(
            displayName: "Work tool",
            target: .executablePath(path: "/Users/alice/bin/tool", signingIdentifier: "test.work"),
            outlet: .proxy(hy2.id), isCustomPath: true
        )
        let nestedApp = AppRule(
            displayName: "Private browser",
            target: .bundlePrefix(bundlePath: "/opt/Personal.app", bundleIdentifier: "test.personal", signingIdentifier: nil),
            outlet: .proxy(vless.id), isCustomPath: true
        )
        let domain = DomainRule(name: "Work sites", hostPatterns: ["*.internal.example"], outlet: .proxy(remote.id))
        let profile = RoutingProfile(
            name: "Private profile", ssidTriggers: ["Office Wi-Fi"], appRules: [nestedApp], domainRules: [domain]
        )
        let config = RoutingConfig(
            ownerUID: 1234, proxies: [hy2, vless, tunnel, remote], appRules: [app], domainRules: [domain],
            profiles: [profile], activeProfileID: profile.id, bypassedLocalProxyTargets: [
                .executablePath(path: "/opt/custom-proxy", signingIdentifier: nil)
            ]
        )
        let data = try ConfigCodec.exportPrivacyRedactedJSON(config)
        let json = String(decoding: data, as: UTF8.self)
        for value in config.proxies.map(\.name) + [
            "hy2.example", "vless.example", "ssh.example", "office.example", "tls.example", "cover.example",
            "test-password", "test-uuid", "test-key", "ab12cd34", "remote-user", "private-ref", "alice", "id_test",
            "Work tool", "test.work", "Private browser", "Personal.app", "test.personal", "custom-proxy",
            "Work sites", "internal.example", "Private profile", "Office Wi-Fi"
        ] {
            #expect(!json.contains(value))
        }
        let redacted = try ConfigCodec.decode(data)
        #expect(redacted.ownerUID == 0)
        #expect(redacted.proxies.map(\.id) == config.proxies.map(\.id))
        #expect(redacted.proxies.allSatisfy { !$0.allowPlaintextRemoteAuth && !$0.hasEmbeddedManagedSecrets })
        #expect(redacted.appRules.first?.outlet == app.outlet)
        #expect(redacted.domainRules.isEmpty)
        let nested = try #require(redacted.profiles.first)
        #expect(nested.domainRules.isEmpty && nested.ssidTriggers.isEmpty)
        #expect(nested.appRules.first?.outlet == nestedApp.outlet)

        let migration = try ConfigCodec.decode(ConfigCodec.exportSanitizedJSON(config))
        #expect(migration.ownerUID == config.ownerUID)
        #expect(migration.profiles[0].ssidTriggers.isEmpty)
        #expect(migration.profiles[0].appRules == [nestedApp])
        #expect(migration.profiles[0].domainRules == [domain])
        #expect(migration.profiles[0].name == profile.name)
    }

    @Test("Static and resolved upstream endpoints bypass only their own ports", arguments: [TransportProtocol.tcp, .udp])
    func remoteBypass(transport: TransportProtocol) {
        let hy2IP = ProxyEndpoint(
            name: "Hy2 IP", proto: .socks5, host: "127.0.0.1", port: 1084,
            hysteria2: Hysteria2Config(serverHost: "192.0.2.10", serverPort: 7443)
        )
        let vlessIP = ProxyEndpoint(
            name: "VLESS IP", proto: .socks5, host: "127.0.0.1", port: 1085,
            vlessReality: VLESSRealityConfig(serverHost: "[2001:db8::20]", serverPort: 6443)
        )
        let rule = AppRule(
            displayName: "sing-box", target: .signingIdentifier("test.sing-box"),
            outlet: .proxy(hy2.id), protocolPolicy: .tcpAndUDP
        )
        let config = RoutingConfig(isMasterEnabled: true, proxies: [hy2, vless, hy2IP, vlessIP], appRules: [rule])
        let snapshot = CompiledRoutingSnapshot(config: config, dynamicUpstreamEndpoints: [
            ResolvedUpstreamEndpoint(ip: "::ffff:192.0.2.30", port: 8443),
            ResolvedUpstreamEndpoint(ip: "[2001:db8::40]", port: 9443)
        ])
        let identity = IdentityResolution.resolved(ProcessIdentity(
            pid: 123, uid: config.ownerUID, executablePath: nil, signingIdentifier: "test.sing-box"
        ))
        let remotes: [(ip: String?, host: String?, port: UInt16)] = [
            (nil, "HY2.EXAMPLE.", 8443), (nil, "vless.example", 9443),
            ("192.0.2.10", nil, 7443), ("2001:db8::20", nil, 6443),
            ("192.0.2.30", nil, 8443), ("2001:db8::40", nil, 9443)
        ]
        for remote in remotes {
            func decision(port: UInt16) -> MatchDecision {
                let destination = DestinationClassifier.classify(
                    remoteIP: remote.ip, remoteHostname: remote.host, port: port, transport: transport
                )
                return RuleMatcher.evaluate(snapshot: snapshot, identity: identity, destination: destination)
            }
            #expect(decision(port: remote.port).verdict == .passthrough(.upstreamProxyEndpoint))
            #expect(decision(port: remote.port + 1).verdict == .relay(hy2.id, rule.id))
        }
    }

    @Test("The fake publishes connections, reconciles only sing-box tunnels and stops cleanly")
    func fakeLifecycle() async {
        let manager: any SingBoxTunnelManaging = FakeSingBoxTunnelManager()
        #expect(await manager.resolvedBinaryPath() == "/opt/homebrew/bin/sing-box")
        #expect(await manager.state(for: hy2.id) == .stopped)
        #expect(await manager.ensureConnected(ssh) == .stopped)
        var updates = await manager.stateStream().makeAsyncIterator()
        #expect(await updates.next() == [:])

        let hy2State = SSHTunnelState.connected(pid: 9999, localPort: hy2.port)
        let vlessState = SSHTunnelState.connected(pid: 9999, localPort: vless.port)
        #expect(await manager.ensureConnected(hy2) == hy2State)
        #expect(await updates.next() == [hy2.id: hy2State])
        await manager.reconcile(activeProxies: [hy2, ssh, vless])
        #expect(await manager.allStates() == [hy2.id: hy2State, vless.id: vlessState])
        await manager.reconcile(activeProxies: [vless])
        #expect(await manager.allStates() == [vless.id: vlessState])
        await manager.stop(proxyID: vless.id)
        #expect(await manager.state(for: vless.id) == .stopped)
        #expect(await manager.restart(vless) == vlessState)
        await manager.stopAll()
        #expect(await manager.allStates().isEmpty)
        await manager.reconcile(activeProxies: [hy2, vless])
        manager.terminateAllSynchronously()
        #expect(await manager.allStates().isEmpty)
    }
}
