import Foundation
import NetworkExtension
import OpenProxyCore

final class NEFlowByteStream: ByteStream {
    // NEAppProxyTCPFlow.h guarantees thread safety, but the Objective-C class
    // does not declare Sendable. Keep that exception local to the immutable handle.
    private struct Handle: @unchecked Sendable {
        let flow: NEAppProxyTCPFlow
    }

    private let handle: Handle
    private let operations: StreamOperations

    init(flow: NEAppProxyTCPFlow) {
        let handle = Handle(flow: flow)
        self.handle = handle
        operations = StreamOperations { reason in
            let error = POSIXError(POSIXErrorCode(rawValue: reason.posixErrorCode) ?? .ECONNRESET)
            handle.flow.closeReadWithError(error)
            handle.flow.closeWriteWithError(error)
        }
    }

    /// SNI inspection opens early. Other flows open only after CONNECT succeeds.
    func open() async throws {
        try await operations.open {
            handle.flow.open(withLocalFlowEndpoint: nil) { [weak operations] error in
                if let error {
                    // Preserve the NE error code when the client abandons a racing connection.
                    operations?.abort(.flowClosedUnexpectedly, onlyWhileOpening: true, openingError: error)
                } else {
                    operations?.opened()
                }
            }
        }
    }

    func read() async throws -> Data? {
        try await operations.read {
            handle.flow.readData { [weak operations] data, error in
                operations?.received(data, complete: data?.isEmpty != false, error: error)
            }
        }
    }

    func write(_ data: Data) async throws {
        try await operations.write {
            handle.flow.write(data) { [weak operations] error in
                operations?.sent(error)
            }
        }
    }

    func finishWriting() async throws {
        try await operations.write(fin: true) {
            handle.flow.closeWriteWithError(nil)
            operations.sent(nil)
        }
    }

    /// Both relay directions have now observed clean EOF and sent their FIN.
    func finishReading() {
        if operations.finishReading() { handle.flow.closeReadWithError(nil) }
    }

    func abort() {
        operations.abort()
    }

    func abort(_ reason: ProxyFailureReason) {
        operations.abort(reason)
    }
}

/// NE has no "cancel this read but keep the flow" operation. On timeout the
/// outstanding read becomes the first read after the buffered prefix. There is
/// never a second NE read in flight, even when data arrives during the dial.
actor FirstPacketStream: ByteStream {
    private let source: any ByteStream
    private var pending: Task<Data?, any Error>?
    private var waiting: CheckedContinuation<Bool, Never>?
    private var tail = Data()
    private var eof = false

    init(_ source: any ByteStream) { self.source = source }

    func inspect() async throws -> (hostname: String?, source: String, replay: any ByteStream) {
        let deadline = ContinuousClock.now + .seconds(2)
        let limit = 4 * 1024
        var prefix = Data()
        var hostname: String?
        let timeout = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            wake(ready: false)
        }
        defer { timeout.cancel() }

        inspect: while prefix.count < limit && ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let ready = await withCheckedContinuation { waiter in
                waiting = waiter
                pending = Task {
                    defer { wake(ready: true) }
                    return try await source.read()
                }
            }
            guard ready, ContinuousClock.now < deadline, let read = pending else { break }
            pending = nil
            guard let chunk = try await read.value else {
                eof = true
                break
            }
            // readData has no maximumLength. Never inspect the excess bytes.
            let count = min(chunk.count, limit - prefix.count)
            prefix.append(chunk.prefix(count))
            if chunk.count > count { tail = Data(chunk.dropFirst(count)) }
            switch TLSSNIExtractor.extractHostname(from: prefix) {
            case .found(let name):
                hostname = name
                break inspect
            case .notApplicable: break inspect
            case .needMoreBytes: continue
            }
        }
        try Task.checkCancellation()
        let origin = hostname == nil ? "ip" : (prefix.first == 0x16 ? "sni" : "httpHost")
        return (hostname, origin, BufferedByteStream(underlying: self, initialBuffer: prefix))
    }

    private func wake(ready: Bool) {
        waiting?.resume(returning: ready)
        waiting = nil
    }

    func read() async throws -> Data? {
        if !tail.isEmpty {
            defer { tail = Data() }
            return tail
        }
        if let pending {
            self.pending = nil
            return try await pending.value
        }
        if eof { return nil }
        return try await source.read()
    }

    func write(_ data: Data) async throws { try await source.write(data) }
    func finishWriting() async throws { try await source.finishWriting() }
    nonisolated func abort() { source.abort() }
}
