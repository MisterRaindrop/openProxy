import Foundation

public struct ConnectedUpstream: Sendable {
    public let proxyID: ProxyID
    public let proxyName: String
    public let handshake: HandshakeResult
    public let usedFallback: Bool
}

public enum FailoverConnector {
    /// Each endpoint gets one dial and handshake. Once a tunnel is returned, only the
    /// caller owns it, including any application bytes coalesced with the reply.
    /// If `shouldDialFallback` rejects a retry, the primary failure is preserved.
    public static func connectTCP(
        primary: ProxyEndpoint,
        fallback: ProxyEndpoint?,
        credentialsFor: @Sendable (ProxyID) -> ProxyCredentials?,
        target: DialTarget,
        dialer: any UpstreamDialer,
        timeoutSeconds: TimeInterval,
        shouldDialFallback: (@Sendable () -> Bool)? = nil
    ) async throws -> ConnectedUpstream {
        guard timeoutSeconds > 0, timeoutSeconds.isFinite else { throw ProxyFailureReason.proxyHandshakeTimeout }

        func connect(_ endpoint: ProxyEndpoint) async throws -> ConnectedUpstream {
            try Task.checkCancellation()
            let credentials = credentialsFor(endpoint.id)
            try validate(credentials, for: endpoint)
            let handshake = try await openTunnel(
                endpoint: endpoint, credentials: credentials, target: target,
                dialer: dialer, timeoutSeconds: timeoutSeconds
            )
            return ConnectedUpstream(
                proxyID: endpoint.id, proxyName: endpoint.name,
                handshake: handshake, usedFallback: endpoint.id != primary.id
            )
        }

        do {
            return try await connect(primary)
        } catch let reason as ProxyFailureReason {
            guard let fallback, fallback.id != primary.id,
                  reason == .proxyUnreachable || reason == .proxyHandshakeTimeout || reason == .proxyProtocolError
            else { throw reason }
            if let shouldDialFallback, !shouldDialFallback() { throw reason }
            return try await connect(fallback)
        }
    }

    private static func validate(_ credentials: ProxyCredentials?, for endpoint: ProxyEndpoint) throws {
        guard let credentials else {
            if endpoint.requiresAuth { throw ProxyFailureReason.missingCredentials }
            return
        }
        guard credentials.proxyID == endpoint.id else { throw ProxyFailureReason.missingCredentials }
        let local = endpoint.host.lowercased() == "localhost" || ProxyIPLiteral(endpoint.host)?.isLoopback == true
        guard local || endpoint.allowPlaintextRemoteAuth else {
            throw ProxyFailureReason.plaintextRemoteAuthNotAllowed
        }
    }

    private static func openTunnel(
        endpoint: ProxyEndpoint,
        credentials: ProxyCredentials?,
        target: DialTarget,
        dialer: any UpstreamDialer,
        timeoutSeconds: TimeInterval
    ) async throws -> HandshakeResult {
        let parameters = DialParameters(host: endpoint.host, port: endpoint.port, timeoutSeconds: timeoutSeconds)
        let deadline = ContinuousClock.now + .seconds(timeoutSeconds)
        return try await withThrowingTaskGroup(of: HandshakeResult.self) { group in
            group.addTask {
                try Task.checkCancellation()
                let stream = try await dialer.dial(parameters)
                do {
                    try Task.checkCancellation()
                    switch endpoint.proto {
                    case .socks5:
                        return try await SOCKS5TCPClient.handshake(
                            stream: stream, target: target, credentials: credentials
                        )
                    case .httpConnect:
                        return try await HTTPConnectClient.handshake(
                            stream: stream, target: target, credentials: credentials
                        )
                    }
                } catch {
                    stream.abort()
                    throw error
                }
            }
            group.addTask {
                try await Task.sleep(until: deadline, clock: .continuous)
                throw ProxyFailureReason.proxyHandshakeTimeout
            }
            do {
                guard let result = try await group.next() else { throw CancellationError() }
                group.cancelAll()
                if Task.isCancelled {
                    result.stream.abort()
                    throw CancellationError()
                }
                return result
            } catch {
                // Cancellation wakes a blocked handshake via the client's abort handler.
                // If the timer won just as the handshake succeeded, close that stream too.
                group.cancelAll()
                if let late = try? await group.next() { late.stream.abort() }
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                throw error as? ProxyFailureReason ?? .proxyUnreachable
            }
        }
    }
}
