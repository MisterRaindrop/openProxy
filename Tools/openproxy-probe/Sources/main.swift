import Darwin
import Foundation
import Network

let usage = """
Usage:
  openproxy-probe --proxy socks5://HOST:PORT [--target HOST:PORT] [--stun HOST[:PORT] | --udp-echo HOST:PORT]
  openproxy-probe --proxy http://HOST:PORT [--target HOST:PORT]
  openproxy-probe --serve-udp-echo [HOST:PORT]

Default TCP target is example.com:443. SOCKS5 also probes UDP ASSOCIATE by default.
Pass --stun (default port 3478) or --udp-echo to test bidirectional UDP datagrams over SOCKS5.
--serve-udp-echo defaults to 127.0.0.1:3478 (must be reachable from the proxy). Use [addr]:port for IPv6.

  --connect-only                Test TCP connection to the proxy port only
  --tcp-only                    Test TCP connection and target tunnel only
  --udp-only                    Skip target TCP tunnel; test UDP ASSOCIATE and optional UDP round-trip
  --timeout SECONDS             Per-stage socket timeout in seconds (default: 5)
  --username NAME               Proxy username (password is read from OPENPROXY_PASSWORD)
  --allow-plaintext-remote-auth Allow sending plaintext credentials to a non-loopback proxy

Exit codes: 0 = all selected stages passed, 1 = probe failed, 2 = invalid arguments.
"""

struct ProbeError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
    static func system(_ operation: String, _ code: Int32 = errno) -> Self {
        Self("\(operation) \(String(cString: strerror(code)))")
    }
}

struct Endpoint: CustomStringConvertible {
    let host: String
    let port: UInt16
    var description: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }

    init(host: String, port: UInt16) throws {
        guard (1...255).contains(host.utf8.count),
              IPv6Address(host) != nil || host.utf8.allSatisfy({
                  switch $0 {
                  case 48...57, 65...90, 97...122, 45, 46, 95: true
                  default: false
                  }
              }) else { throw ProbeError("主机名或 IP 地址无效") }
        self.host = host
        self.port = port
    }

    init(_ value: String, defaultPort: UInt16? = nil) throws {
        let url = URLComponents(string: "//" + value)
        guard let url, let host = url.host, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, url.path.isEmpty, !value.hasSuffix(":"),
              !value.contains("%"), let port = url.port ?? defaultPort.map(Int.init),
              (1...65535).contains(port) else {
            throw ProbeError("请提供 HOST:PORT，IPv6 使用 [地址]:端口，凭证请单独指定")
        }
        let literal = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        try self.init(host: literal, port: UInt16(port))
    }

    var wireAddress: [UInt8] {
        var bytes: [UInt8]
        if let ip = IPv4Address(host) {
            bytes = [1] + ip.rawValue
        } else if let ip = IPv6Address(host) {
            bytes = [4] + ip.rawValue
        } else {
            bytes = [3, UInt8(host.utf8.count)] + host.utf8
        }
        return bytes + [UInt8(port >> 8), UInt8(truncatingIfNeeded: port)]
    }

    // The SOCKS5 command reply and UDP datagram carry identical address fields.
    static func read(from take: (Int) throws -> [UInt8]) throws -> Endpoint {
        let host: String
        switch try take(1)[0] {
        case 1:
            guard let address = IPv4Address(Data(try take(4))) else { throw ProbeError("无效 IPv4") }
            host = String(describing: address)
        case 4:
            guard let address = IPv6Address(Data(try take(16))) else { throw ProbeError("无效 IPv6") }
            host = String(describing: address)
        case 3:
            let count = Int(try take(1)[0])
            guard count > 0, let domain = String(bytes: try take(count), encoding: .ascii) else {
                throw ProbeError("无效域名")
            }
            host = domain
        default:
            throw ProbeError("未知 SOCKS5 地址类型")
        }
        let bytes = try take(2)
        return try Endpoint(host: host, port: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
    }
}

struct Credentials {
    let user: String
    let password: String
}

struct Options {
    enum Mode { case all, connect, tcp, udp }

