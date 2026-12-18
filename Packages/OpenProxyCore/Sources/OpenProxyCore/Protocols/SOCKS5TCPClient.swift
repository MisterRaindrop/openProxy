import Darwin
import Foundation

public enum SOCKS5TCPClient {
    public static func handshake(
        stream: any ByteStream,
        target: DialTarget,
        credentials: ProxyCredentials?
    ) async throws -> HandshakeResult {
        let request = try connectRequest(for: target)
        return try await withTaskCancellationHandler {
            var reader = Reader(stream: stream)
            try Task.checkCancellation()
            try await stream.write(credentials == nil ? Data([5, 1, 0]) : Data([5, 2, 0, 2]))
            let method = try await reader.take(2)
            guard method[0] == 5 else { throw ProxyFailureReason.proxyProtocolError }
            switch method[1] {
            case 0:
                break
            case 2:
                guard let credentials else { throw ProxyFailureReason.missingCredentials }
                try Task.checkCancellation()
                try await stream.write(try authenticationRequest(credentials))
                let response = try await reader.take(2)
                guard response[0] == 1 else { throw ProxyFailureReason.proxyProtocolError }
                guard response[1] == 0 else { throw ProxyFailureReason.proxyAuthFailed }
            case 0xff:
                throw ProxyFailureReason.proxyAuthFailed
            default:
                throw ProxyFailureReason.proxyProtocolError
            }

            try Task.checkCancellation()
            try await stream.write(request)
            let reply = try await reader.take(4)
            guard reply[0] == 5, reply[2] == 0 else { throw ProxyFailureReason.proxyProtocolError }
            try checkReply(reply[1])

            // BND.ADDR is independent of the target's ATYP. Consume exactly it and BND.PORT.
            let length: Int
            switch reply[3] {
            case 1: length = 4
            case 4: length = 16
            case 3:
                length = Int(try await reader.take(1)[0])
                guard length > 0 else { throw ProxyFailureReason.proxyProtocolError }
            default:
                throw ProxyFailureReason.proxyProtocolError
            }
            _ = try await reader.take(length + 2)
            return HandshakeResult(stream: stream, leftoverBytes: Data(reader.pending))
        } onCancel: {
            stream.abort()
        }
    }

    private static func checkReply(_ code: UInt8) throws {
        switch code {
        case 0x00: return
        case 0x01: throw ProxyFailureReason.proxyProtocolError // General SOCKS server failure
        case 0x02...0x05: throw ProxyFailureReason.upstreamRejectedTarget // Policy, network, host, refusal
        case 0x06: throw ProxyFailureReason.proxyHandshakeTimeout // TTL expired
        case 0x07, 0x08: throw ProxyFailureReason.proxyProtocolError // Unsupported command/address
        default: throw ProxyFailureReason.proxyProtocolError
        }
    }

    private static func authenticationRequest(_ credentials: ProxyCredentials) throws -> Data {
        let user = credentials.username.utf8
        let password = credentials.password.utf8
        guard (1...255).contains(user.count), (1...255).contains(password.count) else {
            throw ProxyFailureReason.proxyAuthFailed
        }
        var data = Data([1, UInt8(user.count)])
        data.append(contentsOf: user)
        data.append(UInt8(password.count))
        data.append(contentsOf: password)
        return data
    }

    private static func connectRequest(for target: DialTarget) throws -> Data {
        guard target.port != 0 else { throw ProxyFailureReason.missingDialTarget }
        var request = Data([5, 1, 0])
        switch target {
        case .host(let host, _):
            guard (1...255).contains(host.utf8.count), !host.utf8.contains(where: { $0 <= 32 || $0 == 127 }) else {
                throw ProxyFailureReason.missingDialTarget
            }
            request.append(contentsOf: [3, UInt8(host.utf8.count)])
            request.append(contentsOf: host.utf8)
        case .ip(let host, _):
            guard let address = ProxyIPLiteral(host) else { throw ProxyFailureReason.missingDialTarget }
            request.append(address.bytes.count == 4 ? 1 : 4)
            request.append(address.bytes)
        }
        request.append(contentsOf: [UInt8(target.port >> 8), UInt8(truncatingIfNeeded: target.port)])
        return request
    }

    private struct Reader {
        let stream: any ByteStream
        var pending = Data()

        mutating func take(_ count: Int) async throws -> [UInt8] {
            while pending.count < count {
                try Task.checkCancellation()
                guard let chunk = try await stream.read() else { throw ProxyFailureReason.proxyProtocolError }
                pending.append(chunk)
            }
            defer { pending.removeFirst(count) }
            return Array(pending.prefix(count))
        }
    }
}

/// Numeric parsing only. Hostnames must remain unresolved until they reach the proxy.
struct ProxyIPLiteral {
    let bytes: Data

    var isLoopback: Bool {
        if bytes.count == 4 { return bytes.first == 127 }
        // ::1 and IPv4-mapped 127.0.0.0/8, including fully expanded literals.
        return (bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1)
            || (bytes.prefix(10).allSatisfy { $0 == 0 } && bytes[10...12].elementsEqual([255, 255, 127]))
    }

    init?(_ host: String) {
        guard !host.utf8.contains(0) else { return nil }
        var v4 = in_addr()
        var v6 = in6_addr()
        let unbracketed = host.hasPrefix("[") && host.hasSuffix("]")
            ? String(host.dropFirst().dropLast()) : host
        if inet_pton(AF_INET, host, &v4) == 1 {
            bytes = withUnsafeBytes(of: v4) { Data($0) }
        } else if inet_pton(AF_INET6, unbracketed, &v6) == 1 {
            bytes = withUnsafeBytes(of: v6) { Data($0) }
        } else {
            return nil
        }
    }
}
