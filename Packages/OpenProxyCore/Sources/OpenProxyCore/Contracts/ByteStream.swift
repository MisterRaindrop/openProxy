import Foundation

/// Bidirectional byte stream abstraction shared across NE flows, NWConnection upstreams, and unit-test mocks.
///
/// Frozen lifecycle guarantees:
/// - `read()` returns `nil` strictly on clean remote EOF (FIN).
/// - At most one concurrent `read()` and one concurrent `write(_:)` per direction.
/// - Caller waits for `write(_:)` to complete before issuing the next `read()`, providing natural backpressure.
/// - `finishWriting()` signals half-close (outbound FIN) without tearing down the inbound read half.
/// - `abort()` is synchronous, idempotent, thread-safe, and IMMEDIATELY terminates the underlying transport
///   so any suspended `read()`/`write(_:)` continuation resumes promptly (never deadlocking TaskGroups).
public protocol ByteStream: Sendable {
    func read() async throws -> Data?
    func write(_ data: Data) async throws
    func finishWriting() async throws
    func abort()
}

/// Wraps an underlying `ByteStream` with unconsumed bytes captured during proxy handshake
/// (e.g., when HTTP CONNECT response and first server TLS bytes arrive in the same TCP read).
public actor BufferedByteStream: ByteStream {
    private let underlying: any ByteStream
    private var prefixBuffer: Data

    public init(underlying: any ByteStream, initialBuffer: Data = Data()) {
        self.underlying = underlying
        self.prefixBuffer = initialBuffer
    }

    public func read() async throws -> Data? {
        if !prefixBuffer.isEmpty {
            let chunk = prefixBuffer
            prefixBuffer = Data()
            return chunk
        }
        return try await underlying.read()
    }

    public func write(_ data: Data) async throws {
        try await underlying.write(data)
    }

    public func finishWriting() async throws {
        try await underlying.finishWriting()
    }

    public nonisolated func abort() {
        underlying.abort()
    }
}

public struct HandshakeResult: Sendable {
    public let stream: any ByteStream
    public let leftoverBytes: Data

    public init(stream: any ByteStream, leftoverBytes: Data = Data()) {
        self.stream = stream
        self.leftoverBytes = leftoverBytes
    }

    public func makeBufferedStream() -> any ByteStream {
        if leftoverBytes.isEmpty {
            return stream
        }
        return BufferedByteStream(underlying: stream, initialBuffer: leftoverBytes)
    }
}

public struct DialParameters: Sendable, Equatable {
    public let host: String
    public let port: UInt16
    public let preferNoProxies: Bool
    public let timeoutSeconds: TimeInterval

    public init(
        host: String,
        port: UInt16,
        preferNoProxies: Bool = true,
        timeoutSeconds: TimeInterval = 8.0
    ) {
        self.host = host
        self.port = port
        self.preferNoProxies = preferNoProxies
        self.timeoutSeconds = timeoutSeconds
    }
}

/// Implemented by `NWConnectionUpstreamDialer` in production and mocked in unit tests.
public protocol UpstreamDialer: Sendable {
    func dial(_ parameters: DialParameters) async throws -> any ByteStream
}

/// Global and per-app resource limits protecting against Happy Eyeballs spikes and accidental loops.
public struct ResourceBudget: Codable, Sendable, Equatable {
    public let maxConcurrentHandshakes: Int
    public let maxActiveFlows: Int
    public let maxActiveFlowsPerApp: Int
    public let handshakeTimeoutSeconds: TimeInterval
    public let stopDrainTimeoutSeconds: TimeInterval
    public let maxNewFlowsPerSecondPerIdentity: Int

    public init(
        maxConcurrentHandshakes: Int = 64,
        maxActiveFlows: Int = 512,
        maxActiveFlowsPerApp: Int = 128,
        handshakeTimeoutSeconds: TimeInterval = 8.0,
        stopDrainTimeoutSeconds: TimeInterval = 3.0,
        maxNewFlowsPerSecondPerIdentity: Int = 120
    ) {
        self.maxConcurrentHandshakes = maxConcurrentHandshakes
        self.maxActiveFlows = maxActiveFlows
        self.maxActiveFlowsPerApp = maxActiveFlowsPerApp
        self.handshakeTimeoutSeconds = handshakeTimeoutSeconds
        self.stopDrainTimeoutSeconds = stopDrainTimeoutSeconds
        self.maxNewFlowsPerSecondPerIdentity = maxNewFlowsPerSecondPerIdentity
    }
}
