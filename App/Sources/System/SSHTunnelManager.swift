import AppKit
import Darwin
import Foundation
import OpenProxyCore
import Synchronization

/// Supervises `/usr/bin/ssh -N -D 127.0.0.1:<localPort>` child processes in the non-sandboxed host app.
/// The privileged System Extension continues to dial `127.0.0.1:<localPort>` via SOCKS5 with zero SSH code.
public actor SSHTunnelManager: SSHTunnelManaging {
    private struct ManagedEntry {
        let config: SSHTunnelConfig
        let localPort: UInt16
        let generation: UInt64
        var state: SSHTunnelState = .connecting
        var task: Task<Void, Never>?
        var waiters: [CheckedContinuation<SSHTunnelState, Never>] = []
    }

    private final class Child: Sendable {
        let process = Process()
        let generation: UInt64
        let stderr = Mutex<Data>(Data())

        init(generation: UInt64) {
            self.generation = generation
        }

        // Serialize both readers and never wait for EOF from a helper that inherited stderr.
        func readAvailableStderr(_ handle: FileHandle) {
            let finished = stderr.withLock { data in
                var descriptor = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
                guard Darwin.poll(&descriptor, 1, 0) > 0 else { return false }
                guard descriptor.revents & Int16(POLLIN) != 0 else { return true }
                let chunk = handle.availableData
                guard !chunk.isEmpty else { return true }
                data.append(chunk.suffix(8192))
                if data.count > 8192 { data.removeFirst(data.count - 8192) }
                return false
            }
            if finished { handle.readabilityHandler = nil }
        }
    }

    private struct Registry {
        var shuttingDown = false
        var running: [ProxyID: Child] = [:]
        var stopping: [ObjectIdentifier: Process] = [:]

        // A retry can reuse both the proxy ID and generation. Only the process identifies this launch.
        mutating func removeRunning(_ process: Process, for id: ProxyID) -> Child? {
            guard let existing = running[id],
                  ObjectIdentifier(existing.process) == ObjectIdentifier(process) else { return nil }
            return running.removeValue(forKey: id)
        }
    }

    private nonisolated let registry = Mutex(Registry())
    private nonisolated let wakeTask = Mutex<Task<Void, Never>?>(nil)
    private var entries: [ProxyID: ManagedEntry] = [:]
    private var listeners: [UUID: AsyncStream<[ProxyID: SSHTunnelState]>.Continuation] = [:]
    private var nextGeneration: UInt64 = 1

    private var shuttingDown: Bool { registry.withLock { $0.shuttingDown } }

    public init() {}

    deinit {
        shutDownProcesses()
    }

    public func currentStates() -> [ProxyID: SSHTunnelState] {
        shuttingDown ? [:] : entries.mapValues(\.state)
    }

    public func stateStream() -> AsyncStream<[ProxyID: SSHTunnelState]> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<[ProxyID: SSHTunnelState]>.makeStream()
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeListener(id) }
        }
        continuation.yield(currentStates())
        return stream
    }

    private func removeListener(_ id: UUID) {
        listeners[id] = nil
    }

    private func publish() {
        let snapshot = currentStates()
        for listener in listeners.values {
            listener.yield(snapshot)
        }
    }

    private func startWakeObserverIfNeeded() {
        wakeTask.withLock { task in
            guard task == nil, !shuttingDown else { return }
            task = Task { [weak self] in
                let notifications = NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.didWakeNotification)
                for await _ in notifications {
                    if Task.isCancelled { break }
                    await self?.handleSystemWake()
                }
            }
        }
    }

    private func handleSystemWake() async {
        // Give macOS networking a brief moment to reassociate Wi-Fi after wake.
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        for (proxyID, entry) in entries {
            guard !Task.isCancelled, !shuttingDown else { return }
            switch entry.state {
            case .reconnecting:
                break
            case .connected(_, let localPort):
                if await Self.probe(port: localPort, timeoutMs: 300) { continue }
            case .connecting, .stopped, .failed:
                continue
            }
            guard entries[proxyID]?.generation == entry.generation, entries[proxyID]?.state == entry.state else { continue }
            launchEntry(proxyID: proxyID, config: entry.config, localPort: entry.localPort)
            publish()
        }
    }

    public func reconcile(activeProxies: [ProxyEndpoint]) async {
        guard !shuttingDown else { return }
        let desired = activeProxies.filter(\.isSSHTunnel)
        let desiredByID = Dictionary(uniqueKeysWithValues: desired.map { ($0.id, $0) })

        // Stop tunnels no longer desired.
        for existingID in Array(entries.keys) where desiredByID[existingID] == nil {
            stopInternal(proxyID: existingID, removeEntry: true)
        }

        guard !desired.isEmpty else {
            publish()
            return
        }

        startWakeObserverIfNeeded()

        for proxy in desired {
            guard let ssh = proxy.sshTunnel else { continue }
            if let existing = entries[proxy.id] {
                let paramsChanged = existing.config != ssh || existing.localPort != proxy.port
                if !paramsChanged && existing.state.isActive {
                    continue
                }
            }
            launchEntry(proxyID: proxy.id, config: ssh, localPort: proxy.port)
        }

        publish()
    }

    public func ensureConnected(_ proxy: ProxyEndpoint) async -> SSHTunnelState {
        guard let ssh = proxy.sshTunnel, !shuttingDown else { return .stopped }
        startWakeObserverIfNeeded()

        if let existing = entries[proxy.id],
           existing.config == ssh,
           existing.localPort == proxy.port {
            if case .connected(_, let port) = existing.state {
                let alive = await Self.probe(port: port, timeoutMs: 250)
                guard !shuttingDown else { return .stopped }
                guard entries[proxy.id]?.generation == existing.generation,
                      entries[proxy.id]?.state == existing.state else {
                    return await waitForInitialSettlement(proxyID: proxy.id)
                }
                if alive {
                    return existing.state
                }
            } else if case .connecting = existing.state {
                return await waitForInitialSettlement(proxyID: proxy.id)
            }
        }

        launchEntry(proxyID: proxy.id, config: ssh, localPort: proxy.port)
        publish()
        return await waitForInitialSettlement(proxyID: proxy.id)
    }

    public func restart(_ proxy: ProxyEndpoint) async {
        guard let ssh = proxy.sshTunnel, !shuttingDown else { return }
        startWakeObserverIfNeeded()
        launchEntry(proxyID: proxy.id, config: ssh, localPort: proxy.port)
        publish()
    }

    public func stop(proxyID: ProxyID) async {
        stopInternal(proxyID: proxyID, removeEntry: false)
        publish()
    }

    public func stopAll() async {
        for proxyID in Array(entries.keys) {
            stopInternal(proxyID: proxyID, removeEntry: true)
        }
        publish()
    }

    public nonisolated func terminateAllSynchronously() {
        shutDownProcesses()
        Task { [weak self] in await self?.stopAll() }
    }

    private nonisolated func shutDownProcesses() {
        let processes = registry.withLock { registry -> [Process] in
            registry.shuttingDown = true
            // Keep both sets visible to concurrent quit calls until each exit is observed.
            return registry.running.values.map(\.process) + registry.stopping.values
        }
        wakeTask.withLock { $0?.cancel() }
        for process in processes where process.isRunning { process.terminate() }
        let deadline = ContinuousClock.now + .milliseconds(500)
        while ContinuousClock.now < deadline && processes.contains(where: \.isRunning) {
            usleep(10_000)
        }
        for process in processes where process.isRunning { Self.forceKill(process) }
        let killDeadline = ContinuousClock.now + .milliseconds(150)
        while ContinuousClock.now < killDeadline && processes.contains(where: \.isRunning) {
            usleep(10_000)
        }
    }

    // MARK: - Supervisor

    private func waitForInitialSettlement(proxyID: ProxyID) async -> SSHTunnelState {
        guard !shuttingDown, let entry = entries[proxyID] else { return .stopped }
        guard case .connecting = entry.state else { return entry.state }
        return await withCheckedContinuation { continuation in
            entries[proxyID]?.waiters.append(continuation)
        }
    }

    private func resolveWaiters(for proxyID: ProxyID, state: SSHTunnelState) {
        guard let waiters = entries[proxyID]?.waiters, !waiters.isEmpty else { return }
        entries[proxyID]?.waiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: state)
        }
    }

    private func launchEntry(proxyID: ProxyID, config: SSHTunnelConfig, localPort: UInt16) {
        stopInternal(proxyID: proxyID, removeEntry: false)
        guard !shuttingDown else { return }
        let generation = nextGeneration
        nextGeneration &+= 1

        var entry = ManagedEntry(config: config, localPort: localPort, generation: generation)
        entry.task = Task { [weak self] in
            await self?.start(proxyID: proxyID, generation: generation)
        }
        entries[proxyID] = entry
    }

    private func stopInternal(proxyID: ProxyID, removeEntry: Bool) {
        if let existing = entries[proxyID] {
            existing.task?.cancel()
            resolveWaiters(for: proxyID, state: .stopped)
            if let child = registry.withLock({ $0.running[proxyID] }), child.generation == existing.generation {
                stopChild(child.process, for: proxyID)
            }
        }
        if removeEntry {
            entries.removeValue(forKey: proxyID)
        } else if entries[proxyID] != nil {
            entries[proxyID]?.task = nil
            entries[proxyID]?.state = .stopped
        }
    }

    private func setState(_ state: SSHTunnelState, for proxyID: ProxyID, generation: UInt64) {
        guard entries[proxyID]?.generation == generation else { return }
        let result: SSHTunnelState = shuttingDown ? .stopped : state
        entries[proxyID]?.state = result
        resolveWaiters(for: proxyID, state: result)
        publish()
    }

    private func stopChild(_ process: Process, for proxyID: ProxyID) {
        let removed = registry.withLock { registry in
            guard registry.removeRunning(process, for: proxyID) != nil else { return false }
            registry.stopping[ObjectIdentifier(process)] = process
            return true
        }
        guard removed, process.isRunning else { return }
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.6) {
            Self.forceKill(process)
        }
    }

    private static func forceKill(_ process: Process) {
        let pid = process.processIdentifier
        if pid > 0 && process.isRunning { _ = Darwin.kill(pid, SIGKILL) }
    }

    private func start(proxyID: ProxyID, generation: UInt64) async {
        guard !Task.isCancelled, !shuttingDown, let entry = entries[proxyID], entry.generation == generation else { return }
        let config = entry.config
        let localPort = entry.localPort
        let host = config.remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, config.remotePort > 0, !user.isEmpty, localPort > 0 else {
            setState(.failed("SSH 参数不完整，请检查主机、端口与用户名"), for: proxyID, generation: generation)
            return
        }

        let rawKeyPath = config.identityFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let expandedKeyPath = rawKeyPath.isEmpty ? "" : (rawKeyPath as NSString).expandingTildeInPath
        if !expandedKeyPath.isEmpty && !FileManager.default.isReadableFile(atPath: expandedKeyPath) {
            setState(.failed("无法读取 SSH 私钥，请检查文件和访问权限"), for: proxyID, generation: generation)
            return
        }

        // Allow a just-terminated ssh process to release the port.
        let grace = ContinuousClock.now + .milliseconds(900)
        while await Self.probe(port: localPort, timeoutMs: 150) {
            guard !Task.isCancelled, entries[proxyID]?.generation == generation else { return }
            guard ContinuousClock.now < grace else {
                setState(.failed("本地端口已被占用，请更换端口"), for: proxyID, generation: generation)
                return
            }
            try? await Task.sleep(until: min(grace, .now + .milliseconds(150)), clock: .continuous)
        }
        guard !Task.isCancelled, entries[proxyID]?.generation == generation else { return }

        let child = Child(generation: generation)
        let process = child.process
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        var args = [
            "-N",
            "-T",
            "-D", "127.0.0.1:\(localPort)",
            "-p", String(config.remotePort),
            "-o", "BatchMode=yes",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ServerAliveInterval=\(max(5, config.serverAliveInterval))",
            "-o", "ServerAliveCountMax=3",
            "-o", "ConnectTimeout=10",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "LogLevel=ERROR",
        ]
        if !expandedKeyPath.isEmpty {
            args.append(contentsOf: ["-i", expandedKeyPath, "-o", "IdentitiesOnly=yes"])
        }
        args.append("\(user)@\(host)")
        process.arguments = args

        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = pipe
        let reader = pipe.fileHandleForReading
        reader.readabilityHandler = { [weak child] handle in
            guard let child else {
                handle.readabilityHandler = nil
                return
            }
            child.readAvailableStderr(handle)
        }
        process.terminationHandler = { [weak self, weak child] terminated in
            reader.readabilityHandler = nil
            child?.readAvailableStderr(reader)
            Task { await self?.didExit(terminated, for: proxyID) }
        }

        do {
            // Quit must either prevent this launch or see the registered process.
            let launched = try registry.withLock { registry in
                guard !registry.shuttingDown else { return false }
                try process.run()
                registry.running[proxyID] = child
                return true
            }
            guard launched else {
                reader.readabilityHandler = nil
                setState(.stopped, for: proxyID, generation: generation)
                return
            }
        } catch {
            reader.readabilityHandler = nil
            setState(.failed("无法启动 SSH，请检查程序和执行权限"), for: proxyID, generation: generation)
            return
        }

        let deadline = ContinuousClock.now + .seconds(15)
        while process.isRunning && ContinuousClock.now < deadline && !Task.isCancelled {
            let open = await Self.probe(port: localPort, timeoutMs: 250)
            guard !Task.isCancelled, entries[proxyID]?.generation == generation else { break }
            if open && process.isRunning && ContinuousClock.now <= deadline {
                setState(.connected(pid: process.processIdentifier, localPort: localPort), for: proxyID, generation: generation)
                return
            }
            try? await Task.sleep(until: min(deadline, .now + .milliseconds(250)), clock: .continuous)
        }
        if Task.isCancelled || entries[proxyID]?.generation != generation {
            stopChild(process, for: proxyID)
            return
        }
        // didExit settles early exits. A live but unready child must not hold waiters indefinitely.
        guard process.isRunning else { return }
        stopChild(process, for: proxyID)
        setState(.failed("SSH 启动超时，15 秒内未监听本地端口"), for: proxyID, generation: generation)
    }

    private func didExit(_ process: Process, for proxyID: ProxyID) {
        let child = registry.withLock { registry in
            registry.stopping[ObjectIdentifier(process)] = nil
            return registry.removeRunning(process, for: proxyID)
        }
        guard let child, let entry = entries[proxyID], entry.generation == child.generation else { return }
        entry.task?.cancel()
        let generation = child.generation
        guard !shuttingDown else {
            setState(.stopped, for: proxyID, generation: generation)
            return
        }

        let stderr = child.stderr.withLock { String(decoding: $0, as: UTF8.self) }
        let reason = Self.diagnostic(stderr, exitStatus: process.terminationStatus)
        if reason.permanent {
            setState(.failed(reason.message), for: proxyID, generation: generation)
            return
        }

        let attempt: Int
        if case .reconnecting(let previous, _) = entry.state {
            attempt = previous + 1
        } else {
            attempt = 1
        }
        setState(.reconnecting(attempt: attempt, lastError: reason.message), for: proxyID, generation: generation)
        let delaySeconds = min(30, 1 << min(attempt, 5))
        entries[proxyID]?.task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled else { return }
            await self?.start(proxyID: proxyID, generation: generation)
        }
    }

    private static func diagnostic(_ stderr: String, exitStatus: Int32) -> (message: String, permanent: Bool) {
        let lower = stderr.lowercased()
        if lower.contains("host key verification failed") || lower.contains("remote host identification has changed") {
            return ("SSH 主机密钥验证失败，请核对服务器指纹", true)
        }
        if lower.contains("bad permissions") || lower.contains("invalid format") || lower.contains("no such file or directory") {
            return ("SSH 私钥不可用，请检查文件、格式和权限", true)
        }
        if lower.contains("permission denied") { return ("SSH 认证失败，请检查用户名和私钥", true) }
        if lower.contains("address already in use") { return ("本地端口已被占用，请更换端口", true) }
        if lower.contains("could not resolve hostname") { return ("SSH 主机名解析失败", false) }
        if lower.contains("connection refused") { return ("SSH 服务器拒绝连接", false) }
        if lower.contains("timed out") || lower.contains("timeout") { return ("SSH 连接超时", false) }
        if lower.contains("broken pipe") || lower.contains("client_loop") || lower.contains("reset by peer") {
            return ("SSH 连接中断", false)
        }
        return ("SSH 进程已退出（状态码 \(exitStatus)）", false)
    }

    private static func probe(port: UInt16, timeoutMs: Int32) async -> Bool {
        await Task.detached(priority: .utility) {
            Self.probeLoopbackTCP(port: port, timeoutMs: timeoutMs)
        }.value
    }

    /// Lightweight non-blocking loopback TCP connect probe to detect when `ssh -D` binds 127.0.0.1:<port>.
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

        if result == 0 {
            return true
        }
        guard errno == EINPROGRESS else { return false }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let ready = Darwin.poll(&pfd, 1, timeoutMs)
        guard ready > 0, (pfd.revents & Int16(POLLOUT)) != 0 else { return false }

        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        guard Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 else { return false }
        return soError == 0
    }
}
