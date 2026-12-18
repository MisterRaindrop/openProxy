import Foundation

public struct IPCEnvelope: Codable, Sendable, Equatable {
    public static let currentProtocolVersion = 1

    public let protocolVersion: Int
    public let sessionID: UUID?
    public let revision: UInt64
    public let requestID: UUID
    public let payload: IPCRequest

    public init(
        protocolVersion: Int = IPCEnvelope.currentProtocolVersion,
        sessionID: UUID? = nil,
        revision: UInt64 = 0,
        requestID: UUID = UUID(),
        payload: IPCRequest
    ) {
        self.protocolVersion = protocolVersion
        self.sessionID = sessionID
        self.revision = revision
        self.requestID = requestID
        self.payload = payload
    }
}

public struct CredentialUpdatePayload: Codable, Sendable, Equatable {
    public let proxyID: ProxyID
    public let username: String
    public let password: String

    public init(proxyID: ProxyID, username: String, password: String) {
        self.proxyID = proxyID
        self.username = username
        self.password = password
    }
}

public enum IPCRequest: Codable, Sendable, Equatable {
    /// Sent by App upon `.connected` transition to reconcile `sessionID`, `revision`, and credentials.
    case hello(desiredRevision: UInt64, credentialEpoch: UInt64)
    /// Atomic config + optional credential update bound to the same revision.
    case applyConfig(config: RoutingConfig, credentials: [CredentialUpdatePayload], credentialEpoch: UInt64)
    /// Cursor-based bounded fetch of active flows (from FlowRegistry) + recent events (from RingBuffer).
    case fetchConnections(sinceCursor: UInt64, maxEvents: Int)
    /// Cumulative per-proxy and per-app counters for the current provider session.
    case fetchTrafficUsage
    /// Synchronizes billing-period totals and quota bypasses from the app.
    case syncTrafficBaselines([ProxyTrafficBaseline])
    /// Executes TCP proxy connectivity probe from inside the Extension's outbound context.
    case probeProxy(endpoint: ProxyEndpoint, credentials: CredentialUpdatePayload?, testHost: String, testPort: UInt16)
    /// Clears historical ring buffer events (does not disturb active flows).
    case clearHistory
}

public struct ProviderHealthInfo: Codable, Sendable, Equatable {
    public let sessionID: UUID
    public let appliedRevision: UInt64
    public let credentialEpoch: UInt64
    public let missingCredentialProxyIDs: [ProxyID]
    public let activeFlowCount: Int
    public let totalBypassedCount: UInt64

    public init(
        sessionID: UUID,
        appliedRevision: UInt64,
        credentialEpoch: UInt64,
        missingCredentialProxyIDs: [ProxyID] = [],
        activeFlowCount: Int = 0,
        totalBypassedCount: UInt64 = 0
    ) {
        self.sessionID = sessionID
        self.appliedRevision = appliedRevision
        self.credentialEpoch = credentialEpoch
        self.missingCredentialProxyIDs = missingCredentialProxyIDs
        self.activeFlowCount = activeFlowCount
        self.totalBypassedCount = totalBypassedCount
    }
}

public struct ApplyResult: Codable, Sendable, Equatable {
    public let accepted: Bool
    public let sessionID: UUID
    public let appliedRevision: UInt64
    public let reason: String?

    public init(accepted: Bool, sessionID: UUID, appliedRevision: UInt64, reason: String? = nil) {
        self.accepted = accepted
        self.sessionID = sessionID
        self.appliedRevision = appliedRevision
        self.reason = reason
    }
}

