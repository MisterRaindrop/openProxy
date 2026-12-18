import Foundation

public struct RelayStats: Sendable, Equatable {
    public let bytesUp: UInt64
    public let bytesDown: UInt64

    public init(bytesUp: UInt64, bytesDown: UInt64) {
        self.bytesUp = bytesUp
        self.bytesDown = bytesDown
    }
}

public enum TCPRelayEngine {
    public static func relay(
        local: any ByteStream,
        upstream: any ByteStream,
        onStats: (@Sendable (RelayStats) -> Void)? = nil
    ) async throws -> RelayStats {
        let progress = onStats.map { Progress(notify: $0) }
        let abort: @Sendable () -> Void = {
            local.abort()
            upstream.abort()
        }

        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withThrowingTaskGroup(of: RelayStats.self) { group in
                group.addTask {
                    let bytes = try await pump(from: local, to: upstream, uploading: true, progress: progress)
                    return RelayStats(bytesUp: bytes, bytesDown: 0)
                }
                group.addTask {
                    let bytes = try await pump(from: upstream, to: local, uploading: false, progress: progress)
                    return RelayStats(bytesUp: 0, bytesDown: bytes)
                }

                var up: UInt64 = 0
                var down: UInt64 = 0
                do {
                    for try await stats in group {
                        up += stats.bytesUp
                        down += stats.bytesDown
                    }
                } catch {
                    // Abort BEFORE leaving the group. Cancelling a task alone cannot wake a pending I/O.
                    abort()
                    group.cancelAll()
                    try Task.checkCancellation()
                    throw error
                }
                try Task.checkCancellation()
                return RelayStats(bytesUp: up, bytesDown: down)
            }
        } onCancel: {
            abort()
        }
    }

    private static func pump(
        from source: any ByteStream,
        to destination: any ByteStream,
        uploading: Bool,
        progress: Progress?
    ) async throws -> UInt64 {
        var total: UInt64 = 0
        while true {
            try Task.checkCancellation()
            guard let chunk = try await source.read() else {
                try Task.checkCancellation()
                try await destination.finishWriting()
                return total
            }
            guard !chunk.isEmpty else { continue }
            try Task.checkCancellation()
            try await destination.write(chunk)
            total += UInt64(chunk.count)
            await progress?.record(UInt64(chunk.count), uploading: uploading)
        }
    }

    // Serialize notifications so the two pumps cannot publish out-of-order snapshots.
    private actor Progress {
        private var up: UInt64 = 0
        private var down: UInt64 = 0
        private let notify: @Sendable (RelayStats) -> Void

        init(notify: @escaping @Sendable (RelayStats) -> Void) {
            self.notify = notify
        }

        func record(_ bytes: UInt64, uploading: Bool) {
            if uploading { up += bytes } else { down += bytes }
            notify(RelayStats(bytesUp: up, bytesDown: down))
        }
    }
}
