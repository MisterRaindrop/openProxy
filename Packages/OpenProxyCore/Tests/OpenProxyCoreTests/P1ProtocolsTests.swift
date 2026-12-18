import Foundation
import Synchronization
import Testing
import OpenProxyCore

private final class P1Stream: ByteStream {
    private struct State {
        var chunks: ArraySlice<Data>
        var writes: [Data] = []
        var aborted = false
        var blockedRead: CheckedContinuation<Void, Never>?
    }

    private let state: Mutex<State>
    private let silent: Bool
    var writes: [Data] { state.withLock { $0.writes } }
    var aborted: Bool { state.withLock { $0.aborted } }
    var waiting: Bool { state.withLock { $0.blockedRead != nil } }

    init(_ chunks: [Data] = [], silent: Bool = false) {
        self.state = Mutex(State(chunks: chunks[...]))
        self.silent = silent
    }

    func read() async throws -> Data? {
        guard silent else { return state.withLock { $0.chunks.popFirst() } }

        // A pending transport callback needs abort() to wake up even if its task was cancelled.
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            Issue.record("Blocked read was never aborted")
            abort()
        }
        defer { watchdog.cancel() }
        await withCheckedContinuation { continuation in
            state.withLock {
                if $0.aborted { continuation.resume() }
                else { $0.blockedRead = continuation }
            }
        }
        throw ProxyFailureReason.flowClosedUnexpectedly
    }

    func write(_ data: Data) async throws {
        state.withLock { $0.writes.append(data) }
    }

    func finishWriting() async throws {}

    func abort() {
        let read = state.withLock { state in
            state.aborted = true
            defer { state.blockedRead = nil }
            return state.blockedRead
        }
        read?.resume()
    }
}

private actor P1Dialer: UpstreamDialer {
    private let streams: [P1Stream?]
    private(set) var calls: [DialParameters] = []

    init(_ streams: P1Stream?...) { self.streams = streams }

    func dial(_ parameters: DialParameters) async throws -> any ByteStream {
        let index = calls.count
        calls.append(parameters)
        guard index < streams.count else {
            Issue.record("Unexpected extra dial")
            throw ProxyFailureReason.proxyUnreachable
        }
        if index > 0, let previous = streams[index - 1] {
            #expect(previous.aborted, "The previous stream must be closed before dialing the next proxy")
        }
        guard let stream = streams[index] else { throw POSIXError(.ECONNREFUSED) }
        return stream
    }
}

@Suite("UDP and Failover Protocols")
struct P1ProtocolsTests {
    private let target = DialTarget.host("example.com", 443)
    private let primary = ProxyEndpoint(name: "primary", proto: .socks5, host: "127.0.0.1", port: 1080)
    private let backup = ProxyEndpoint(name: "backup", proto: .httpConnect, host: "::1", port: 8080)
    private let associateRequest = Data([5, 3, 0, 1, 0, 0, 0, 0, 0, 0])
    private let httpOK = Data("HTTP/1.1 200 OK\r\n\r\n".utf8)