    let proxy: Endpoint
    let http: Bool
    let target: Endpoint
    let udpTarget: Endpoint?
    let stun: Bool
    let timeout: Double
    let credentials: Credentials?
    let mode: Mode

    init(_ args: [String]) throws {
        var values: [String: String] = [:]
        var flags = Set<String>()
        var arguments = args.makeIterator()
        while let key = arguments.next() {
            switch key {
            case "--proxy", "--target", "--stun", "--udp-echo", "--timeout", "--username":
                guard let value = arguments.next(), !value.hasPrefix("--"), values[key] == nil else {
                    throw ProbeError("\(key) 缺少参数或重复指定")
                }
                values[key] = value
            case "--connect-only", "--tcp-only", "--udp-only", "--allow-plaintext-remote-auth":
                flags.insert(key)
            default:
                throw ProbeError("参数无效，请使用 --help 查看用法")
            }
        }
        guard let url = values["--proxy"], url.hasPrefix("socks5://") || url.hasPrefix("http://") else {
            throw ProbeError("请用 --proxy 指定 socks5://HOST:PORT 或 http://HOST:PORT")
        }
        http = url.hasPrefix("http://")
        proxy = try Endpoint(String(url.dropFirst(http ? 7 : 9)))
        target = try Endpoint(values["--target"] ?? "example.com:443")
        stun = values["--stun"] != nil
        guard !stun || values["--udp-echo"] == nil else { throw ProbeError("只能选择一种 UDP 目标") }
        udpTarget = try (values["--stun"] ?? values["--udp-echo"]).map {
            try Endpoint($0, defaultPort: values["--stun"] == nil ? nil : 3478)
        }
        guard flags.intersection(["--connect-only", "--tcp-only", "--udp-only"]).count <= 1 else {
            throw ProbeError("只能选择一种探测模式")
        }
        if flags.contains("--connect-only") { mode = .connect }
        else if flags.contains("--tcp-only") { mode = .tcp }
        else if flags.contains("--udp-only") { mode = .udp }
        else { mode = .all }
        guard !(http && mode == .udp), udpTarget == nil || (!http && mode != .tcp && mode != .connect) else {
            throw ProbeError("UDP 探测需要 SOCKS5 且不能指定仅测 TCP")
        }
        guard let seconds = Double(values["--timeout"] ?? "5"), (0.01...300).contains(seconds) else {
            throw ProbeError("超时范围为 0.01 到 300 秒")
        }
        timeout = seconds
        if let user = values["--username"] {
            guard let password = ProcessInfo.processInfo.environment["OPENPROXY_PASSWORD"],
                  (1...255).contains(user.utf8.count), (1...255).contains(password.utf8.count),
                  !http || !user.contains(":") else {
                throw ProbeError("请检查用户名及 OPENPROXY_PASSWORD")
            }
            let local = proxy.host.lowercased() == "localhost"
                || IPv4Address(proxy.host)?.isLoopback == true || IPv6Address(proxy.host)?.isLoopback == true
            guard local || flags.contains("--allow-plaintext-remote-auth") else {
                throw ProbeError("向远端代理发送明文凭证需要 --allow-plaintext-remote-auth")
            }
            credentials = Credentials(user: user, password: password)
        } else {
            credentials = nil
        }
    }
}

// Each stage has one monotonic deadline, including partial reads and writes.
final class ProbeSocket {
    let fd: Int32
    var deadline: TimeInterval

    init(fd: Int32, deadline: TimeInterval) {
        self.fd = fd
        self.deadline = deadline
    }

    deinit { Darwin.close(fd) }