public struct ActiveFlowInfo: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let startedAt: Date
    public let appName: String
    public let processPath: String?
    public let transport: TransportProtocol
    public let destination: String
    public let outletLabel: String
    public let bytesUp: UInt64
    public let bytesDown: UInt64

    public init(
        id: UUID = UUID(),
        startedAt: Date = Date(),
        appName: String,
        processPath: String?,
        transport: TransportProtocol,
        destination: String,
        outletLabel: String,
        bytesUp: UInt64 = 0,
        bytesDown: UInt64 = 0
    ) {
        self.id = id
        self.startedAt = startedAt
        self.appName = appName
        self.processPath = processPath
        self.transport = transport
        self.destination = destination
        self.outletLabel = outletLabel
        self.bytesUp = bytesUp
        self.bytesDown = bytesDown
    }
}

public enum ConnectionAction: String, Codable, Sendable, Equatable {
    case proxied
    case systemDefault
    case rejected
    case failed
}

public struct ConnectionEvent: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let sequence: UInt64
    public let timestamp: Date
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
        id: UUID = UUID(),
        sequence: UInt64,
        timestamp: Date = Date(),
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
        self.id = id
        self.sequence = sequence
        self.timestamp = timestamp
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

public struct ConnectionSnapshot: Codable, Sendable, Equatable {
    public let sessionID: UUID
    public let activeFlows: [ActiveFlowInfo]
    public let events: [ConnectionEvent]
    public let nextCursor: UInt64
    public let droppedEventCount: UInt64

    public init(
        sessionID: UUID,
        activeFlows: [ActiveFlowInfo],
        events: [ConnectionEvent],
        nextCursor: UInt64,
        droppedEventCount: UInt64 = 0
    ) {
        self.sessionID = sessionID
        self.activeFlows = activeFlows
        self.events = events
        self.nextCursor = nextCursor
        self.droppedEventCount = droppedEventCount
    }
}

public struct AppTrafficRecord: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var displayName: String
    public var bundlePath: String?
    public var processPath: String?
    public var bytesUp: UInt64
    public var bytesDown: UInt64
    public var flowCount: UInt64
    public var lastSeenAt: Date

    public init(
        id: String,
        displayName: String,
        bundlePath: String? = nil,
        processPath: String? = nil,
        bytesUp: UInt64 = 0,
        bytesDown: UInt64 = 0,
        flowCount: UInt64 = 0,
        lastSeenAt: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.bundlePath = bundlePath
        self.processPath = processPath
        self.bytesUp = bytesUp
        self.bytesDown = bytesDown
        self.flowCount = flowCount
        self.lastSeenAt = lastSeenAt
    }

    public var totalBytes: UInt64 { bytesUp &+ bytesDown }
}

public struct ProxyTrafficBaseline: Codable, Sendable, Equatable, Hashable {
    public var proxyID: ProxyID
    public var periodKey: String
    public var bytesUp: UInt64
    public var bytesDown: UInt64
    public var flowCount: UInt64
    public var isQuotaBypassed: Bool
    public var sessionID: UUID?
    public var sessionWatermarkUp: UInt64
    public var sessionWatermarkDown: UInt64
    public var validUntil: Date?

    public init(
        proxyID: ProxyID,
        periodKey: String,
        bytesUp: UInt64 = 0,
        bytesDown: UInt64 = 0,
        flowCount: UInt64 = 0,
        isQuotaBypassed: Bool = false,
        sessionID: UUID? = nil,
        sessionWatermarkUp: UInt64 = 0,
        sessionWatermarkDown: UInt64 = 0,
        validUntil: Date? = nil
    ) {
        self.proxyID = proxyID
        self.periodKey = periodKey
        self.bytesUp = bytesUp
        self.bytesDown = bytesDown
        self.flowCount = flowCount
        self.isQuotaBypassed = isQuotaBypassed
        self.sessionID = sessionID
        self.sessionWatermarkUp = sessionWatermarkUp
        self.sessionWatermarkDown = sessionWatermarkDown
        self.validUntil = validUntil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        proxyID = try c.decode(ProxyID.self, forKey: .proxyID)
        periodKey = try c.decode(String.self, forKey: .periodKey)
        bytesUp = try c.decode(UInt64.self, forKey: .bytesUp)
        bytesDown = try c.decode(UInt64.self, forKey: .bytesDown)
        flowCount = try c.decode(UInt64.self, forKey: .flowCount)
        isQuotaBypassed = try c.decode(Bool.self, forKey: .isQuotaBypassed)
        sessionID = try c.decodeIfPresent(UUID.self, forKey: .sessionID)
        sessionWatermarkUp = try c.decodeIfPresent(UInt64.self, forKey: .sessionWatermarkUp) ?? 0
        sessionWatermarkDown = try c.decodeIfPresent(UInt64.self, forKey: .sessionWatermarkDown) ?? 0
        validUntil = try c.decodeIfPresent(Date.self, forKey: .validUntil)
    }
}

