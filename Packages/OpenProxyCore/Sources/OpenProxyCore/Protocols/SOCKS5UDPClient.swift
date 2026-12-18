import Darwin
import Foundation

public struct SOCKS5UDPDatagram: Sendable, Equatable {
    public let target: DialTarget
    public let payload: Data

    public init(target: DialTarget, payload: Data) {
        self.target = target
        self.payload = payload
    }
}

public enum SOCKS5UDPCodec {
    public static func encode(_ datagram: SOCKS5UDPDatagram) throws -> Data {
        let target = datagram.target
        guard target.port != 0 else { throw ProxyFailureReason.missingDialTarget }
        var packet = Data([0, 0, 0]) // RSV, FRAG
        switch target {
        case .ip(let host, _):
            guard let address = ProxyIPLiteral(host) else { throw ProxyFailureReason.missingDialTarget }
            packet.append(address.bytes.count == 4 ? 1 : 4)
            packet.append(address.bytes)
        case .host(let host, _):
            guard validDomain(host) else { throw ProxyFailureReason.missingDialTarget }
            packet.append(contentsOf: [3, UInt8(host.utf8.count)])
            packet.append(contentsOf: host.utf8)
        }
        packet.append(contentsOf: [UInt8(target.port >> 8), UInt8(truncatingIfNeeded: target.port)])
        packet.append(datagram.payload)
        return packet
    }

    public static func decode(_ packet: Data) throws -> SOCKS5UDPDatagram {
        // RFC 1928 §7: no fragment reassembly, including fragments with the final bit set.
        guard packet.starts(with: [0, 0, 0]) else { throw ProxyFailureReason.proxyProtocolError }
        var bytes = packet.dropFirst(3)
        guard let target = try takeTarget(from: &bytes) else { throw ProxyFailureReason.proxyProtocolError }
        return SOCKS5UDPDatagram(target: target, payload: Data(bytes))
    }

    private static func validDomain(_ host: String) -> Bool {
        (1...255).contains(host.utf8.count) && !host.utf8.contains { $0 <= 32 || $0 == 127 }
    }

    // UDP headers and ASSOCIATE replies share ATYP, address and port. Leave incomplete
    // input untouched so the TCP reader can append another chunk and resume parsing.
    fileprivate static func takeTarget(from bytes: inout Data) throws -> DialTarget? {
        var rest = bytes
        guard let type = rest.popFirst() else { return nil }
        let length: Int
        switch type {
        case 1: length = 4
        case 4: length = 16
        case 3:
            guard let size = rest.popFirst() else { return nil }
            guard size != 0 else { throw ProxyFailureReason.proxyProtocolError }
            length = Int(size)
        default:
            throw ProxyFailureReason.proxyProtocolError
        }
        guard rest.count >= length + 2 else { return nil }
        let address = rest.prefix(length)
        rest = rest.dropFirst(length)
        let high = rest.removeFirst()
        let low = rest.removeFirst()
        let port = UInt16(high) << 8 | UInt16(low)
        guard port != 0 else { throw ProxyFailureReason.proxyProtocolError }

        let target: DialTarget
        if type == 3 {
            guard let host = String(data: address, encoding: .utf8), validDomain(host) else {
                throw ProxyFailureReason.proxyProtocolError
            }
            target = .host(host, port)
        } else {
            let family = type == 1 ? AF_INET : AF_INET6
            let host = address.withUnsafeBytes { raw in
                withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(INET6_ADDRSTRLEN)) { buffer in
                    inet_ntop(family, raw.baseAddress, buffer.baseAddress, socklen_t(buffer.count))
                        .map { String(cString: $0) }
                }
            }
            guard let host else { throw ProxyFailureReason.proxyProtocolError }
            target = .ip(host, port)
        }
        bytes = rest
        return target
    }
}

public struct SOCKS5UDPAssociation: Sendable {
    /// Keep this TCP stream open for the lifetime of the UDP relay.
    public let controlStream: any ByteStream
    public let relayHost: String
    public let relayPort: UInt16
}

public enum SOCKS5UDPClient {
    public static func associate(
        stream: any ByteStream,
        proxyHost: String,
        credentials: ProxyCredentials?
    ) async throws -> SOCKS5UDPAssociation {
        do {
            return try await withTaskCancellationHandler {
                var reader = Reader(stream: stream)
                try await reader.negotiate(credentials)

                // The local UDP endpoint is unknown until the relay address is available.
                try Task.checkCancellation()
                try await stream.write(Data([5, 3, 0, 1, 0, 0, 0, 0, 0, 0]))
                let reply = try await reader.take(3)
                guard reply[0] == 5, reply[2] == 0 else { throw ProxyFailureReason.proxyProtocolError }
                guard reply[1] == 0 else { throw ProxyFailureReason.udpAssociateFailed }
                let relay = try await reader.readRelay()
                try Task.checkCancellation()
                let host = relay.hostString
                let control = HandshakeResult(stream: stream, leftoverBytes: Data(reader.pending))
                return SOCKS5UDPAssociation(
                    controlStream: control.makeBufferedStream(),
                    relayHost: host == "0.0.0.0" || host == "::" ? proxyHost : host,
                    relayPort: relay.port
                )
            } onCancel: {
                stream.abort()
            }
        } catch {
            stream.abort()
            try Task.checkCancellation()
            throw error
        }
    }

    private struct Reader {
        let stream: any ByteStream
        var pending = Data()

        mutating func readMore() async throws {
            try Task.checkCancellation()
            guard let chunk = try await stream.read() else { throw ProxyFailureReason.proxyProtocolError }
            pending.append(chunk)
        }

        mutating func take(_ count: Int) async throws -> [UInt8] {
            while pending.count < count { try await readMore() }
            defer { pending.removeFirst(count) }
            return Array(pending.prefix(count))
        }

        mutating func readRelay() async throws -> DialTarget {
            while true {
                if let relay = try SOCKS5UDPCodec.takeTarget(from: &pending) { return relay }
                try await readMore()
            }
        }

        mutating func negotiate(_ credentials: ProxyCredentials?) async throws {
            try Task.checkCancellation()
            try await stream.write(credentials == nil ? Data([5, 1, 0]) : Data([5, 2, 0, 2]))
            let method = try await take(2)
            guard method[0] == 5 else { throw ProxyFailureReason.proxyProtocolError }
            switch method[1] {
            case 0: return
            case 2:
                guard let credentials else { throw ProxyFailureReason.missingCredentials }
                let user = credentials.username.utf8
                let password = credentials.password.utf8
                guard (1...255).contains(user.count), (1...255).contains(password.count) else {
                    throw ProxyFailureReason.proxyAuthFailed
                }
                var request = Data([1, UInt8(user.count)])
                request.append(contentsOf: user)
                request.append(UInt8(password.count))
                request.append(contentsOf: password)
                try Task.checkCancellation()
                try await stream.write(request)
                let response = try await take(2)
                guard response[0] == 1 else { throw ProxyFailureReason.proxyProtocolError }
                guard response[1] == 0 else { throw ProxyFailureReason.proxyAuthFailed }
            case 0xff: throw ProxyFailureReason.proxyAuthFailed
            default: throw ProxyFailureReason.proxyProtocolError
            }
        }
    }
}
