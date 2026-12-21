import AppKit
import Darwin
import Foundation
import OpenProxyCore
import Synchronization

/// Runs one loopback SOCKS listener per Hysteria 2 or VLESS+REALITY endpoint.
public actor SingBoxTunnelManager: SingBoxTunnelManaging {
    private struct ManagedEntry {
        let proxy: ProxyEndpoint
        let generation = UUID()
        var state: SSHTunnelState = .connecting
        var task: Task<Void, Never>?
        var waiters: [CheckedContinuation<SSHTunnelState, Never>] = []

        func matches(_ other: ProxyEndpoint) -> Bool {
            proxy.port == other.port && proxy.credentialKey == other.credentialKey
                && proxy.hysteria2 == other.hysteria2
                && proxy.vlessReality == other.vlessReality
        }
    }

    private final class Child: Sendable {
        let process = Process()
        let configURL: URL
        let stderr = Mutex<String>("")

        init(proxyID: ProxyID) {
            configURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("openproxy-singbox-\(proxyID.uuidString).json")
        }

        func appendStderr(_ chunk: Data) {
            guard !chunk.isEmpty else { return }
            stderr.withLock { text in
                var bytes = Data(text.utf8)
                bytes.append(chunk.suffix(8192))
                text = String(decoding: bytes.suffix(8192), as: UTF8.self)
            }
        }

        func removeConfig() {
            _ = Darwin.unlink(configURL.path)
        }
    }

    private struct Registry {
        var shuttingDown = false
        var running: [ProxyID: Child] = [:]
        // A replaced child can still be alive during its SIGTERM grace period.
        var stopping: [ObjectIdentifier: Child] = [:]
    }

    private let credentials: (any CredentialStoring)?
    private nonisolated let registry = Mutex(Registry())
    private nonisolated let wakeTask = Mutex<Task<Void, Never>?>(nil)
    private var entries: [ProxyID: ManagedEntry] = [:]
    private var listeners: [UUID: AsyncStream<[ProxyID: SSHTunnelState]>.Continuation] = [:]

    private var shuttingDown: Bool { registry.withLock { $0.shuttingDown } }

    private var currentStates: [ProxyID: SSHTunnelState] {
        shuttingDown ? [:] : entries.mapValues(\.state)
    }

    public init(credentials: (any CredentialStoring)? = nil) {
        self.credentials = credentials
        Self.cleanupStaleTempConfigs()
        let wakes = NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.didWakeNotification)
        wakeTask.withLock { task in
            task = Task { [weak self] in
                for await _ in wakes {
                    if Task.isCancelled { break }
                    await self?.handleSystemWake()
                }
            }
        }
    }

    deinit {
        shutDownProcesses()
    }

    public func resolvedBinaryPath() async -> String? {
        let paths = [
            Bundle.main.resourceURL?.appendingPathComponent("sing-box").path,
            "/opt/homebrew/bin/sing-box",
            "/usr/local/bin/sing-box",
            "/usr/bin/sing-box",
        ]
        return paths.compactMap { $0 }.first { path in
            var directory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &directory)
                && !directory.boolValue && FileManager.default.isExecutableFile(atPath: path)
        }
    }

    public func state(for proxyID: ProxyID) async -> SSHTunnelState {
        shuttingDown ? .stopped : entries[proxyID]?.state ?? .stopped
    }

    public func allStates() async -> [ProxyID: SSHTunnelState] {
        currentStates
    }

    public func stateStream() async -> AsyncStream<[ProxyID: SSHTunnelState]> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<[ProxyID: SSHTunnelState]>.makeStream()
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeListener(id) }
        }
        continuation.yield(currentStates)
        return stream
    }

    private func removeListener(_ id: UUID) {
        listeners[id] = nil
    }

    private func publish() {
        let snapshot = currentStates
        for listener in listeners.values {
            listener.yield(snapshot)
        }
    }

    private func handleSystemWake() async {
        // Let Wi-Fi reassociate before checking the listeners.
        try? await Task.sleep(for: .milliseconds(1500))
        for (id, entry) in entries {
            guard !Task.isCancelled else { return }
            switch entry.state {
            case .reconnecting:
                break
            case .connected(_, let port):
                if await Self.probe(port: port, timeoutMs: 300) { continue }
            case .connecting, .stopped, .failed:
                continue
            }
            guard entries[id]?.generation == entry.generation, entries[id]?.state == entry.state else { continue }
            launchEntry(entry.proxy)
            publish()
        }
    }

    public func reconcile(activeProxies: [ProxyEndpoint]) async {
        let desired = activeProxies.filter(\.isSingBoxTunnel)
        let ids = Set(desired.map(\.id))
        for id in Array(entries.keys) where !ids.contains(id) {
            stopInternal(proxyID: id, removeEntry: true)
        }
        for proxy in desired {
            if let entry = entries[proxy.id], entry.matches(proxy), entry.state.isActive { continue }
            launchEntry(proxy)
        }
        publish()
    }

    public func ensureConnected(_ proxy: ProxyEndpoint) async -> SSHTunnelState {
        guard proxy.isSingBoxTunnel, !shuttingDown else { return .stopped }
        if let entry = entries[proxy.id], entry.matches(proxy) {
            switch entry.state {
            case .connected(_, let port):
                let alive = await Self.probe(port: port, timeoutMs: 250)
                guard !shuttingDown else { return .stopped }
                guard entries[proxy.id]?.generation == entry.generation,
                      entries[proxy.id]?.state == entry.state else {
                    return entries[proxy.id]?.state ?? .stopped
                }
                if alive { return entry.state }
            case .connecting:
                return await waitForInitialSettlement(proxyID: proxy.id)
            case .reconnecting:
                return entry.state
            case .failed, .stopped:
                break
            }
        }
        return await restart(proxy)
    }

    public func restart(_ proxy: ProxyEndpoint) async -> SSHTunnelState {
        guard proxy.isSingBoxTunnel else { return .stopped }
        launchEntry(proxy)
        publish()
        return await waitForInitialSettlement(proxyID: proxy.id)
    }

    public func stop(proxyID: ProxyID) async {
        stopInternal(proxyID: proxyID, removeEntry: false)
        publish()
    }

    public func stopAll() async {
        for id in Array(entries.keys) {
            stopInternal(proxyID: id, removeEntry: true)
        }
        publish()
    }

    public nonisolated func terminateAllSynchronously() {
        shutDownProcesses()
        // The children and files are gone. Settle in-flight callers and notify listeners on the actor.
        Task { [weak self] in await self?.stopAll() }
    }

    private nonisolated func shutDownProcesses() {
        wakeTask.withLock { $0?.cancel() }
        let processes = registry.withLock { registry -> [Process] in
            registry.shuttingDown = true
            for child in registry.running.values { child.removeConfig() }
            let processes = registry.running.values.map(\.process) + registry.stopping.values.map(\.process)
            registry.running.removeAll()
            registry.stopping.removeAll()
            return processes
        }
        for process in processes where process.isRunning { process.terminate() }
        let deadline = ContinuousClock.now + .milliseconds(600)
        while ContinuousClock.now < deadline && processes.contains(where: \.isRunning) {
            usleep(10_000)
        }
        for process in processes where process.isRunning {
            Self.forceKill(process)
            process.waitUntilExit()
        }
    }

    // MARK: - Supervisor

    private func waitForInitialSettlement(proxyID: ProxyID) async -> SSHTunnelState {
        guard let entry = entries[proxyID] else { return .stopped }
        guard case .connecting = entry.state else { return entry.state }
        return await withCheckedContinuation { continuation in
            entries[proxyID]?.waiters.append(continuation)
        }
    }

    private func resolveWaiters(for id: ProxyID, state: SSHTunnelState) {
        guard let waiters = entries[id]?.waiters, !waiters.isEmpty else { return }
        entries[id]?.waiters.removeAll()
        for waiter in waiters { waiter.resume(returning: state) }
    }

    private func setState(_ state: SSHTunnelState, for id: ProxyID) {
        let result: SSHTunnelState = shuttingDown ? .stopped : state
        entries[id]?.state = result
        resolveWaiters(for: id, state: result)
        publish()
    }

    private func launchEntry(_ proxy: ProxyEndpoint) {
        stopInternal(proxyID: proxy.id, removeEntry: true)
        guard !shuttingDown else { return }
        var entry = ManagedEntry(proxy: proxy)
        let generation = entry.generation
        entry.task = Task { [weak self] in
            await self?.start(proxy, generation: generation)
        }
        entries[proxy.id] = entry
    }

    private func stopInternal(proxyID: ProxyID, removeEntry: Bool) {
        entries[proxyID]?.task?.cancel()
        resolveWaiters(for: proxyID, state: .stopped)
        stopChild(proxyID: proxyID)
        if removeEntry {
            entries[proxyID] = nil
        } else {
            entries[proxyID]?.task = nil
            entries[proxyID]?.state = .stopped
        }
    }

    private func stopChild(proxyID: ProxyID) {
        let process = registry.withLock { registry -> Process? in
            guard let child = registry.running.removeValue(forKey: proxyID) else { return nil }
            child.removeConfig()
            registry.stopping[ObjectIdentifier(child.process)] = child
            return child.process
        }
        guard let process, process.isRunning else { return }
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.6) {
            Self.forceKill(process)
        }
    }

    private static func forceKill(_ process: Process) {
        let pid = process.processIdentifier
        if pid > 0 && process.isRunning { _ = Darwin.kill(pid, SIGKILL) }
    }

    private func start(_ proxy: ProxyEndpoint, generation: UUID) async {
        let id = proxy.id
        guard !Task.isCancelled, entries[id]?.generation == generation else { return }
        let config: Data
        do {
            config = try configuration(for: proxy)
        } catch {
            let reason = (error as? InvalidConfig)?.errorDescription ?? "sing-box 配置校验失败"
            setState(.failed(reason), for: id)
            return
        }
        guard let binary = await resolvedBinaryPath() else {
            guard !Task.isCancelled, entries[id]?.generation == generation else { return }
            setState(.failed("未找到 sing-box（请运行 brew install sing-box）"), for: id)
            return
        }

        // A previous listener may need up to 900 ms to relinquish its port.
        let grace = ContinuousClock.now + .milliseconds(900)
        while await Self.probe(port: proxy.port, timeoutMs: 150) {
            guard !Task.isCancelled, entries[id]?.generation == generation else { return }
            guard ContinuousClock.now < grace else {
                setState(.failed("本地端口已被占用，请更换端口"), for: id)
                return
            }
            try? await Task.sleep(until: min(grace, .now + .milliseconds(150)), clock: .continuous)
        }
        guard !Task.isCancelled, entries[id]?.generation == generation else { return }

        let child = Child(proxyID: id)
        let process = child.process
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["run", "-c", child.configURL.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardError = pipe
        let reader = pipe.fileHandleForReading
        reader.readabilityHandler = { [weak child] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil }
            child?.appendStderr(chunk)
        }
        process.terminationHandler = { [weak self, weak child] terminated in
            reader.readabilityHandler = nil
            while let chunk = try? reader.read(upToCount: 8192), !chunk.isEmpty {
                child?.appendStderr(chunk)
            }
            Task { await self?.didExit(terminated, proxyID: id) }
        }

        do {
            // Quit must see either no file/process or both, including during a launch.
            let launched = try registry.withLock { registry in
                guard !registry.shuttingDown else { return false }
                try Self.writeConfig(config, to: child.configURL)
                do {
                    try process.run()
                } catch {
                    child.removeConfig()
                    throw error
                }
                registry.running[id] = child
                return true
            }
            guard launched else {
                reader.readabilityHandler = nil
                setState(.stopped, for: id)
                return
            }
        } catch {
            reader.readabilityHandler = nil
            setState(.failed("无法启动 sing-box，请检查程序和配置文件权限"), for: id)
            return
        }

        let deadline = ContinuousClock.now + .seconds(5)
        while process.isRunning && ContinuousClock.now < deadline {
            let open = await Self.probe(port: proxy.port, timeoutMs: 250)
            guard !Task.isCancelled, entries[id]?.generation == generation else { return }
            if open && process.isRunning && ContinuousClock.now <= deadline {
                setState(.connected(pid: process.processIdentifier, localPort: proxy.port), for: id)
                return
            }
            try? await Task.sleep(until: min(deadline, .now + .milliseconds(250)), clock: .continuous)
            if Task.isCancelled { return }
        }
        // An early exit is handled by didExit, including stderr and retry classification.
        guard process.isRunning, entries[id]?.generation == generation else { return }
        stopChild(proxyID: id)
        let reason = Self.diagnostic(child, proxy: proxy, fallback: "sing-box 启动超时，5 秒内未监听本地端口")
        setState(.failed(reason.message), for: id)
    }

    private func didExit(_ process: Process, proxyID id: ProxyID) {
        let child = registry.withLock { registry -> Child? in
            registry.stopping[ObjectIdentifier(process)] = nil
            // A previous generation must never delete its replacement's config.
            guard let child = registry.running[id], child.process === process else { return nil }
            registry.running[id] = nil
            child.removeConfig()
            return child
        }
        guard let child, let entry = entries[id] else { return }
        entry.task?.cancel()
        let reason = Self.diagnostic(
            child, proxy: entry.proxy, fallback: "sing-box 进程已退出（状态码 \(process.terminationStatus)）"
        )
        if reason.permanent {
            setState(.failed(reason.message), for: id)
            return
        }

        let attempt: Int
        if case .reconnecting(let previous, _) = entry.state {
            attempt = previous + 1
        } else {
            attempt = 1
        }
        setState(.reconnecting(attempt: attempt, lastError: reason.message), for: id)
        let delays = [2, 4, 8, 15, 30]
        let seconds = delays[min(attempt, delays.count) - 1]
        let proxy = entry.proxy
        let generation = entry.generation
        entries[id]?.task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await self?.start(proxy, generation: generation)
        }
    }

    // stderr may contain transformed credentials. Only return fixed messages or the caller's safe fallback.
    private static func diagnostic(
        _ child: Child, proxy: ProxyEndpoint, fallback: String
    ) -> (message: String, permanent: Bool) {
        let lower = child.stderr.withLock { $0 }.lowercased()
            .replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
            .replacingOccurrences(of: "_", with: " ")
        if lower.contains("invalid uuid") { return ("VLESS UUID 格式无效", true) }
        if lower.contains("invalid public key") { return ("REALITY 公钥格式无效", true) }
        if lower.contains("invalid short id") || lower.contains("decode short id") {
            return ("REALITY 短 ID 格式无效", true)
        }
        if lower.contains("address already in use") { return ("本地端口已被占用，请更换端口", true) }
        if lower.contains("permission denied") { return ("sing-box 权限不足", true) }
        if [
            "decode config", "parse config", "read config", "invalid configuration", "unknown field",
            "unsupported flow", "unknown fingerprint",
        ].contains(where: lower.contains) {
            return ("sing-box 配置校验失败", true)
        }
        if lower.contains("connection refused") { return ("远端拒绝连接", false) }
        if lower.contains("timeout") || lower.contains("timed out") || lower.contains("deadline") {
            return ("远端连接超时", false)
        }
        if lower.contains("reset by peer") { return ("远端连接中断", false) }
        if lower.contains("tls") || lower.contains("certificate") {
            return (proxy.isVLESSReality ? "TLS 握手失败，请检查 REALITY 配置" : "TLS 握手失败，请检查证书", false)
        }
        return (fallback, false)
    }

    // MARK: - Configuration

    private struct InvalidConfig: LocalizedError {
        let errorDescription: String?
    }

    private func managedSecrets(for proxy: ProxyEndpoint) -> ManagedTunnelSecrets {
        guard let key = proxy.credentialKey, let raw = try? credentials?.loadPassword(forKey: key) else {
            return ManagedTunnelSecrets()
        }
        if let secrets = try? JSONDecoder().decode(ManagedTunnelSecrets.self, from: Data(raw.utf8)) {
            return secrets
        }
        // Older Keychain items contain just the protocol's password or UUID.
        return proxy.isHysteria2 ? ManagedTunnelSecrets(hysteria2Password: raw) : ManagedTunnelSecrets(vlessUUID: raw)
    }

    private func configuration(for proxy: ProxyEndpoint) throws -> Data {
        func present(_ value: String) -> Bool {
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        func resolved(_ stored: String?, legacy: String) -> String {
            if let stored, present(stored) { return stored }
            return present(legacy) ? legacy : ""
        }
        guard proxy.port > 0 else { throw InvalidConfig(errorDescription: "请设置有效的本地端口") }
        let secrets = managedSecrets(for: proxy)
        var outbound: [String: Any]
        if var hy2 = proxy.hysteria2 {
            hy2.password = resolved(secrets.hysteria2Password, legacy: hy2.password)
            guard present(hy2.serverHost), hy2.serverPort > 0, present(hy2.password) else {
                throw InvalidConfig(errorDescription: "Hysteria 2 参数不完整，请检查主机、端口与密码")
            }
            outbound = [
                "type": "hysteria2", "tag": "proxy",
                "server": hy2.serverHost, "server_ports": ["\(hy2.serverPort):\(hy2.serverPort)"],
                "password": hy2.password, "up_mbps": hy2.upMbps, "down_mbps": hy2.downMbps,
                "tls": ["enabled": true, "server_name": hy2.effectiveSNI, "insecure": hy2.insecureSkipVerify],
            ]
        } else if var vless = proxy.vlessReality {
            vless.uuid = resolved(secrets.vlessUUID, legacy: vless.uuid)
            vless.publicKey = resolved(secrets.vlessPublicKey, legacy: vless.publicKey)
            vless.shortID = resolved(secrets.vlessShortID, legacy: vless.shortID)
            guard present(vless.serverHost), vless.serverPort > 0, present(vless.uuid),
                  present(vless.publicKey), present(vless.sni) else {
                throw InvalidConfig(errorDescription: "VLESS+REALITY 参数不完整，请检查主机、端口、UUID、公钥与 SNI")
            }
            outbound = [
                "type": "vless", "tag": "proxy",
                "server": vless.serverHost, "server_port": Int(vless.serverPort), "uuid": vless.uuid,
                "tls": [
                    "enabled": true, "server_name": vless.sni,
                    "utls": ["enabled": true, "fingerprint": vless.fingerprint],
                    "reality": ["enabled": true, "public_key": vless.publicKey, "short_id": vless.shortID],
                ],
            ]
            if !vless.flow.isEmpty { outbound["flow"] = vless.flow }
        } else {
            throw InvalidConfig(errorDescription: "缺少 sing-box 代理配置")
        }
        let config: [String: Any] = [
            "log": ["level": "warn", "timestamp": false],
            "inbounds": [[
                "type": "socks", "tag": "socks-in", "listen": "127.0.0.1", "listen_port": Int(proxy.port),
            ]],
            "outbounds": [outbound],
            "route": ["final": "proxy"],
        ]
        return try JSONSerialization.data(withJSONObject: config)
    }

    private static func writeConfig(_ data: Data, to url: URL) throws {
        // Create privately before the first write, then atomically replace the destination.
        let staging = url.path + "." + UUID().uuidString
        let fd = Darwin.open(staging, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            guard Darwin.fchmod(fd, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try file.write(contentsOf: data)
            try file.close()
            guard Darwin.rename(staging, url.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            _ = Darwin.unlink(staging)
            throw error
        }
    }

    // MARK: - Loopback readiness

    private static func probe(port: UInt16, timeoutMs: Int32) async -> Bool {
        await Task.detached(priority: .utility) {
            Self.probeLoopbackTCP(port: port, timeoutMs: timeoutMs)
        }.value
    }

    private static func probeLoopbackTCP(port: UInt16, timeoutMs: Int32) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        guard flags >= 0, Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return false }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let ready = Darwin.poll(&pfd, 1, timeoutMs)
        guard ready > 0, (pfd.revents & Int16(POLLOUT)) != 0 else { return false }
        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        guard Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 else { return false }
        return soError == 0
    }

    /// Removes any ephemeral `openproxy-singbox-*.json` runtime configs left behind by an unclean process exit.
    private static func cleanupStaleTempConfigs() {
        let dir = FileManager.default.temporaryDirectory
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return
        }
        for url in items where url.lastPathComponent.hasPrefix("openproxy-singbox-") && url.pathExtension == "json" {
            _ = Darwin.unlink(url.path)
        }
    }
}
