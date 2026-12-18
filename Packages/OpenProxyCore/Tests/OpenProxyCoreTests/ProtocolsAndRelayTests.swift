import Foundation
import Synchronization
import Testing
@testable import OpenProxyCore

// Deliberately insensitive to Task.cancel(): like an outstanding transport callback,
// a blocked operation resumes only on explicit completion or synchronous abort().
private final class StreamGate: Sendable {
    private struct State {
        var result: Result<Void, ProxyFailureReason>?
        var waiter: CheckedContinuation<Void, any Error>?
    }
    private let state = Mutex(State())
    var waiting: Bool { state.withLock { $0.waiter != nil } }

    func wait() async throws {
        try await withCheckedThrowingContinuation { continuation in
            let result = state.withLock { state -> Result<Void, ProxyFailureReason>? in
                if let result = state.result { return result }
                precondition(state.waiter == nil)
                state.waiter = continuation
                return nil
            }
            if let result { continuation.resume(with: result) }
        }
    }

    func resolve(_ result: Result<Void, ProxyFailureReason> = .success(())) {
        let waiter = state.withLock { state -> CheckedContinuation<Void, any Error>? in
            guard state.result == nil else { return nil }
            state.result = result
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(with: result)
    }
}

private final class ScriptedStream: ByteStream {
    enum Pause { case none, untilFIN, atEOF, onWrite }
    struct State {
        var readCount = 0
        var writes: [Data] = []
        var finishCount = 0
        var aborted = false
    }

    private let chunks: [Data]
    private let pause: Pause
    private let state = Mutex(State())
    let gate = StreamGate()
    var snapshot: State { state.withLock { $0 } }

    init(_ chunks: [Data] = [], pause: Pause = .none) {
        self.chunks = chunks
        self.pause = pause
    }

    func read() async throws -> Data? {
        if pause == .untilFIN { try await gate.wait() }
        let index = state.withLock { state in
            defer { state.readCount += 1 }
            return state.readCount
        }
        if index < chunks.count { return chunks[index] }
        if pause == .atEOF { try await gate.wait() }
        return nil
    }

    func write(_ data: Data) async throws {
        if pause == .onWrite { try await gate.wait() }
        state.withLock { $0.writes.append(data) }
    }

    func finishWriting() async throws {
        state.withLock { $0.finishCount += 1 }
        if pause == .untilFIN { gate.resolve() }
    }

    func abort() {
        state.withLock { $0.aborted = true }
        gate.resolve(.failure(.flowClosedUnexpectedly))
    }
}

private final class ProbeDialer: UpstreamDialer {
    let stream: ScriptedStream?
    let calls = Mutex<[DialParameters]>([])

    init(_ stream: ScriptedStream? = nil) { self.stream = stream }

    func dial(_ parameters: DialParameters) async throws -> any ByteStream {
        calls.withLock { $0.append(parameters) }
        guard let stream else { throw ProxyFailureReason.proxyUnreachable }
        return stream
    }
}

@Suite("Protocols and relay")
struct ProtocolsAndRelayTests {
    private let target = DialTarget.host("example.com", 443)
    private let auth = ProxyCredentials(proxyID: UUID(), username: "user", password: "pass")
    private let payload = Data([0x16, 0x03, 0x01, 0x00, 0xff])

    @Test("CONNECT preserves the first server record exactly once and uses bracketed IPv6 + Basic")
    func connectLeftovers() async throws {
        let stream = ScriptedStream([
            Data("HTTP/1.1 103 Early Hints\r\n\r\nHTTP/1.1 204 OK\r\nX: y\r".utf8),
            Data([10, 13]), Data([10]) + payload, Data([42])
        ])
        let result = try await HTTPConnectClient.handshake(
            stream: stream, target: .ip("2001:db8::1", 8443), credentials: auth
        )
        let request = "CONNECT [2001:db8::1]:8443 HTTP/1.1\r\nHost: [2001:db8::1]:8443\r\n"
            + "Proxy-Authorization: Basic dXNlcjpwYXNz\r\n\r\n"
        #expect(stream.snapshot.writes == [Data(request.utf8)])
        #expect(result.leftoverBytes == payload)
        let buffered = result.makeBufferedStream()
        #expect(try await buffered.read() == payload)
        #expect(try await buffered.read() == Data([42]))
        #expect(try await buffered.read() == nil)
    }

