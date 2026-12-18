import Foundation
import Network
import NetworkExtension
import OpenProxyCore
import Synchronization

/// One SOCKS association per accepted UDP flow. Neither a pending NE callback
/// nor an idle UDP socket is required to complete before the registry can drain.
final class UDPFlowRelay: Sendable {
    // NEAppProxyUDPFlow.h guarantees thread safety for this Objective-C handle.
    private struct Handle: @unchecked Sendable {
        let flow: NEAppProxyUDPFlow
    }

    private struct State {
        var socket: NWConnection?
        var opening = false
        var waiter: CheckedContinuation<Void, any Error>?
        var result: Result<Void, any Error>?
        var lastActivity = ContinuousClock.now
        var up: UInt64 = 0
        var down: UInt64 = 0
    }

    private let handle: Handle
    private let registry: FlowRegistry
    private let id: UUID
    private let state = Mutex(State())
    private let socketQueue = DispatchQueue(label: "OpenProxy.udp")

    init(flow: NEAppProxyUDPFlow, registry: FlowRegistry, id: UUID) {
        handle = Handle(flow: flow)
        self.registry = registry
        self.id = id
    }

    func abort(_ reason: ProxyFailureReason) {
        finish(.failure(reason))
    }

    /// The sole completion gate for registry cancellation, control EOF, idle
    /// expiry and both pumps. A late callback cannot reopen or resume the flow.
    private func finish(_ result: Result<Void, any Error>) {
        let pending = state.withLock { state -> State? in
            guard state.result == nil else { return nil }
            let pending = state
            state = State(result: result)
            return pending
        }
        guard let pending else { return }
        pending.socket?.cancel()
        let error: POSIXError?
        switch result {
        case .success:
            error = nil
        case .failure(let failure):
            let reason = failure as? ProxyFailureReason ?? .udpAssociateFailed
            error = POSIXError(POSIXErrorCode(rawValue: reason.posixErrorCode) ?? .ECONNRESET)
        }
        handle.flow.closeReadWithError(error)
        handle.flow.closeWriteWithError(error)
        pending.waiter?.resume(with: result)
    }

    func run(endpoint: ProxyEndpoint, credentials: ProxyCredentials?) async throws {
        try Task.checkCancellation()
        guard endpoint.proto == .socks5 else { throw ProxyFailureReason.udpUnsupportedByHTTPProxy }
        guard !endpoint.requiresAuth || credentials != nil else { throw ProxyFailureReason.missingCredentials }
        let control = try await NWConnectionUpstreamDialer().dial(DialParameters(
            host: endpoint.host, port: endpoint.port, preferNoProxies: true,
            timeoutSeconds: registry.budget.handshakeTimeoutSeconds
        ))
        defer { control.abort() }
        let association = try await SOCKS5UDPClient.associate(
            stream: control, proxyHost: endpoint.host, credentials: credentials
        )
        try Task.checkCancellation()
        let relayHost = association.relayHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !relayHost.isEmpty, association.relayPort != 0,
              let port = NWEndpoint.Port(rawValue: association.relayPort) else {
            throw ProxyFailureReason.udpAssociateFailed
        }
        let parameters = NWParameters.udp
        parameters.preferNoProxies = true
        let socket = NWConnection(
            host: NWEndpoint.Host(DestinationClassifier.normalizeIP(relayHost)), port: port, using: parameters
        )

        try await withThrowingTaskGroup(of: Void.self) { group in
            defer {
                group.cancelAll()
                association.controlStream.abort()
            }
            group.addTask {
                // RFC 1928: closing the TCP control channel ends the association.
                do {
                    while try await association.controlStream.read() != nil {
                        try Task.checkCancellation()
                    }
                } catch { /* Read errors terminate the association as well. */ }
                if !Task.isCancelled { self.abort(.udpAssociateFailed) }
            }
            group.addTask {
                while !Task.isCancelled {
                    let deadline = self.state.withLock { $0.lastActivity + .seconds(120) }
                    if deadline <= .now {
                        self.finish(.success(()))
                        return
                    }
                    try await Task.sleep(until: deadline, clock: .continuous)
                }
            }
            try await withTaskCancellationHandler {
                try await forward(on: socket)
            } onCancel: {
                self.abort(.providerStopping)
            }
        }
    }

