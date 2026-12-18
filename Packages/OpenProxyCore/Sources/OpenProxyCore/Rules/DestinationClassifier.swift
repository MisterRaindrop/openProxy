import Darwin
import Foundation

public enum DestinationClassifier {
    public static func normalizeIP(_ raw: String) -> String {
        parseIP(raw)?.ip ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func classify(
        remoteIP: String?,
        remoteHostname: String?,
        port: UInt16,
        transport: TransportProtocol
    ) -> DestinationContext {
        let name = remoteHostname?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // NE may supply an IP literal in the hostname field. It cannot resolve a Fake-IP.
        let literal = parseIP(name)
        let address = remoteIP.flatMap(parseIP) ?? literal
        let hostname = name.isEmpty || literal != nil ? nil : name
        let scope = address?.scope ?? (dnsKey(name) == "localhost" ? .loopback : .publicInternet)
        return DestinationContext(
            transport: transport, remoteIP: address?.ip, remoteHostname: hostname,
            port: port, scope: scope
        )
    }

    static func dnsKey(_ name: String) -> String {
        let lower = name.lowercased()
        return lower.hasSuffix(".") ? String(lower.dropLast()) : lower
    }

    /// Literal parsing only. Never consult DNS or resolve an interface name.
    static func parseIP(_ raw: String) -> (ip: String, scope: DestinationScope)? {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !host.utf8.contains(0) else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }

        if !host.contains(":") {
            var bytes = [UInt8](repeating: 0, count: 4)
            guard inet_pton(AF_INET, host, &bytes) == 1 else { return nil }
            return ipv4(bytes)
        }

        if let scope = host.firstIndex(of: "%") {
            host = String(host[..<scope])
        }
        var bytes = [UInt8](repeating: 0, count: 16)
        guard inet_pton(AF_INET6, host, &bytes) == 1 else { return nil }
        if bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff {
            return ipv4(Array(bytes.suffix(4)))
        }

        let scope: DestinationScope
        if bytes[15] == 1 && bytes.prefix(15).allSatisfy({ $0 == 0 }) {
            scope = .loopback
        } else if bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80 {
            scope = .linkLocal
        } else if bytes.starts(with: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0]) {
            scope = .tailscaleCGNAT
        } else if bytes[0] & 0xfe == 0xfc {
            scope = .privateLAN
        } else if bytes[0] == 0xff {
            scope = .multicastOrBroadcast
        } else {
            scope = .publicInternet
        }

        return withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(INET6_ADDRSTRLEN)) { buffer in
            guard let text = inet_ntop(AF_INET6, bytes, buffer.baseAddress, socklen_t(buffer.count)) else {
                return nil
            }
            return (String(cString: text), scope)
        }
    }

    private static func ipv4(_ bytes: [UInt8]) -> (ip: String, scope: DestinationScope) {
        let scope: DestinationScope
        switch (bytes[0], bytes[1], bytes[2], bytes[3]) {
        case (127, _, _, _): scope = .loopback
        case (169, 254, _, _): scope = .linkLocal
        case (10, _, _, _), (172, 16...31, _, _), (192, 168, _, _): scope = .privateLAN
        case (100, 64...127, _, _): scope = .tailscaleCGNAT
        case (224...239, _, _, _), (255, 255, 255, 255): scope = .multicastOrBroadcast
        case (198, 18...19, _, _): scope = .fakeIP
        default: scope = .publicInternet
        }
        return ("\(bytes[0]).\(bytes[1]).\(bytes[2]).\(bytes[3])", scope)
    }
}