    @Test("CONNECT counts headers only, including the terminating CRLF")
    func connectHeaderLimit() async throws {
        let start = Data("HTTP/1.1 200 OK\r\nX: ".utf8)
        let header = start + Data(repeating: 65, count: 16_384 - start.count - 4)
        let body = Data(repeating: 0xff, count: 32_768)
        let result = try await HTTPConnectClient.handshake(
            stream: ScriptedStream([header, Data("\r\n\r\n".utf8) + body]), target: target, credentials: nil
        )
        #expect(result.leftoverBytes == body)
        for ending in ["!\r\n\r\n", "!!!!"] {
            await #expect(throws: ProxyFailureReason.proxyProtocolError) {
                try await HTTPConnectClient.handshake(
                    stream: ScriptedStream([header + Data(ending.utf8)]), target: target, credentials: nil
                )
            }
        }
    }

    @Test("CONNECT rejects invalid status lines, truncated responses, 407, non-success and header injection")
    func connectRejections() async {
        let cases: [(String, ProxyFailureReason)] = [
            ("HTTP/1.1 407 Proxy Authentication Required\r\n\r\n", .proxyAuthFailed),
            ("HTTP/1.0 502 Bad Gateway\r\n\r\n", .upstreamRejectedTarget),
            ("HTTP/1.1 200 OK\r\n", .proxyProtocolError),
            ("HTTP/1.1 2000\r\n\r\n", .proxyProtocolError),
            ("XYZ 200 OK\r\n\r\n", .proxyProtocolError)
        ]
        for (response, expected) in cases {
            await #expect(throws: expected) {
                try await HTTPConnectClient.handshake(
                    stream: ScriptedStream([Data(response.utf8)]), target: target, credentials: nil
                )
            }
        }
        let stream = ScriptedStream()
        await #expect(throws: ProxyFailureReason.missingDialTarget) {
            try await HTTPConnectClient.handshake(
                stream: stream, target: .host("a\r\nX: b", 80), credentials: nil
            )
        }
        #expect(stream.snapshot.writes.isEmpty)
    }

    @Test("SOCKS5 fragmented greeting, RFC 1929 UTF-8 byte lengths, domain reply and coalesced payload")
    func socksAuth() async throws {
        let credentials = ProxyCredentials(proxyID: UUID(), username: "名", password: "pw")
        let bytes: [UInt8] = [5, 2, 1, 0, 5, 0, 0, 3, 3, 97, 98, 99, 0x12]
        let stream = ScriptedStream(bytes.map { Data([$0]) } + [Data([0x34]) + payload])
        let result = try await SOCKS5TCPClient.handshake(stream: stream, target: target, credentials: credentials)
        #expect(stream.snapshot.writes == [
            Data([5, 2, 0, 2]),
            Data([1, 3]) + Data("名".utf8) + Data([2, 112, 119]),
            Data([5, 1, 0, 3, 11]) + Data("example.com".utf8) + Data([1, 187])
        ])
        #expect(result.leftoverBytes == payload)
        #expect(try await result.makeBufferedStream().read() == payload)
    }

    @Test("SOCKS5 coalesced replies, numeric targets and IPv4/IPv6 BND.ADDR")
    func socksAddresses() async throws {
        let cases: [(String, UInt8, [UInt8])] = [
            ("192.0.2.1", 1, [192, 0, 2, 1]),
            ("[2001:db8::1]", 4, [32, 1, 13, 184] + Array(repeating: 0, count: 11) + [1])
        ]
        for (host, atyp, address) in cases {
            let reply = Data([5, 0, 5, 0, 0, atyp] + address + [0, 80]) + payload
            let stream = ScriptedStream([reply])
            let result = try await SOCKS5TCPClient.handshake(
                stream: stream, target: .ip(host, 8080), credentials: nil
            )
            #expect(stream.snapshot.writes == [Data([5, 1, 0]), Data([5, 1, 0, atyp] + address + [31, 144])])
            #expect(result.leftoverBytes == payload)
        }
    }

    @Test("SOCKS5 all REP codes, reserved byte, authentication failures and early EOF")
    func socksErrors() async {
        let cases: [([UInt8], ProxyFailureReason)] = [
            ([5, 255], .proxyAuthFailed), ([5, 2, 1, 1], .proxyAuthFailed),
            ([5, 2, 2, 0], .proxyProtocolError), ([4, 0], .proxyProtocolError),
            ([5, 0, 5, 0, 1, 1], .proxyProtocolError), ([5, 0, 5, 0, 0, 3, 0], .proxyProtocolError),
            ([5, 0, 5, 0, 0, 4, 0], .proxyProtocolError), ([5, 0, 5, 0, 0, 6], .proxyProtocolError)
        ]
        let replies: [(UInt8, ProxyFailureReason)] = [
            (1, .proxyProtocolError), (2, .upstreamRejectedTarget), (3, .upstreamRejectedTarget),
            (4, .upstreamRejectedTarget), (5, .upstreamRejectedTarget), (6, .proxyHandshakeTimeout),
            (7, .proxyProtocolError), (8, .proxyProtocolError), (255, .proxyProtocolError)
        ]
        for (bytes, expected) in cases + replies.map({ ([5, 0, 5, $0.0, 0, 1], $0.1) }) {
            await #expect(throws: expected) {
                try await SOCKS5TCPClient.handshake(stream: ScriptedStream([Data(bytes)]), target: target, credentials: auth)
            }
        }
        await #expect(throws: ProxyFailureReason.missingCredentials) {
            try await SOCKS5TCPClient.handshake(stream: ScriptedStream([Data([5, 2])]), target: target, credentials: nil)
        }
        let invalid = ProxyCredentials(proxyID: UUID(), username: "u", password: String(repeating: "x", count: 256))
        await #expect(throws: ProxyFailureReason.proxyAuthFailed) {
            try await SOCKS5TCPClient.handshake(
                stream: ScriptedStream([Data([5, 2])]), target: target, credentials: invalid
            )
        }
    }

    // Keep a regression from hanging the entire test process if a group joins before aborting.
    private func watchdog(_ streams: ScriptedStream...) -> Task<Void, Never> {
        Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            Issue.record("Transport still blocked after 2 seconds")
            for stream in streams { stream.abort() }
        }
    }

    private func waitUntilBlocked(_ streams: ScriptedStream...) async throws {
        let deadline = ContinuousClock.now + .seconds(1)
        while !streams.allSatisfy({ $0.gate.waiting }) {
            guard ContinuousClock.now < deadline else { throw ProxyFailureReason.proxyHandshakeTimeout }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    @Test("Either FIN leaves the opposite pump alive for the complete response", arguments: [true, false])
    func halfClose(localFirst: Bool) async throws {
        let first = ScriptedStream([Data([1, 2])])
        let second = ScriptedStream([Data([3]), Data([4, 5, 6])], pause: .untilFIN)
        let timeout = watchdog(first, second)
        defer { timeout.cancel() }
        let updates = Mutex<[RelayStats]>([])
        let result = try await TCPRelayEngine.relay(
            local: localFirst ? first : second, upstream: localFirst ? second : first
        ) { stats in
            updates.withLock { $0.append(stats) }
        }
        #expect(first.snapshot.writes == [Data([3]), Data([4, 5, 6])])
        #expect(second.snapshot.writes == [Data([1, 2])])
        #expect(first.snapshot.finishCount == 1 && second.snapshot.finishCount == 1)
        #expect(!first.snapshot.aborted && !second.snapshot.aborted)
        #expect(result == RelayStats(bytesUp: localFirst ? 2 : 4, bytesDown: localFirst ? 4 : 2))
        let snapshots = updates.withLock { $0 }
        #expect(snapshots.map { $0.bytesUp + $0.bytesDown } == [2, 3, 6])
        #expect(snapshots.last == result)
    }

    @Test("Pending write applies backpressure, write failure aborts a blocked peer")
    func backpressure() async throws {
        let local = ScriptedStream([Data([1]), Data([2])], pause: .onWrite)
        let upstream = ScriptedStream([Data([3])], pause: .onWrite)
        let timeout = watchdog(local, upstream)
        defer { timeout.cancel() }
        let task = Task { try await TCPRelayEngine.relay(local: local, upstream: upstream) }
        try await waitUntilBlocked(local, upstream)
        #expect(local.snapshot.readCount == 1)
        upstream.gate.resolve(.failure(.proxyUnreachable))
        await #expect(throws: ProxyFailureReason.proxyUnreachable) { try await task.value }
        #expect(local.snapshot.aborted && upstream.snapshot.aborted)
    }

    @Test("A buffered CONNECT stream relays all bytes once and resumes after a slow write")
    func bufferedRelay() async throws {
        let local = ScriptedStream(pause: .onWrite)
        let upstream = ScriptedStream([Data("HTTP/1.1 200 OK\r\n\r\n".utf8) + payload, Data([42])])
        let result = try await HTTPConnectClient.handshake(stream: upstream, target: target, credentials: nil)
        let timeout = watchdog(local, upstream)
        defer { timeout.cancel() }
        let task = Task { try await TCPRelayEngine.relay(local: local, upstream: result.makeBufferedStream()) }
        try await waitUntilBlocked(local)
        #expect(upstream.snapshot.readCount == 1)
        local.gate.resolve()
        let stats = try await task.value
        #expect(local.snapshot.writes == [payload, Data([42])])
        #expect(stats == RelayStats(bytesUp: 0, bytesDown: UInt64(payload.count + 1)))
    }

    @Test("Read failure releases the opposite blocked read before task group teardown")
    func readFailure() async throws {
        let local = ScriptedStream(pause: .atEOF)
        let upstream = ScriptedStream(pause: .atEOF)
        let timeout = watchdog(local, upstream)
        defer { timeout.cancel() }
        let task = Task { try await TCPRelayEngine.relay(local: local, upstream: upstream) }
        try await waitUntilBlocked(local, upstream)
        local.gate.resolve(.failure(.proxyUnreachable))
        await #expect(throws: ProxyFailureReason.proxyUnreachable) { try await task.value }
        #expect(local.snapshot.aborted && upstream.snapshot.aborted)
    }

    @Test("External cancellation synchronously aborts both streams during blocked I/O", arguments: [false, true])
    func cancellation(blockWrite: Bool) async throws {
        let local = ScriptedStream(blockWrite ? [payload] : [], pause: .atEOF)
        let upstream = ScriptedStream(pause: blockWrite ? .onWrite : .atEOF)
        let timeout = watchdog(local, upstream)
        defer { timeout.cancel() }
        let task = Task { try await TCPRelayEngine.relay(local: local, upstream: upstream) }
        if blockWrite {
            try await waitUntilBlocked(upstream)
        } else {
            try await waitUntilBlocked(local, upstream)
        }
        task.cancel()
        #expect(local.snapshot.aborted && upstream.snapshot.aborted)
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test("A parent deadline cancels the relay without deadlocking its own task group")
    func relayTimeout() async throws {
        let local = ScriptedStream(pause: .atEOF)
        let upstream = ScriptedStream(pause: .atEOF)
        let timeout = watchdog(local, upstream)
        defer { timeout.cancel() }
        try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                _ = try await TCPRelayEngine.relay(local: local, upstream: upstream)
                return false
            }
            group.addTask {
                try await waitUntilBlocked(local, upstream)
                try await Task.sleep(for: .milliseconds(10))
                return true
            }
            let timedOut = try await group.next()
            group.cancelAll()
            #expect(timedOut == true)
        }
        #expect(local.snapshot.aborted && upstream.snapshot.aborted)
    }

    @Test("Probe uses one connection, labels its executor and never claims UDP success")
    func probeSuccess() async throws {
        let endpoint = ProxyEndpoint(name: "proxy", proto: .socks5, host: "127.0.0.1", port: 1080)
        let stream = ScriptedStream([Data([5, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0])])
        let dialer = ProbeDialer(stream)
        let service = ProxyProbeService(dialer: dialer, executor: .systemExtension)
        let report = await service.probe(endpoint: endpoint, credentials: nil, testHost: "192.0.2.1", testPort: 80)
        #expect(dialer.calls.withLock { $0 } == [DialParameters(host: endpoint.host, port: endpoint.port)])
        #expect(stream.snapshot.writes.last == Data([5, 1, 0, 1, 192, 0, 2, 1, 0, 80]))
        #expect(stream.snapshot.aborted)
        #expect(report.proxyName == endpoint.name && report.executor == .systemExtension)
        #expect(report.tcpConnect.status == .passed && report.tcpTunnel.status == .passed)
        #expect(report.tcpConnect.latencyMs != nil && report.tcpTunnel.latencyMs != nil)
        for stage in [report.udpAssociate, report.udpEcho] {
            #expect(stage.status == .skipped && stage.detail.contains("Tools/openproxy-probe"))
        }
    }

    @Test("Probe distinguishes a failed dial from a rejected tunnel and redacts response text")
    func probeFailures() async {
        let endpoint = ProxyEndpoint(id: auth.proxyID, name: "proxy", proto: .httpConnect, host: "::1", port: 3128)
        let failed = await ProxyProbeService(dialer: ProbeDialer(), executor: .appProcess)
            .probe(endpoint: endpoint, credentials: nil)
        #expect(failed.tcpConnect.status == .failed && failed.tcpTunnel.status == .skipped)

        let stream = ScriptedStream([Data("HTTP/1.1 407 secret\r\n\r\n".utf8)])
        let service: any ProxyProbing = ProxyProbeService(dialer: ProbeDialer(stream), executor: .appProcess)
        let report = await service.probe(endpoint: endpoint, credentials: auth)
        #expect(report.executor == .appProcess)
        #expect(report.tcpConnect.status == .passed && report.tcpTunnel.status == .failed)
        #expect(report.tcpTunnel.detail == ProxyFailureReason.proxyAuthFailed.userFacingSummary)
        #expect(stream.snapshot.writes.first?.starts(with: "CONNECT example.com:443 ".utf8) == true)
        #expect(stream.snapshot.aborted)
    }

    @Test("Probe enforces credential ownership, missing credentials and remote plaintext consent")
    func probeCredentials() async {
        var endpoint = ProxyEndpoint(id: auth.proxyID, name: "proxy", proto: .httpConnect,
                                     host: "127.example.com", port: 8080, username: auth.username)
        func check(_ credentials: ProxyCredentials?, _ expected: ProxyFailureReason) async {
            let stream = ScriptedStream()
            let service = ProxyProbeService(dialer: ProbeDialer(stream), executor: .appProcess)
            let report = await service.probe(endpoint: endpoint, credentials: credentials)
            #expect(report.tcpTunnel.detail == expected.userFacingSummary)
            #expect(stream.snapshot.writes.isEmpty)
            #expect(stream.snapshot.aborted)
        }
        await check(nil, .missingCredentials)
        await check(auth, .plaintextRemoteAuthNotAllowed)
        let mismatched = ProxyCredentials(proxyID: UUID(), username: "other", password: "secret")
        await check(mismatched, .missingCredentials)
        for host in ["127.example.com", "[0:0:0:0:0:0:0:1]", "::ffff:127.0.0.1"] {
            endpoint.host = host
            endpoint.allowPlaintextRemoteAuth = host == "127.example.com"
            let stream = ScriptedStream([Data("HTTP/1.1 200 OK\r\n\r\n".utf8)])
            let service = ProxyProbeService(dialer: ProbeDialer(stream), executor: .appProcess)
            let allowed = await service.probe(endpoint: endpoint, credentials: auth)
            #expect(allowed.tcpTunnel.status == .passed)
        }
    }

    @Test("Cancelling a probe wakes a blocked handshake for both protocols", arguments: ProxyProtocol.allCases)
    func probeCancellation(proto: ProxyProtocol) async throws {
        let endpoint = ProxyEndpoint(name: "proxy", proto: proto, host: "localhost", port: 1080)
        let stream = ScriptedStream(pause: .atEOF)
        let timeout = watchdog(stream)
        defer { timeout.cancel() }
        let service = ProxyProbeService(dialer: ProbeDialer(stream), executor: .systemExtension)
        let task = Task { await service.probe(endpoint: endpoint, credentials: nil) }
        try await waitUntilBlocked(stream)
        task.cancel()
        let report = await task.value
        #expect(report.tcpConnect.status == .passed && report.tcpTunnel.status == .failed)
        #expect(report.tcpTunnel.detail == "探测已取消")
        #expect(stream.snapshot.aborted)
    }

    @Test("Probe timeout aborts a silent proxy while retaining the successful TCP stage")
    func probeTimeout() async {
        let endpoint = ProxyEndpoint(name: "proxy", proto: .httpConnect, host: "localhost", port: 8080)
        let stream = ScriptedStream(pause: .atEOF)
        let timeout = watchdog(stream)
        defer { timeout.cancel() }
        let service = ProxyProbeService(dialer: ProbeDialer(stream), executor: .appProcess, handshakeTimeout: .milliseconds(30))
        let report = await service.probe(endpoint: endpoint, credentials: nil)
        #expect(report.tcpConnect.status == .passed && report.tcpTunnel.status == .failed)
        #expect(report.tcpTunnel.detail == ProxyFailureReason.proxyHandshakeTimeout.userFacingSummary)
        #expect(stream.snapshot.aborted)
    }
}
