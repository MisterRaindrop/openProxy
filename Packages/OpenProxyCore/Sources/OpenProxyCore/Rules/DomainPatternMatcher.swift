import Darwin
import Foundation

public enum DomainPatternMatcher {
    /// Bare names are exact. Both *.example.org and .example.org include the apex.
    public static func matches(pattern: String, hostname: String?, ip: String?) -> Bool {
        guard let pattern = Pattern(pattern) else { return false }
        return pattern.matches(Target(hostname: hostname, ip: ip))
    }

    /// Returns true if and only if `raw` parses as a valid domain, wildcard suffix, IP literal, or CIDR
    /// accepted at runtime (rejecting control characters, NUL bytes, bare `*`, and invalid prefixes).
    public static func isValidPattern(_ raw: String) -> Bool {
        guard !raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return false
        }
        return Pattern(raw) != nil
    }

    /// Returns true for valid catch-all network CIDRs (`0.0.0.0/0` or `::/0`) so UIs can warn users.
    public static func isBroadCIDR(_ raw: String) -> Bool {
        guard isValidPattern(raw), let parsed = Pattern(raw) else { return false }
        if case .network(_, let prefix) = parsed {
            return prefix == 0
        }
        return false
    }

    /// Parse once per destination, independently of the number of rules.
    struct Target {
        let hostname: String?
        let address: [UInt8]?

        init(hostname: String?, ip: String?) {
            let name = DestinationClassifier.dnsKey(hostname?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            let literal = addressBytes(name)
            self.hostname = literal == nil && isValidHostname(name) ? name : nil
            address = ip.flatMap(addressBytes) ?? literal
        }
    }

    /// Parsed at snapshot creation. Invalid patterns never cause a flow to be inspected.
    enum Pattern: Sendable {
        case domain(String, includeSubdomains: Bool)
        case network([UInt8], prefix: Int)

        init?(_ raw: String) {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let slash = value.firstIndex(of: "/") {
                let bits = value[value.index(after: slash)...]
                let base = String(value[..<slash])
                guard bits.utf8.allSatisfy({ (48...57).contains($0) }), var prefix = Int(bits),
                      let address = addressBytes(base) else { return nil }
                // DestinationClassifier also reduces IPv4-mapped IPv6 to IPv4.
                if address.count == 4 && base.contains(":") { prefix -= 96 }
                guard (0...address.count * 8).contains(prefix) else { return nil }
                self = .network(address, prefix: prefix)
                return
            }
            let key = DestinationClassifier.dnsKey(value)
            if let address = addressBytes(key) {
                self = .network(address, prefix: address.count * 8)
                return
            }
            let skip = key.hasPrefix("*.") ? 2 : (key.hasPrefix(".") ? 1 : 0)
            let name = String(key.dropFirst(skip))
            guard isValidHostname(name), skip == 0 || addressBytes(name) == nil else { return nil }
            self = .domain(name, includeSubdomains: skip > 0)
        }

        func matches(_ target: Target) -> Bool {
            switch self {
            case .domain(let name, let includeSubdomains):
                guard let host = target.hostname else { return false }
                return host == name || (includeSubdomains && host.hasSuffix("." + name))
            case .network(let network, let prefix):
                guard let address = target.address, address.count == network.count else { return false }
                let bytes = prefix / 8
                guard network.prefix(bytes).elementsEqual(address.prefix(bytes)) else { return false }
                let bits = prefix % 8
                return bits == 0 || (network[bytes] ^ address[bytes]) >> (8 - bits) == 0
            }
        }
    }

    static func isValidHostname(_ name: String) -> Bool {
        guard (1...253).contains(name.utf8.count) else { return false }
        return name.utf8.split(separator: 46, omittingEmptySubsequences: false).allSatisfy { label in
            (1...63).contains(label.count) && label.first != 45 && label.last != 45 &&
                label.allSatisfy { byte in
                    switch byte {
                    case 45, 48...57, 65...90, 97...122: true
                    default: false
                    }
                }
        }
    }

    private static func addressBytes(_ raw: String) -> [UInt8]? {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !host.utf8.contains(0) else { return nil }
        if host.hasPrefix("[") || host.contains("%") {
            guard let literal = DestinationClassifier.parseIP(host) else { return nil }
            host = literal.ip
        }
        let v6 = host.contains(":")
        var bytes = [UInt8](repeating: 0, count: v6 ? 16 : 4)
        guard inet_pton(v6 ? AF_INET6 : AF_INET, host, &bytes) == 1 else { return nil }
        if v6, bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff {
            return Array(bytes.suffix(4))
        }
        return bytes
    }
}
