import Foundation

enum HardBypassFilter {
    static func upstreamEndpoints(_ proxies: [ProxyEndpoint]) -> Set<DialTarget> {
        var endpoints = Set<DialTarget>()
        for proxy in proxies {
            let host = proxy.host.trimmingCharacters(in: .whitespacesAndNewlines)
            if let literal = DestinationClassifier.parseIP(host) {
                endpoints.insert(.ip(literal.ip, proxy.port))
            } else if !host.isEmpty {
                let name = DestinationClassifier.dnsKey(host)
                endpoints.insert(.host(name, proxy.port))
                if name == "localhost" {
                    endpoints.insert(.ip("127.0.0.1", proxy.port))
                    endpoints.insert(.ip("::1", proxy.port))
                }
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