    private func forward(on socket: NWConnection) async throws {
        try await withCheckedThrowingContinuation { waiter in
            let ended = state.withLock { state -> Result<Void, any Error>? in
                if let result = state.result { return result }
                state.socket = socket
                state.waiter = waiter
                return nil
            }
            if let ended {
                socket.cancel()
                waiter.resume(with: ended)
                return
            }
            socket.stateUpdateHandler = { [weak self] status in
                guard let self else { return }
                switch status {
                case .ready:
                    open()
                case .failed, .cancelled:
                    abort(.udpAssociateFailed)
                default:
                    break
                }
            }
            socket.start(queue: socketQueue)
        }
    }

    private func open() {
        let firstReady = state.withLock {
            guard $0.result == nil, !$0.opening else { return false }
            $0.opening = true
            return true
        }
        guard firstReady else { return }
        handle.flow.open(withLocalFlowEndpoint: nil) { [weak self] error in
            guard let self, socket != nil else { return }
            if let error { return finish(.failure(error)) }
            do { try registry.handshakeFinished(id) }
            catch { return finish(.failure(error)) }
            state.withLock { $0.lastActivity = .now }
            readLocal()
            readRemote()
        }
    }

    private var socket: NWConnection? { state.withLock { $0.socket } }

    // Both pumps publish on socketQueue so cumulative stats cannot arrive
    // out of order. A quota trip can synchronously call back into finish().
    private func record(up: Int = 0, down: Int = 0) {
        let stats = state.withLock { state -> RelayStats? in
            guard state.result == nil else { return nil }
            state.lastActivity = .now
            state.up &+= UInt64(up)
            state.down &+= UInt64(down)
            return RelayStats(bytesUp: state.up, bytesDown: state.down)
        }
        if let stats { registry.update(id, stats: stats) }
    }

    private func readLocal() {
        guard socket != nil else { return }
        handle.flow.readDatagrams { [weak self] packets, error in
            guard let self else { return }
            if let error { return finish(.failure(error)) }
            guard let packets, !packets.isEmpty else { return finish(.success(())) }
            send(packets[...])
        }
    }

    /// Each datagram carries its own destination, even within one NE batch.
    /// Wait for contentProcessed before advancing or requesting another batch.
    private func send(_ packets: ArraySlice<(Data, Network.NWEndpoint)>) {
        guard let socket else { return }
        var rest = packets
        while let (payload, endpoint) = rest.popFirst() {
            guard let target = Self.target(for: endpoint),
                  let packet = try? SOCKS5UDPCodec.encode(.init(target: target, payload: payload)) else { continue }
            socket.send(content: packet, contentContext: .defaultMessage, isComplete: true,
                        completion: .contentProcessed { [weak self, rest] error in
                guard let self else { return }
                if let error {
                    if case .posix(.EMSGSIZE) = error { return send(rest) }
                    return abort(.udpAssociateFailed)
                }
                record(up: payload.count)
                send(rest)
            })
            return
        }
        readLocal()
    }

    private func readRemote() {
        socket?.receiveMessage { [weak self] data, _, _, error in
            guard let self, socket != nil else { return }
            if error != nil { return abort(.udpAssociateFailed) }
            // Invalid/fragmented packets are discarded individually.
            guard let data, let packet = try? SOCKS5UDPCodec.decode(data),
                  let sender = Self.endpoint(for: packet.target) else { return readRemote() }
            handle.flow.writeDatagrams([(packet.payload, sender)]) { [weak self] error in
                guard let self else { return }
                if let error {
                    if (error as? NEAppProxyFlowError)?.code == .datagramTooLarge { return readRemote() }
                    return finish(.failure(error))
                }
                let count = packet.payload.count
                socketQueue.async {
                    self.record(down: count)
                    self.readRemote()
                }
            }
        }
    }

    static func target(for endpoint: Network.NWEndpoint) -> DialTarget? {
        guard case .hostPort(let host, let port) = endpoint, port.rawValue != 0 else { return nil }
        switch host {
        case .ipv4(let ip): return .ip(ip.debugDescription, port.rawValue)
        case .ipv6(let ip): return .ip(DestinationClassifier.normalizeIP(ip.debugDescription), port.rawValue)
        case .name(let name, _): return .host(name, port.rawValue)
        @unknown default: return nil
        }
    }

    static func endpoint(for target: DialTarget) -> Network.NWEndpoint? {
        guard let port = NWEndpoint.Port(rawValue: target.port), target.port != 0 else { return nil }
        return .hostPort(host: NWEndpoint.Host(target.hostString), port: port)
    }
}
