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
}