    static func open(_ endpoint: Endpoint, udp: Bool = false, bindOnly: Bool = false,
                     timeout: Double) throws -> ProbeSocket {
        var hints = addrinfo()
        hints.ai_socktype = udp ? SOCK_DGRAM : SOCK_STREAM
        hints.ai_flags = AI_NUMERICSERV
        var addresses: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(endpoint.host, String(endpoint.port), &hints, &addresses)
        guard status == 0, let first = addresses else { throw ProbeError("地址解析失败 \(endpoint.host)") }
        defer { freeaddrinfo(first) }

        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var cursor = addresses
        var failure = ProbeError("无可用地址")
        while let current = cursor {
            let address = current.pointee
            cursor = address.ai_next
            let fd = socket(address.ai_family, address.ai_socktype, address.ai_protocol)
            guard fd >= 0 else {
                failure = .system("socket")
                continue
            }
            let channel = ProbeSocket(fd: fd, deadline: deadline)
            do {
                if bindOnly {
                    guard bind(fd, address.ai_addr, address.ai_addrlen) == 0 else { throw ProbeError.system("bind") }
                } else {
                    guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw ProbeError.system("fcntl") }
                    if connect(fd, address.ai_addr, address.ai_addrlen) != 0 {
                        guard errno == EINPROGRESS else { throw ProbeError.system("connect") }
                        try channel.wait(for: POLLOUT)
                        var code: Int32 = 0
                        var size = socklen_t(MemoryLayout.size(ofValue: code))
                        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &code, &size) == 0 else {
                            throw ProbeError.system("getsockopt")
                        }
                        guard code == 0 else { throw ProbeError.system("connect", code) }
                    }
                }
                return channel
            } catch let error as ProbeError {
                failure = error
            }
        }
        throw failure
    }

    func peerHost() throws -> String {
        var peer = sockaddr_storage()
        var length = socklen_t(MemoryLayout.size(ofValue: peer))
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        return try withUnsafeMutablePointer(to: &peer) { ptr in
            try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                guard getpeername(fd, address, &length) == 0,
                      getnameinfo(address, length, &buffer, socklen_t(NI_MAXHOST), nil, 0, NI_NUMERICHOST) == 0 else {
                    throw ProbeError("无法获取代理对端地址")
                }
                return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
        }
    }

    private func wait(for events: Int32) throws {
        var pfd = pollfd(fd: fd, events: Int16(events), revents: 0)
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw ProbeError("超时") }
            let n = poll(&pfd, 1, Int32(ceil(remaining * 1000)))
            if n > 0 { return }
            if n == 0 { throw ProbeError("超时") }
            if errno != EINTR { throw ProbeError.system("poll") }
        }
    }

    func send(_ bytes: [UInt8]) throws {
        try bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                try wait(for: POLLOUT)
                let n = Darwin.send(fd, raw.baseAddress! + offset, raw.count - offset, 0)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw ProbeError.system("send") }
                offset += n
            }
        }
    }

    func receive(upTo limit: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: limit)
        while true {
            try wait(for: POLLIN)
            let n = recv(fd, &bytes, limit, 0)
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard n >= 0 else { throw ProbeError.system("recv") }
            guard n > 0 else { throw ProbeError("对端提前关闭连接或数据报为空") }
            return Array(bytes.prefix(n))
        }
    }

    func take(_ count: Int) throws -> [UInt8] {
        var bytes: [UInt8] = []
        while bytes.count < count { bytes += try receive(upTo: count - bytes.count) }
        return bytes
    }

    func serveEcho() throws {
        var bytes = [UInt8](repeating: 0, count: 65_535)
        var peer = sockaddr_storage()
        let size = socklen_t(MemoryLayout.size(ofValue: peer))
        try withUnsafeMutablePointer(to: &peer) { ptr in
            try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                while true {
                    var length = size
                    let n = recvfrom(fd, &bytes, bytes.count, 0, address, &length)
                    if n < 0 && errno == EINTR { continue }
                    guard n >= 0 else { throw ProbeError.system("recvfrom") }
                    guard sendto(fd, bytes, n, 0, address, length) == n else { throw ProbeError.system("sendto") }
                }
            }
        }
    }
}

