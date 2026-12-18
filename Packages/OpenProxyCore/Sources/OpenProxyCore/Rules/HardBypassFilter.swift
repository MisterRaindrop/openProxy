import Foundation

enum HardBypassFilter {
    static func upstreamEndpoints(
        _ proxies: [ProxyEndpoint],
        resolved: Set<ResolvedUpstreamEndpoint> = []
    ) -> Set<DialTarget> {
        var endpoints = Set<DialTarget>()
        func insertEndpoint(rawHost: String, port: UInt16) {
            let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
            if let literal = DestinationClassifier.parseIP(host) {
                endpoints.insert(.ip(literal.ip, port))
            } else if !host.isEmpty {
                let name = DestinationClassifier.dnsKey(host)
                endpoints.insert(.host(name, port))
                if name == "localhost" {
                    endpoints.insert(.ip("127.0.0.1", port))
                    endpoints.insert(.ip("::1", port))
                }
            }
        }
        for proxy in proxies {
            insertEndpoint(rawHost: proxy.host, port: proxy.port)
            if let ssh = proxy.sshTunnel {
                insertEndpoint(rawHost: ssh.remoteHost, port: ssh.remotePort)
            }
            if let hy2 = proxy.hysteria2 {
                insertEndpoint(rawHost: hy2.serverHost, port: hy2.serverPort)
            }
            if let vless = proxy.vlessReality {
                insertEndpoint(rawHost: vless.serverHost, port: vless.serverPort)
            }
        }
        for endpoint in resolved {
            if let parsed = DestinationClassifier.parseIP(endpoint.ip) {
                endpoints.insert(.ip(parsed.ip, endpoint.port))
            }
        }
        return endpoints
    }

    /// Endpoint exclusion also applies when the process identity is unavailable.
    static func reason(
        snapshot: CompiledRoutingSnapshot,
        process: MatchIdentity?,
        destination: DestinationContext
    ) -> BypassReason? {
        guard snapshot.config.isMasterEnabled else { return .masterDisabled }
        if let process {
            if let id = process.signingIdentifier, !id.isEmpty, snapshot.selfSigningIdentifiers.contains(id) {
                return .selfProcess
            }
            if let path = process.path, snapshot.selfBundlePrefixes.contains(where: { path.hasPrefix($0) }) {
                return .selfProcess
            }
            if snapshot.localProxyTargets.contains(where: { $0.matches(process) }) {
                return .registeredLocalProxyProcess
            }
        }

        if let ip = destination.remoteIP,
           snapshot.dynamicUpstreamIPs.contains(ip) || snapshot.upstreamEndpoints.contains(.ip(ip, destination.port)) {
            return .upstreamProxyEndpoint
        }
        if let host = destination.remoteHostname,
           snapshot.upstreamEndpoints.contains(.host(DestinationClassifier.dnsKey(host), destination.port)) {
            return .upstreamProxyEndpoint
        }
        if let process, process.uid != snapshot.config.ownerUID {
            return .differentOwnerUID
        }
        return nil
    }

    static func scopeReason(_ scope: DestinationScope, policy: DestinationScopePolicy) -> BypassReason? {
        switch scope {
        case .loopback: policy.bypassLoopback ? .loopbackDestination : nil
        case .linkLocal: policy.bypassLinkLocal ? .linkLocalDestination : nil
        case .privateLAN: policy.bypassPrivateLAN ? .privateLANDestination : nil
        case .tailscaleCGNAT: policy.bypassTailscaleCGNAT ? .tailscaleDestination : nil
        case .multicastOrBroadcast: policy.bypassMulticastAndBroadcast ? .multicastOrBroadcast : nil
        case .publicInternet, .fakeIP: nil
        }
    }
}