    @Test("UDP headers have the correct ATYP, address bytes, network-order port and payload")
    func datagramRoundTrip() throws {
        let cases: [(DialTarget, [UInt8])] = [
            (.ip("192.0.2.1", 53), [1, 192, 0, 2, 1, 0, 53]),
            (.ip("2001:db8::1", 65535), [4, 32, 1, 13, 184] + Array(repeating: 0, count: 11) + [1, 255, 255]),
            (target, [3, 11] + Array("example.com".utf8) + [1, 187])
        ]
        for (destination, address) in cases {
            let header = Data([0, 0, 0] + address)
            for payload in [Data(), Data([0, 255, 1, 0, 3])] {
                let datagram = SOCKS5UDPDatagram(target: destination, payload: payload)
                let packet = try SOCKS5UDPCodec.encode(datagram)
                #expect(packet == header + payload)
                #expect(try SOCKS5UDPCodec.decode(packet) == datagram)
                // Data slices need not start at index zero.
                let slice = (Data([42]) + packet).dropFirst()
                #expect(try SOCKS5UDPCodec.decode(slice) == datagram)
            }
            for count in 0..<header.count {
                #expect(throws: ProxyFailureReason.proxyProtocolError) {
                    try SOCKS5UDPCodec.decode(header.prefix(count))
                }
            }
        }
    }

    @Test("Reject either reserved byte, all nonzero FRAG values and invalid addresses")
    func malformedDatagrams() throws {
        let datagram = SOCKS5UDPDatagram(target: target, payload: Data([1]))
        let packet = try SOCKS5UDPCodec.encode(datagram)
        for offset in 0...2 {
            for value: UInt8 in [1, 0x80, 0xff] {
                var invalid = packet
                invalid[offset] = value
                #expect(throws: ProxyFailureReason.proxyProtocolError) { try SOCKS5UDPCodec.decode(invalid) }
            }
        }
        let invalidAddresses: [[UInt8]] = [
            [9, 0, 0, 0, 0, 0, 53], [3, 0, 0, 53], [3, 255, 97, 0, 53],
            [3, 1, 0xff, 0, 53], [3, 1, 0, 0, 53], [1, 192, 0, 2, 1, 0, 0]
        ]
        for address in invalidAddresses {
            #expect(throws: ProxyFailureReason.proxyProtocolError) {
                try SOCKS5UDPCodec.decode(Data([0, 0, 0] + address))
            }
        }
        let invalidTargets: [DialTarget] = [
            .host("", 53), .host("bad host", 53), .host(String(repeating: "é", count: 128), 53),
            .ip("example.com", 53), .ip("::1", 0)
        ]
        for destination in invalidTargets {
            #expect(throws: ProxyFailureReason.missingDialTarget) {
                try SOCKS5UDPCodec.encode(SOCKS5UDPDatagram(target: destination, payload: Data()))
            }
        }
    }

    @Test("UDP ASSOCIATE retains its control stream and replaces only wildcard relay addresses")
    func associate() async throws {
        let cases: [([UInt8], String)] = [
            ([1, 0, 0, 0, 0], "proxy.test"),
            ([4] + Array(repeating: 0, count: 16), "proxy.test"),
            ([1, 192, 0, 2, 2], "192.0.2.2"),
            ([4] + Array(repeating: 0, count: 15) + [1], "::1"),
            ([3, 10] + Array("relay.test".utf8), "relay.test")
        ]
        for (address, expected) in cases {
            let stream = P1Stream([Data([5, 0, 5, 0, 0] + address + [0x12, 0x34])])
            let association = try await SOCKS5UDPClient.associate(
                stream: stream, proxyHost: "proxy.test", credentials: nil
            )
            #expect(stream.writes == [Data([5, 1, 0]), associateRequest])
            #expect(association.relayHost == expected)
            #expect(association.relayPort == 0x1234)
            #expect(!stream.aborted)
            association.controlStream.abort()
            #expect(stream.aborted)
        }
    }

    @Test("RFC 1929 uses UTF-8 lengths and handles replies split across TCP reads")
    func associateAuthenticated() async throws {
        let auth = ProxyCredentials(proxyID: primary.id, username: "名", password: "pw")
        let bytes: [UInt8] = [5, 2, 1, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0x1f, 0x90]
        let stream = P1Stream(bytes.map { Data([$0]) })
        let result = try await SOCKS5UDPClient.associate(
            stream: stream, proxyHost: primary.host, credentials: auth
        )
        #expect(result.relayHost == primary.host && result.relayPort == 8080)
        #expect(stream.writes == [
            Data([5, 2, 0, 2]), Data([1, 3]) + Data("名".utf8) + Data([2, 112, 119]), associateRequest
        ])
    }

    @Test("Invalid greeting, credentials, ASSOCIATE response or truncated relay closes the stream")
    func associateFailures() async {
        let auth = ProxyCredentials(proxyID: primary.id, username: "a", password: "b")
        let cases: [([UInt8], ProxyCredentials?, ProxyFailureReason)] = [
            ([4, 0], nil, .proxyProtocolError), ([5, 255], nil, .proxyAuthFailed),
            ([5, 2], nil, .missingCredentials), ([5, 2, 1, 1], auth, .proxyAuthFailed),
            ([5, 2, 2, 0], auth, .proxyProtocolError), ([5, 0, 5, 7, 0, 1], nil, .udpAssociateFailed),
            ([5, 0, 5, 0, 1, 1], nil, .proxyProtocolError), ([5, 0, 5, 0, 0, 9], nil, .proxyProtocolError),
            ([5, 0, 5, 0, 0, 3, 0], nil, .proxyProtocolError), ([5, 0, 5, 0, 0, 4, 1], nil, .proxyProtocolError),
            ([5, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0], nil, .proxyProtocolError)
        ]
        for (bytes, credentials, reason) in cases {
            let stream = P1Stream([Data(bytes)])
            await #expect(throws: reason) {
                try await SOCKS5UDPClient.associate(stream: stream, proxyHost: primary.host, credentials: credentials)
            }
            #expect(stream.aborted)
        }
    }

    @Test("Primary success hands off coalesced application bytes once and never dials a backup")
    func primarySuccess() async throws {
        let stream = P1Stream([Data([5, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0, 42])])
        let dialer = P1Dialer(stream)
        let connected = try await FailoverConnector.connectTCP(
            primary: primary, fallback: backup, credentialsFor: { _ in nil },
            target: target, dialer: dialer, timeoutSeconds: 1
        )
        #expect(!connected.usedFallback)
        #expect(connected.proxyID == primary.id && connected.proxyName == primary.name)
        let buffered = connected.handshake.makeBufferedStream()
        #expect(try await buffered.read() == Data([42]))
        #expect(try await buffered.read() == nil)
        #expect(!stream.aborted)
        #expect(await dialer.calls.count == 1)
    }

    @Test("A SOCKS5 protocol failure closes the primary before an authenticated HTTP fallback")
    func failover() async throws {
        let first = P1Stream([Data([4, 0])])
        let second = P1Stream([httpOK + Data([1, 2])])
        let dialer = P1Dialer(first, second)
        let auth = ProxyCredentials(proxyID: backup.id, username: "user", password: "pass")
        let connected = try await FailoverConnector.connectTCP(
            primary: primary, fallback: backup, credentialsFor: { $0 == auth.proxyID ? auth : nil },
            target: target, dialer: dialer, timeoutSeconds: 1.5, shouldDialFallback: { true }
        )
        #expect(connected.usedFallback)
        #expect(connected.proxyID == backup.id && connected.proxyName == backup.name)
        #expect(connected.handshake.leftoverBytes == Data([1, 2]))
        #expect(first.aborted && !second.aborted)
        #expect(first.writes == [Data([5, 1, 0])])
        let request = try #require(second.writes.first)
        #expect(String(decoding: request, as: UTF8.self).contains("Proxy-Authorization: Basic dXNlcjpwYXNz\r\n"))
        #expect(await dialer.calls == [
            DialParameters(host: primary.host, port: primary.port, timeoutSeconds: 1.5),
            DialParameters(host: backup.host, port: backup.port, timeoutSeconds: 1.5)
        ])
    }

    @Test("An unreachable or silent primary gets exactly one fallback", arguments: [true, false])
    func unreachableOrTimeout(silent: Bool) async throws {
        let first = silent ? P1Stream(silent: true) : nil
        let dialer = P1Dialer(first, P1Stream([httpOK]))
        let result = try await FailoverConnector.connectTCP(
            primary: primary, fallback: backup, credentialsFor: { _ in nil },
            target: target, dialer: dialer, timeoutSeconds: 0.1
        )
        #expect(result.usedFallback && result.proxyID == backup.id)
        #expect(await dialer.calls.count == 2)
        if let first { #expect(first.aborted) }
    }

    @Test("An ineligible backup is never dialed and preserves the primary failure")
    func blockedFallback() async {
        let dialer = P1Dialer(nil, P1Stream([httpOK]))
        await #expect(throws: ProxyFailureReason.proxyUnreachable) {
            try await FailoverConnector.connectTCP(
                primary: primary, fallback: backup, credentialsFor: { _ in nil },
                target: target, dialer: dialer, timeoutSeconds: 1, shouldDialFallback: { false }
            )
        }
        #expect(await dialer.calls == [DialParameters(host: primary.host, port: primary.port, timeoutSeconds: 1)])
    }

    @Test("Fallback eligibility is checked after the primary handshake fails")
    func fallbackEligibilityTiming() async {
        let first = P1Stream([Data([4, 0])])
        let dialer = P1Dialer(first, P1Stream([httpOK]))
        await #expect(throws: ProxyFailureReason.proxyProtocolError) {
            try await FailoverConnector.connectTCP(
                primary: primary, fallback: backup, credentialsFor: { _ in nil },
                target: target, dialer: dialer, timeoutSeconds: 1, shouldDialFallback: { !first.aborted }
            )
        }
        #expect(first.aborted)
        #expect(await dialer.calls.count == 1)
    }

    @Test("Both failed handshakes close their streams and propagate the backup error")
    func bothFail() async {
        let first = P1Stream()
        let second = P1Stream([Data("HTTP/1.1 407 Unauthorized\r\n\r\n".utf8)])
        let dialer = P1Dialer(first, second)
        await #expect(throws: ProxyFailureReason.proxyAuthFailed) {
            try await FailoverConnector.connectTCP(
                primary: primary, fallback: backup, credentialsFor: { _ in nil },
                target: target, dialer: dialer, timeoutSeconds: 1
            )
        }
        #expect(first.aborted && second.aborted)
        #expect(await dialer.calls.count == 2)
    }

    @Test("Cancellation aborts a pending handshake without dialing the backup", arguments: [true, false])
    func cancelHandshake(udp: Bool) async throws {
        let stream = P1Stream(silent: true)
        let dialer = P1Dialer(stream)
        let task = Task {
            if udp {
                _ = try await SOCKS5UDPClient.associate(stream: stream, proxyHost: primary.host, credentials: nil)
            } else {
                _ = try await FailoverConnector.connectTCP(
                    primary: primary, fallback: backup, credentialsFor: { _ in nil },
                    target: target, dialer: dialer, timeoutSeconds: 5
                )
            }
        }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(1)
        while !stream.waiting {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(1))
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(stream.aborted)
        #expect(await dialer.calls.count == (udp ? 0 : 1))
    }

    @Test("No retry with no backup, a repeated ID, rejected authentication or a rejected target")
    func noRetry() async {
        let cases: [(ProxyEndpoint?, [UInt8], ProxyFailureReason)] = [
            (nil, [4, 0], .proxyProtocolError), (primary, [4, 0], .proxyProtocolError),
            (backup, [5, 255], .proxyAuthFailed), (backup, [5, 0, 5, 2, 0, 1], .upstreamRejectedTarget)
        ]
        for (fallback, reply, expected) in cases {
            let stream = P1Stream([Data(reply)])
            let dialer = P1Dialer(stream)
            await #expect(throws: expected) {
                try await FailoverConnector.connectTCP(
                    primary: primary, fallback: fallback, credentialsFor: { _ in nil },
                    target: target, dialer: dialer, timeoutSeconds: 1
                )
            }
            #expect(stream.aborted)
            #expect(await dialer.calls.count == 1)
        }
    }

    @Test("Credential ownership and plaintext consent are checked before dialing either endpoint")
    func credentialPolicy() async {
        let remote = ProxyEndpoint(name: "remote", proto: .httpConnect, host: "127.example.com",
                                   port: 3128, username: "user")
        let cases: [(ProxyCredentials?, ProxyFailureReason)] = [
            (nil, .missingCredentials),
            (ProxyCredentials(proxyID: backup.id, username: "user", password: "pw"), .missingCredentials),
            (ProxyCredentials(proxyID: remote.id, username: "user", password: "pw"), .plaintextRemoteAuthNotAllowed)
        ]
        for (credentials, expected) in cases {
            for isFallback in [true, false] {
                let dialer = P1Dialer(nil)
                await #expect(throws: expected) {
                    try await FailoverConnector.connectTCP(
                        primary: isFallback ? primary : remote, fallback: isFallback ? remote : backup,
                        credentialsFor: { $0 == remote.id ? credentials : nil },
                        target: target, dialer: dialer, timeoutSeconds: 1
                    )
                }
                #expect(await dialer.calls.count == (isFallback ? 1 : 0))
            }
        }
    }
}
