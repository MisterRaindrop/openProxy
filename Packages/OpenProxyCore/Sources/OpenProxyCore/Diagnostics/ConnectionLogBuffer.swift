import Synchronization

public struct ConnectionEventDraft: Sendable {
    public let appName: String
    public let signingIdentifier: String?
    public let processPath: String?
    public let transport: TransportProtocol
    public let destination: String
    public let destinationSource: String
    public let action: ConnectionAction
    public let outletLabel: String
    public let reason: String
    public let failureReason: ProxyFailureReason?
    public let latencyMs: Int?

    public init(
        appName: String,
        signingIdentifier: String? = nil,
        processPath: String? = nil,
        transport: TransportProtocol,
        destination: String,
        destinationSource: String = "hostname",
        action: ConnectionAction,
        outletLabel: String,
        reason: String,
        failureReason: ProxyFailureReason? = nil,
        latencyMs: Int? = nil
    ) {
        self.appName = appName
        self.signingIdentifier = signingIdentifier
        self.processPath = processPath
        self.transport = transport
        self.destination = destination
        self.destinationSource = destinationSource
        self.action = action
        self.outletLabel = outletLabel
        self.reason = reason
        self.failureReason = failureReason
        self.latencyMs = latencyMs
    }
}

public final class ConnectionLogBuffer: Sendable {
    private struct State {
        var slots: [ConnectionEvent?]
        var sequence: UInt64 = 0
        var count = 0
        var droppedCount: UInt64 = 0

        init(capacity: Int) {
            slots = Array(repeating: nil, count: max(0, capacity))
        }
    }

    private let state: Mutex<State>

    public init(capacity: Int = 500) {
        state = Mutex(State(capacity: capacity))
    }

    @discardableResult
    public func append(_ draft: ConnectionEventDraft) -> ConnectionEvent {
        state.withLock { ring in
            ring.sequence += 1
            let event = ConnectionEvent(
                sequence: ring.sequence, appName: draft.appName,
                signingIdentifier: draft.signingIdentifier, processPath: draft.processPath,
                transport: draft.transport, destination: draft.destination,
                destinationSource: draft.destinationSource, action: draft.action,
                outletLabel: draft.outletLabel, reason: draft.reason,
                failureReason: draft.failureReason, latencyMs: draft.latencyMs
            )
            if ring.count == ring.slots.count {
                ring.droppedCount += 1
            } else {
                ring.count += 1
            }
            if !ring.slots.isEmpty {
                let index = Int((event.sequence - 1) % UInt64(ring.slots.count))
                ring.slots[index] = event
            }
            return event
        }
    }

    /// Cursor is exclusive. droppedCount counts evictions since the last clear, independent of paging.
    public func fetch(
        sinceCursor: UInt64, maxEvents: Int
    ) -> (events: [ConnectionEvent], nextCursor: UInt64, droppedCount: UInt64) {
        state.withLock { ring in
            let start = max(sinceCursor, ring.sequence - UInt64(ring.count))
            guard start < ring.sequence, maxEvents > 0 else {
                return ([], sinceCursor, ring.droppedCount)
            }
            // Only visit the requested page, even if the cursor predates the oldest slot.
            let length = min(maxEvents, Int(ring.sequence - start))
            var page: [ConnectionEvent] = []
            page.reserveCapacity(length)
            for offset in 0..<length {
                let index = Int((start + UInt64(offset)) % UInt64(ring.slots.count))
                if let event = ring.slots[index] { page.append(event) }
            }
            return (page, page.last?.sequence ?? sinceCursor, ring.droppedCount)
        }
    }

    public func clear() {
        state.withLock { ring in
            let sequence = ring.sequence
            ring = State(capacity: ring.slots.count)
            ring.sequence = sequence
        }
    }

    public static func redactedSummary(events: [ConnectionEvent]) -> String {
        // Only emit typed codes and numbers. Even free-form reasons may contain credentials.
        events.map { event in
            var line = "#\(event.sequence) \(event.transport.rawValue) \(event.action.rawValue)"
            if let failure = event.failureReason {
                line += " \(failure.rawValue)"
            } else if let bypass = BypassReason(rawValue: event.reason) {
                line += " \(bypass.rawValue)"
            }
            if let latency = event.latencyMs { line += " \(latency)ms" }
            return line
        }.joined(separator: "\n")
    }
}