func httpConnect(_ socket: ProbeSocket, target: Endpoint, credentials: Credentials?) throws {
    var request = "CONNECT \(target) HTTP/1.1\r\nHost: \(target)\r\n"
    if let credentials {
        let token = Data("\(credentials.user):\(credentials.password)".utf8).base64EncodedString()
        request += "Proxy-Authorization: Basic \(token)\r\n"
    }
    try socket.send(Array((request + "\r\n").utf8))
    var header = [UInt8]()
    var remaining = 16_384
    while remaining > 0 {
        let chunk = try socket.receive(upTo: min(4096, remaining))
        remaining -= chunk.count
        for byte in chunk {
            header.append(byte)
            guard byte == 10, header.suffix(4).elementsEqual([13, 10, 13, 10]) else { continue }
            let line = header.prefix { $0 != 13 }
            guard line.count >= 12, line.starts(with: "HTTP/1.1 ".utf8) || line.starts(with: "HTTP/1.0 ".utf8),
                  line.count == 12 || line[12] == 32,
                  let code = Int(String(decoding: line[9..<12], as: UTF8.self)) else {
                throw ProbeError("HTTP 响应无效")
            }
            if (200...299).contains(code) { return }
            if (100...199).contains(code), code != 101 {
                header.removeAll(keepingCapacity: true)
                continue
            }
            throw ProbeError(code == 407 ? "HTTP 407 代理认证失败" : "HTTP \(code)")
        }
    }
    throw ProbeError("HTTP 响应头超过 16 KiB")
}

// A nil destination requests UDP ASSOCIATE with the not-yet-known source address and port.
func socksCommand(_ socket: ProbeSocket, target: Endpoint?, credentials: Credentials?) throws -> Endpoint {
    try socket.send(credentials == nil ? [5, 1, 0] : [5, 2, 0, 2])
    let method = try socket.take(2)
    guard method[0] == 5 else { throw ProbeError("SOCKS 版本错误") }
    switch method[1] {
    case 0: break
    case 2:
        guard let credentials else { throw ProbeError("需要 SOCKS5 用户名密码") }
        let user = Array(credentials.user.utf8)
        let password = Array(credentials.password.utf8)
        let auth = [1, UInt8(user.count)] + user + [UInt8(password.count)] + password
        try socket.send(auth)
        guard try socket.take(2) == [1, 0] else { throw ProbeError("SOCKS5 认证失败") }
    default:
        throw ProbeError("代理未接受提供的认证方式")
    }
    if let target {
        try socket.send([5, 1, 0] + target.wireAddress)
    } else {
        try socket.send([5, 3, 0, 1, 0, 0, 0, 0, 0, 0])
    }
    let reply = try socket.take(3)
    guard reply[0] == 5, reply[2] == 0 else { throw ProbeError("SOCKS5 响应无效") }
    guard reply[1] == 0 else {
        throw ProbeError(String(format: "SOCKS5 REP=0x%02x", reply[1]))
    }
    let bound = try Endpoint.read(from: socket.take)
    if target == nil {
        guard bound.port != 0 else { throw ProbeError("UDP 中继端口无效") }
        if bound.host == "0.0.0.0" || bound.host == "::" {
            return try Endpoint(host: socket.peerHost(), port: bound.port)
        }
    }
    return bound
}

func udpRoundTrip(_ socket: ProbeSocket, target: Endpoint, stun: Bool) throws {
    let nonce = (0..<12).map { _ in UInt8.random(in: 0...255) }
    let request = stun ? [0, 1, 0, 0, 0x21, 0x12, 0xa4, 0x42] + nonce : Array("OpenProxy-".utf8) + nonce
    try socket.send([0, 0, 0] + target.wireAddress + request)

    let packet = try socket.receive(upTo: 65_535)
    guard packet.starts(with: [0, 0, 0]) else { throw ProbeError("无效 SOCKS5 UDP 头或不支持的分片") }
    var rest = packet.dropFirst(3)
    let source = try Endpoint.read { count in
        guard rest.count >= count else { throw ProbeError("SOCKS5 UDP 数据报不完整") }
        defer { rest = rest.dropFirst(count) }
        return Array(rest.prefix(count))
    }
    // The proxy may resolve a domain to an IP. For literal targets require the exact address as well.
    guard source.port == target.port,
          target.wireAddress.first == 3 || source.wireAddress == target.wireAddress else {
        throw ProbeError("UDP 回包来源不符")
    }
    let response = Array(rest)
    if stun {
        guard response.count >= 20, response.starts(with: [1, 1]),
              response.count.isMultiple(of: 4),
              Int(response[2]) * 256 + Int(response[3]) == response.count - 20,
              response[4..<20] == request[4..<20] else {
            throw ProbeError("STUN Binding 响应类型、长度、Cookie 或事务 ID 不符")
        }
    } else {
        guard response == request else { throw ProbeError("UDP echo 内容不符") }
    }
}

