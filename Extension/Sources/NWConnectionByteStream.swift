import Foundation
import Network
import OpenProxyCore
import Synchronization

/// Shared by the two callback-based transports. Only the thread that removes a
/// continuation from its slot may resume it. Neither callbacks nor framework
/// methods run under the mutex, even if cancellation precedes registration.
final class StreamOperations: Sendable {
    private typealias Waiter<T> = CheckedContinuation<T, any Error>

    private struct State {
        var opening: Waiter<Void>?
        var ready = false
        var reader: Waiter<Data?>?
        var writer: Waiter<Void>?
        var readEnd: Result<Data?, any Error>?
        var writeFinished = false
        var closedCleanly = false
        var failure: ProxyFailureReason?
    }

    private let state = Mutex(State())
    private let close: @Sendable (ProxyFailureReason) -> Void

    init(close: @escaping @Sendable (ProxyFailureReason) -> Void) {
        self.close = close
    }

    private func perform<T: Sendable>(
        register: (inout State, Waiter<T>) -> Result<T, any Error>?,
        start: @Sendable () -> Void
    ) async throws -> T {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                let immediate = state.withLock { state -> Result<T, any Error>? in
                    if let failure = state.failure { return .failure(failure) }
                    return register(&state, waiter)
                }
                if let immediate {
                    waiter.resume(with: immediate)
                } else {
                    start()
                }
            }
        } onCancel: {
            self.abort()
        }
    }

    func open(start: @Sendable () -> Void) async throws {
        return try await perform(register: { state, waiter in
            guard !state.ready, state.opening == nil else { return .failure(POSIXError(.EALREADY)) }
            state.opening = waiter
            return nil
        }, start: start)
    }

    func opened() {
        let waiter = state.withLock { state -> Waiter<Void>? in
            guard let opening = state.opening else { return nil }
            state.opening = nil
            state.ready = true
            return opening
        }
        waiter?.resume()
    }

    func read(start: @Sendable () -> Void) async throws -> Data? {
        try await perform(register: { state, waiter in
            guard state.ready else { return .failure(POSIXError(.ENOTCONN)) }
            guard state.reader == nil else { return .failure(POSIXError(.EBUSY)) }
            if let end = state.readEnd { return end }
            state.reader = waiter
            return nil
        }, start: start)
    }

    func received(_ data: Data?, complete: Bool, error: (any Error)?) {
        let pending = state.withLock { state -> (Waiter<Data?>, Result<Data?, any Error>)? in
            guard let reader = state.reader else { return nil }
            state.reader = nil
            if let error {
                state.readEnd = .failure(error)
            } else if complete {
                state.readEnd = .success(nil)
            }
            // The final receive can include bytes AND a FIN or error. Deliver
            // those bytes now and expose the stored terminal result on the next read.
            if let data, !data.isEmpty { return (reader, .success(data)) }
            return (reader, state.readEnd ?? .success(Data()))
        }
        if let (reader, result) = pending { reader.resume(with: result) }
    }

    func write(fin: Bool = false, start: @Sendable () -> Void) async throws {
        return try await perform(register: { state, waiter in
            guard state.ready else { return .failure(POSIXError(.ENOTCONN)) }
            guard state.writer == nil else { return .failure(POSIXError(.EBUSY)) }
            if state.writeFinished { return fin ? .success(()) : .failure(POSIXError(.EPIPE)) }
            state.writeFinished = fin
            state.writer = waiter
            return nil
        }, start: start)
    }

    func sent(_ error: (any Error)?) {
        let waiter = state.withLock { state in
            defer { state.writer = nil }
            return state.writer
        }
        if let error {
            waiter?.resume(throwing: error)
        } else {
            waiter?.resume()
        }
    }

    /// A queued stop must not turn a completed NE flow's clean FIN into a reset.
    func finishReading() -> Bool {
        state.withLock { state in
            guard state.failure == nil, !state.closedCleanly, state.writeFinished,
                  state.writer == nil, case .success(nil) = state.readEnd else { return false }
            state.closedCleanly = true
            return true
        }
    }

    func abort(
        _ reason: ProxyFailureReason = .flowClosedUnexpectedly,
        onlyWhileOpening: Bool = false, openingError: (any Error)? = nil
    ) {
        let pending = state.withLock { state -> State? in
            guard state.failure == nil, !state.closedCleanly,
                  !onlyWhileOpening || state.opening != nil else { return nil }
            let pending = state
            state = State(failure: reason)
            return pending
        }
        guard let pending else { return }
        close(reason)
        pending.opening?.resume(throwing: openingError ?? reason)
        pending.reader?.resume(throwing: reason)
        pending.writer?.resume(throwing: reason)
    }
}

final class NWConnectionByteStream: ByteStream {
    private let connection: NWConnection
    private let operations: StreamOperations

    init(connection: NWConnection) {
        self.connection = connection
        operations = StreamOperations { _ in connection.cancel() }
    }

    func connect(timeout: TimeInterval) async throws {
        let queue = DispatchQueue(label: "OpenProxy.upstream")
        try await operations.open {
            connection.stateUpdateHandler = { [weak operations] state in
                switch state {
                case .ready:
                    operations?.opened()
                case .failed, .cancelled:
                    // After ready, receive/send own errors (including final bytes).
                    operations?.abort(.proxyUnreachable, onlyWhileOpening: true)
                case .setup, .preparing, .waiting:
                    break // The original deadline applies across every retry.
                @unknown default:
                    operations?.abort(.proxyUnreachable, onlyWhileOpening: true)
                }
            }
            queue.asyncAfter(deadline: .now() + timeout) { [weak operations] in
                operations?.abort(.proxyHandshakeTimeout, onlyWhileOpening: true)
            }
            connection.start(queue: queue)
        }
    }

    func read() async throws -> Data? {
        while true {
            let chunk = try await operations.read {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) {
                    [weak operations] data, _, complete, error in
                    operations?.received(data, complete: complete, error: error)
                }
            }
            // An empty non-final receive is not a FIN.
            if chunk?.isEmpty != true { return chunk }
        }
    }

    func write(_ data: Data) async throws {
        try await send(data)
    }

    func finishWriting() async throws {
        try await send(nil)
    }

    private func send(_ data: Data?) async throws {
        try await operations.write(fin: data == nil) {
            connection.send(
                content: data, contentContext: data == nil ? .finalMessage : .defaultMessage,
                isComplete: true, completion: .contentProcessed { [weak operations] error in
                    operations?.sent(error)
                }
            )
        }
    }

    func abort() {
        operations.abort()
    }
}

struct NWConnectionUpstreamDialer: UpstreamDialer {
    func dial(_ parameters: DialParameters) async throws -> any ByteStream {
        var host = parameters.host.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.hasPrefix("["), host.hasSuffix("]"), host.contains(":") {
            host = String(host.dropFirst().dropLast())
        }
        guard !host.isEmpty, !host.utf8.contains(0), parameters.port != 0,
              let port = NWEndpoint.Port(rawValue: parameters.port) else {
            throw ProxyFailureReason.proxyUnreachable
        }
        guard parameters.timeoutSeconds.isFinite, parameters.timeoutSeconds > 0 else {
            throw ProxyFailureReason.proxyHandshakeTimeout
        }
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        let options = NWParameters(tls: nil, tcp: tcp)
        options.preferNoProxies = true
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: options)
        let stream = NWConnectionByteStream(connection: connection)
        try await stream.connect(timeout: parameters.timeoutSeconds)
        return stream
    }
}