public struct ProxySessionTraffic: Codable, Sendable, Equatable {
    public var proxyID: ProxyID
    public var bytesUp: UInt64
    public var bytesDown: UInt64
    public var flowCount: UInt64
    public var apps: [AppTrafficRecord]
    public var isQuotaExceeded: Bool

    public init(
        proxyID: ProxyID,
        bytesUp: UInt64 = 0,
        bytesDown: UInt64 = 0,
        flowCount: UInt64 = 0,
        apps: [AppTrafficRecord] = [],
        isQuotaExceeded: Bool = false
    ) {
        self.proxyID = proxyID
        self.bytesUp = bytesUp
        self.bytesDown = bytesDown
        self.flowCount = flowCount
        self.apps = apps
        self.isQuotaExceeded = isQuotaExceeded
    }
}

public struct TrafficUsageSnapshot: Codable, Sendable, Equatable {
    public var sessionID: UUID
    public var proxies: [ProxySessionTraffic]
    public var capturedAt: Date

    public init(
        sessionID: UUID,
        proxies: [ProxySessionTraffic] = [],
        capturedAt: Date = Date()
    ) {
        self.sessionID = sessionID
        self.proxies = proxies
        self.capturedAt = capturedAt
    }
}

public enum ProbeExecutorSource: String, Codable, Sendable, Equatable {
    case appProcess
    case systemExtension
    case standaloneTool
}

public enum ProbeStageStatus: String, Codable, Sendable, Equatable {
    case passed
    case failed
    case skipped
}

public struct ProbeStageResult: Codable, Sendable, Equatable {
    public let name: String
    public let status: ProbeStageStatus
    public let latencyMs: Int?
    public let detail: String

    public init(name: String, status: ProbeStageStatus, latencyMs: Int? = nil, detail: String) {
        self.name = name
        self.status = status
        self.latencyMs = latencyMs
        self.detail = detail
    }
}

public struct ProbeReport: Codable, Sendable, Equatable {
    public let executor: ProbeExecutorSource
    public let proxyName: String
    public let tcpConnect: ProbeStageResult
    public let tcpTunnel: ProbeStageResult
    public let udpAssociate: ProbeStageResult
    public let udpEcho: ProbeStageResult
    public let timestamp: Date

    public init(
        executor: ProbeExecutorSource,
        proxyName: String,
        tcpConnect: ProbeStageResult,
        tcpTunnel: ProbeStageResult,
        udpAssociate: ProbeStageResult,
        udpEcho: ProbeStageResult,
        timestamp: Date = Date()
    ) {
        self.executor = executor
        self.proxyName = proxyName
        self.tcpConnect = tcpConnect
        self.tcpTunnel = tcpTunnel
        self.udpAssociate = udpAssociate
        self.udpEcho = udpEcho
        self.timestamp = timestamp
    }
}

public enum IPCResponse: Codable, Sendable, Equatable {
    case health(ProviderHealthInfo)
    case applyResult(ApplyResult)
    case connections(ConnectionSnapshot)
    case trafficUsage(TrafficUsageSnapshot)
    case probeReport(ProbeReport)
    case ack
    case error(String)
}
