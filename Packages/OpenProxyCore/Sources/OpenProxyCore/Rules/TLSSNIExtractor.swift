import Foundation

public enum TLSSNIExtractor {
    public enum ExtractionResult: Sendable, Equatable {
        case found(String)
        case notApplicable
        case needMoreBytes
    }

    /// Pass the accumulated stream prefix on each call. Never consumes or decrypts the original data.
    public static func extractHostname(from data: Data) -> ExtractionResult {
        guard let first = data.first else { return .needMoreBytes }
        return first == 0x16 ? tls(data) : http(data)
    }

    private static func tls(_ data: Data) -> ExtractionResult {
        // TLS record boundaries and TCP reads are both independent of the handshake framing.
        var records = data
        var handshake = Data()
        while !records.isEmpty {
            guard records.popFirst() == 0x16 else { return .notApplicable }
            guard let major = records.popFirst() else { return .needMoreBytes }
            guard major == 3 else { return .notApplicable }
            guard records.popFirst() != nil, let length = records.readInt(2) else { return .needMoreBytes }
            guard (1...16_384).contains(length) else { return .notApplicable }
            if handshake.isEmpty, let type = records.first, type != 1 { return .notApplicable } // ClientHello
            guard let fragment = records.take(length) else { return .needMoreBytes }
            handshake.append(fragment)
            guard handshake.count >= 4 else { continue }
            var message = handshake.dropFirst()
            // Bound buffering by the sum of the maximum ClientHello field sizes.
            let maximum = 34 + 33 + (2 + 65_534) + 256 + (2 + 65_535)
            guard let size = message.readInt(3), (41...maximum).contains(size) else { return .notApplicable }
            if let hello = message.take(size) {
                return clientHello(hello)
            }
        }
        return .needMoreBytes
    }

    private static func clientHello(_ data: Data) -> ExtractionResult {
        // From here on the entire ClientHello has arrived. A short nested field is malformed.
        var hello = data
        guard hello.popFirst() == 3, hello.take(1 + 32) != nil, // version and random
              let session = hello.vector(1), session.count <= 32,
              let suites = hello.vector(2), !suites.isEmpty, suites.count.isMultiple(of: 2),
              let compression = hello.vector(1), !compression.isEmpty,
              var extensions = hello.vector(2), hello.isEmpty else { return .notApplicable }

        var hostname: String?
        while !extensions.isEmpty {
            guard let type = extensions.readInt(2), var payload = extensions.vector(2) else {
                return .notApplicable
            }
            guard type == 0 else { continue } // server_name
            guard hostname == nil, var names = payload.vector(2), payload.isEmpty,
                  names.popFirst() == 0, let bytes = names.vector(2), names.isEmpty,
                  let name = String(data: bytes, encoding: .ascii),
                  DomainPatternMatcher.isValidHostname(name),
                  DestinationClassifier.parseIP(name) == nil else { return .notApplicable }
            hostname = name.lowercased()
        }
        return hostname.map(ExtractionResult.found) ?? .notApplicable
    }

    // Before a request line is complete, avoid waiting on unrelated text protocols.
    private static let methodPrefixes = [
        "GET", "HEAD", "POST", "PUT", "DELETE", "CONNECT", "OPTIONS", "TRACE", "PATCH",
        "PROPFIND", "PROPPATCH", "MKCOL", "COPY", "MOVE", "LOCK", "UNLOCK", "REPORT", "CHECKOUT"
    ].map { Data(($0 + " ").utf8) }

    private static func isTokenByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 48...57, 65...90, 97...122: true
        default: "!#$%&'*+-.^_`|~".utf8.contains(byte)
        }
    }

    private static func http(_ data: Data) -> ExtractionResult {
        var request = data
        guard let line = request.readLine() else {
            let possible = methodPrefixes.contains { data.starts(with: $0) || $0.starts(with: data) }
            return possible ? .needMoreBytes : .notApplicable
        }
        let parts = line.split(separator: 32, maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, parts[0].allSatisfy(isTokenByte),
              !parts[1].isEmpty, parts[1].allSatisfy({ (33...126).contains($0) }),
              parts[2].elementsEqual("HTTP/1.1".utf8) || parts[2].elementsEqual("HTTP/1.0".utf8)
        else { return .notApplicable }

        var hostname: String?
        while let header = request.readLine() {
            if header.isEmpty { return hostname.map(ExtractionResult.found) ?? .notApplicable }
            guard let colon = header.firstIndex(of: 58), colon != header.startIndex,
                  header[..<colon].allSatisfy(isTokenByte) else { return .notApplicable }
            let field = header[header.index(after: colon)...]
            guard field.allSatisfy({ $0 == 9 || ($0 >= 32 && $0 != 127) }) else { return .notApplicable }
            guard header[..<colon].count == 4,
                  String(data: header[..<colon], encoding: .ascii)?.lowercased() == "host" else { continue }
            guard hostname == nil, let value = String(data: field, encoding: .ascii),
                  let host = httpHost(value.trimmingCharacters(in: .whitespaces)) else { return .notApplicable }
            hostname = host
        }
        return .needMoreBytes
    }

    private static func httpHost(_ value: String) -> String? {
        let host: String
        let suffix: Substring
        if value.hasPrefix("[") {
            guard let end = value.firstIndex(of: "]") else { return nil }
            let literal = String(value[...end])
            guard literal.contains(":"), !literal.contains("%"),
                  let address = DestinationClassifier.parseIP(literal) else { return nil }
            host = address.ip
            suffix = value[value.index(after: end)...]
        } else {
            let name = value.prefix(while: { $0 != ":" })
            host = DestinationClassifier.dnsKey(String(name))
            guard DomainPatternMatcher.isValidHostname(host) else { return nil }
            suffix = value[name.endIndex...]
        }
        if !suffix.isEmpty {
            let port = suffix.dropFirst()
            guard suffix.first == ":", port.utf8.allSatisfy({ (48...57).contains($0) }),
                  UInt16(port) != nil else { return nil }
        }
        return host
    }
}

// Slicing preserves the actual Data.startIndex, including when the caller passed a nonzero-based slice.
private extension Data {
    mutating func take(_ count: Int) -> Data? {
        guard count <= self.count else { return nil }
        let bytes = prefix(count)
        self = dropFirst(count)
        return bytes
    }

    mutating func readInt(_ width: Int) -> Int? {
        take(width)?.reduce(0) { ($0 << 8) | Int($1) }
    }

    mutating func vector(_ width: Int) -> Data? {
        guard let length = readInt(width) else { return nil }
        return take(length)
    }

    mutating func readLine() -> Data? {
        guard let newline = firstIndex(of: 10) else { return nil }
        let line = self[..<newline]
        self = self[index(after: newline)...]
        return line.last == 13 ? line.dropLast() : line
    }
}
