import Foundation

public enum HTTPConnectClient {
    private static let headerLimit = 16 * 1024

    public static func handshake(
        stream: any ByteStream,
        target: DialTarget,
        credentials: ProxyCredentials?
    ) async throws -> HandshakeResult {
        let authority = try authority(for: target)
        var request = "CONNECT \(authority) HTTP/1.1\r\nHost: \(authority)\r\n"
        if let credentials {
            guard !credentials.username.contains(":") else { throw ProxyFailureReason.proxyAuthFailed }
            let token = Data("\(credentials.username):\(credentials.password)".utf8).base64EncodedString()
            request += "Proxy-Authorization: Basic \(token)\r\n"
        }
        request += "\r\n"

        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await stream.write(Data(request.utf8))
            return try await readResponse(from: stream)
        } onCancel: {
            stream.abort()
        }
    }

    private static func authority(for target: DialTarget) throws -> String {
        let host = target.hostString
        guard target.port != 0, !host.isEmpty else { throw ProxyFailureReason.missingDialTarget }
        if ProxyIPLiteral(host) == nil {
            // Never interpolate whitespace, delimiters or control bytes into the request line.
            guard case .host = target, host.utf8.allSatisfy({
                switch $0 {
                case 48...57, 65...90, 97...122, 45, 46, 95: true
                default: false
                }
            }) else { throw ProxyFailureReason.missingDialTarget }
        }
        return target.displayString
    }

    private static func readResponse(from stream: any ByteStream) async throws -> HandshakeResult {
        // Consume each byte once, even when the delimiter straddles several reads.
        // The header budget includes interim responses, never tunneled bytes.
        var header = [UInt8]()
        var remaining = headerLimit
        while true {
            try Task.checkCancellation()
            guard let chunk = try await stream.read() else { throw ProxyFailureReason.proxyProtocolError }
            for (index, byte) in chunk.enumerated() {
                header.append(byte)
                remaining -= 1
                if byte == 10, header.suffix(4).elementsEqual([13, 10, 13, 10]) {
                    let status = try statusCode(header)
                    switch status {
                    case 101:
                        throw ProxyFailureReason.proxyProtocolError
                    case 100...199:
                        header.removeAll(keepingCapacity: true)
                    case 200...299:
                        return HandshakeResult(stream: stream, leftoverBytes: Data(chunk.dropFirst(index + 1)))
                    case 407:
                        throw ProxyFailureReason.proxyAuthFailed
                    default:
                        throw ProxyFailureReason.upstreamRejectedTarget
                    }
                }
                guard remaining > 0 else { throw ProxyFailureReason.proxyProtocolError }
            }
        }
    }

    private static func statusCode(_ header: [UInt8]) throws -> Int {
        guard let end = header.firstIndex(of: 13), end >= 12, header[end + 1] == 10,
              header.starts(with: "HTTP/1.1 ".utf8) || header.starts(with: "HTTP/1.0 ".utf8),
              header[9..<12].allSatisfy({ (48...57).contains($0) }),
              end == 12 || header[12] == 32,
              let code = Int(String(decoding: header[9..<12], as: UTF8.self)),
              (100...599).contains(code) else {
            throw ProxyFailureReason.proxyProtocolError
        }
        return code
    }
}