func runProbe(_ options: Options) -> Bool {
    var passed = true
    func stage<T>(_ name: String, _ perform: () throws -> T) -> T? {
        let start = ProcessInfo.processInfo.systemUptime
        func elapsed() -> Int { Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
        do {
            let value = try perform()
            print("[passed] \(name) (\(elapsed()) ms)")
            return value
        } catch {
            passed = false
            print("[failed] \(name) (\(elapsed()) ms) \(error)")
            return nil
        }
    }

    print("executor=standaloneTool")
    let tcp = stage("TCP connect \(options.proxy)") {
        try ProbeSocket.open(options.proxy, timeout: options.timeout)
    }
    guard let tcp else {
        print("[skipped] TCP tunnel / UDP ASSOCIATE / UDP round-trip: proxy unreachable")
        return false
    }
    if options.mode == .connect { return true }

    if options.mode != .udp {
        _ = stage("TCP tunnel \(options.target)") {
            tcp.deadline = ProcessInfo.processInfo.systemUptime + options.timeout
            if options.http {
                try httpConnect(tcp, target: options.target, credentials: options.credentials)
            } else {
                _ = try socksCommand(tcp, target: options.target, credentials: options.credentials)
            }
        }
    } else {
        print("[skipped] TCP tunnel --udp-only")
    }
    guard !options.http, options.mode != .tcp else {
        print("[skipped] UDP ASSOCIATE / UDP round-trip: TCP-only mode")
        return passed
    }

    // A CONNECT socket is already a tunnel. Negotiate UDP independently, even if CONNECT failed.
    let association = stage("SOCKS5 UDP ASSOCIATE") {
        let control = try options.mode == .udp ? tcp : ProbeSocket.open(options.proxy, timeout: options.timeout)
        let relay = try socksCommand(control, target: nil, credentials: options.credentials)
        return (control, relay)
    }
    guard let (control, relay) = association else {
        print("[skipped] UDP round-trip: UDP ASSOCIATE not established")
        return false
    }
    guard let target = options.udpTarget else {
        print("[skipped] UDP round-trip: pass --stun or --udp-echo to verify UDP datagrams (control handshake alone does not prove UDP forwarding)")
        return passed
    }
    withExtendedLifetime(control) {
        _ = stage("UDP \(options.stun ? "STUN" : "echo") \(target) via \(relay)") {
            let udp = try ProbeSocket.open(relay, udp: true, timeout: options.timeout)
            try udpRoundTrip(udp, target: target, stun: options.stun)
        }
    }
    return passed
}

signal(SIGPIPE, SIG_IGN)
let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--help") || arguments.contains("-h") {
    print(usage)
    exit(0)
}

do {
    if arguments.first == "--serve-udp-echo" {
        guard arguments.count <= 2 else { throw ProbeError("--serve-udp-echo 仅接受一个监听地址") }
        let address = try Endpoint(arguments.count == 2 ? arguments[1] : "127.0.0.1:3478")
        do {
            let server = try ProbeSocket.open(address, udp: true, bindOnly: true, timeout: 0)
            print("UDP echo listening on \(address)")
            fflush(nil)
            try server.serveEcho()
        } catch {
            FileHandle.standardError.write(Data("UDP echo \(error)\n".utf8))
            exit(1)
        }
    } else {
        let options = try Options(arguments)
        exit(runProbe(options) ? 0 : 1)
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n\(usage)\n".utf8))
    exit(2)
}
