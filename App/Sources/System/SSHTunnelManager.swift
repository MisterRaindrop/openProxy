import AppKit
import Darwin
import Foundation
import OpenProxyCore
import Synchronization

/// Supervises `/usr/bin/ssh -N -D 127.0.0.1:<localPort>` child processes in the non-sandboxed host app.
/// The privileged System Extension continues to dial `127.0.0.1:<localPort>` via SOCKS5 with zero SSH code.
public actor SSHTunnelManager: SSHTunnelManaging {
    private struct ManagedEntry {
        let proxyID: ProxyID
        var config: SSHTunnelConfig
        var localPort: UInt16
        var state: SSHTunnelState
        var task: Task<Void, Never>?
        var generation: UInt64
        var waiters: [CheckedContinuation<SSHTunnelState, Never>] = []
    }

    private let runningProcesses = Mutex<[ProxyID: Process]>([:])
    private var entries: [ProxyID: ManagedEntry] = [:]
    private var listeners: [UUID: AsyncStream<[ProxyID: SSHTunnelState]>.Continuation] = [:]
    private var wakeTask: Task<Void, Never>?
    private var nextGeneration: UInt64 = 1

    public init() {}

    deinit {
        wakeTask?.cancel()
        terminateAllSynchronously()
    }

    public func currentStates() -> [ProxyID: SSHTunnelState] {
        entries.mapValues(\.state)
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
        guard wakeTask == nil else { return }
        wakeTask = Task { [weak self] in
            let notifications = NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.didWakeNotification)
            for await _ in notifications {
                if Task.isCancelled { break }
                await self?.handleSystemWake()
            }
        }
    }

    private func handleSystemWake() async {
        // Give macOS networking a brief moment to reassociate Wi-Fi after wake.
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        for (proxyID, entry) in entries {
            switch entry.state {
            case .reconnecting:
                restartEntry(proxyID: proxyID)
            case .connected(_, let localPort):
                let alive = await Task.detached(priority: .utility) {
                    Self.probeLoopbackTCP(port: localPort, timeoutMs: 300)
                }.value
                if !alive {
                    restartEntry(proxyID: proxyID)
                }
            case .connecting, .stopped, .failed:
                break
            }
        }
    }

    public func reconcile(activeProxies: [ProxyEndpoint]) async {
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
        guard let ssh = proxy.sshTunnel else { return .stopped }
        startWakeObserverIfNeeded()

        if let existing = entries[proxy.id],
           existing.config == ssh,
           existing.localPort == proxy.port {
            if case .connected(_, let port) = existing.state {
                let alive = await Task.detached(priority: .utility) {
                    Self.probeLoopbackTCP(port: port, timeoutMs: 250)
                }.value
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
        guard let ssh = proxy.sshTunnel else { return }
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
        let processes = runningProcesses.withLock { map -> [Process] in
            let all = Array(map.values)
            map.removeAll()
            return all
        }
        for proc in processes where proc.isRunning {
            proc.terminate()
        }
    }

    // MARK: - Supervisor

    private func waitForInitialSettlement(proxyID: ProxyID) async -> SSHTunnelState {
        guard let entry = entries[proxyID] else { return .stopped }
        switch entry.state {
        case .connected, .failed, .stopped:
            return entry.state
        case .connecting, .reconnecting:
            return await withCheckedContinuation { continuation in
                entries[proxyID]?.waiters.append(continuation)
            }
        }
    }

    private func resolveWaiters(for proxyID: ProxyID, state: SSHTunnelState) {
        guard let waiters = entries[proxyID]?.waiters, !waiters.isEmpty else { return }
        entries[proxyID]?.waiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: state)
        }
    }

    private func restartEntry(proxyID: ProxyID) {
        guard let entry = entries[proxyID] else { return }
        launchEntry(proxyID: proxyID, config: entry.config, localPort: entry.localPort)
        publish()
    }

    private func launchEntry(proxyID: ProxyID, config: SSHTunnelConfig, localPort: UInt16) {
        stopInternal(proxyID: proxyID, removeEntry: false)
        let generation = nextGeneration
        nextGeneration &+= 1

        var entry = ManagedEntry(
            proxyID: proxyID,
            config: config,
            localPort: localPort,
            state: .connecting,
            task: nil,
            generation: generation
        )
        entry.task = Task { [weak self] in
            await self?.runSupervisorLoop(
                proxyID: proxyID,
                config: config,
                localPort: localPort,
                generation: generation
            )
        }
        entries[proxyID] = entry
    }

    private func stopInternal(proxyID: ProxyID, removeEntry: Bool) {
        if let existing = entries[proxyID] {
            existing.task?.cancel()
            resolveWaiters(for: proxyID, state: .stopped)
        }
        if let proc = runningProcesses.withLock({ $0.removeValue(forKey: proxyID) }) {
            Self.terminateProcess(proc)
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
        entries[proxyID]?.state = state
        switch state {
        case .connected, .failed, .stopped, .reconnecting:
            resolveWaiters(for: proxyID, state: state)
        case .connecting:
            break
        }
        publish()
    }

    private func runSupervisorLoop(
        proxyID: ProxyID,
        config: SSHTunnelConfig,
        localPort: UInt16,
        generation: UInt64
    ) async {
        let host = config.remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, config.remotePort > 0, !user.isEmpty, localPort > 0 else {
            setState(.failed("SSH 参数不完整，请检查主机、端口与用户名"), for: proxyID, generation: generation)
            return
        }

        let rawKeyPath = config.identityFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let expandedKeyPath = rawKeyPath.isEmpty ? "" : (rawKeyPath as NSString).expandingTildeInPath
        if !expandedKeyPath.isEmpty && !FileManager.default.isReadableFile(atPath: expandedKeyPath) {
            setState(.failed("无法读取私钥文件：\(rawKeyPath)"), for: proxyID, generation: generation)
            return
        }

        var attempt = 0
        while !Task.isCancelled && entries[proxyID]?.generation == generation {
            // Allow a brief grace window for a just-terminated managed ssh process to release the port.
            var portOccupied = false
            for checkIndex in 0..<6 {
                portOccupied = await Task.detached(priority: .utility) {
                    Self.probeLoopbackTCP(port: localPort, timeoutMs: 150)
                }.value
                if !portOccupied || Task.isCancelled || entries[proxyID]?.generation != generation {
                    break
                }
                if checkIndex < 5 {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
            }
            if Task.isCancelled || entries[proxyID]?.generation != generation {
                return
            }
            if portOccupied {
                setState(
                    .failed("本地端口 127.0.0.1:\(localPort) 已被其他进程占用，请更换端口"),
                    for: proxyID,
                    generation: generation
                )
                return
            }

            if attempt == 0 {
                setState(.connecting, for: proxyID, generation: generation)
            }

            let process = Process()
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

            let stderrPipe = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = stderrPipe

            let stderrBuffer = Mutex<Data>(Data())
            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty else { return }
                stderrBuffer.withLock { data in
                    if data.count < 8192 {
                        data.append(chunk.prefix(8192 - data.count))
                    }
                }
            }

            let exitContinuationBox = Mutex<CheckedContinuation<Int32, Never>?>(nil)
            let exitStatusBox = Mutex<Int32?>(nil)
            process.terminationHandler = { terminated in
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                let remaining = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
                if !remaining.isEmpty {
                    stderrBuffer.withLock { data in
                        if data.count < 8192 {
                            data.append(remaining.prefix(8192 - data.count))
                        }
                    }
                }
                let status = terminated.terminationStatus
                let continuation = exitContinuationBox.withLock { box -> CheckedContinuation<Int32, Never>? in
                    exitStatusBox.withLock { $0 = status }
                    let c = box
                    box = nil
                    return c
                }
                continuation?.resume(returning: status)
            }

            do {
                try process.run()
            } catch {
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                setState(.failed("无法启动 /usr/bin/ssh：\(error.localizedDescription)"), for: proxyID, generation: generation)
                return
            }

            runningProcesses.withLock { $0[proxyID] = process }
            let pid = process.processIdentifier

            // Poll for local SOCKS5 port readiness while process stays alive.
            var becameReady = false
            let deadline = Date().addingTimeInterval(15)
            while Date() < deadline && !Task.isCancelled && process.isRunning {
                let open = await Task.detached(priority: .utility) {
                    Self.probeLoopbackTCP(port: localPort, timeoutMs: 250)
                }.value
                if open && process.isRunning {
                    becameReady = true
                    break
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }

            if Task.isCancelled || entries[proxyID]?.generation != generation {
                if runningProcesses.withLock({ $0.removeValue(forKey: proxyID) }) != nil {
                    Self.terminateProcess(process)
                }
                return
            }

            if becameReady {
                attempt = 0
                setState(.connected(pid: pid, localPort: localPort), for: proxyID, generation: generation)
            }

            // Wait for ssh process exit (cancellable).
            let exitStatus: Int32 = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let alreadyExited = exitContinuationBox.withLock { box -> Int32? in
                        if let status = exitStatusBox.withLock({ $0 }) {
                            return status
                        }
                        box = continuation
                        return nil
                    }
                    if let alreadyExited {
                        continuation.resume(returning: alreadyExited)
                    }
                }
            } onCancel: {
                Self.terminateProcess(process)
            }

            runningProcesses.withLock { map in
                if map[proxyID] === process {
                    map.removeValue(forKey: proxyID)
                }
            }

            if Task.isCancelled || entries[proxyID]?.generation != generation {
                return
            }

            let rawErr = stderrBuffer.withLock { String(decoding: $0, as: UTF8.self) }
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let errSummary = Self.summarizeStderr(rawErr, exitStatus: exitStatus)

            // Non-transient authentication/key errors fail immediately instead of busy-looping.
            if Self.isPermanentAuthFailure(rawErr) {
                setState(.failed(errSummary), for: proxyID, generation: generation)
                return
            }

            attempt += 1
            setState(.reconnecting(attempt: attempt, lastError: errSummary), for: proxyID, generation: generation)

            let delaySeconds = min(30, 1 << min(attempt, 5))
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds) * 1_000_000_000)
        }
    }

    private static func summarizeStderr(_ stderr: String, exitStatus: Int32) -> String {
        let lines = stderr
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let last = lines.last {
            return String(last.prefix(180))
        }
        return "SSH 进程已退出（状态码 \(exitStatus)）"
    }

    private static func isPermanentAuthFailure(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        return lower.contains("permission denied (publickey")
            || lower.contains("bad permissions")
            || lower.contains("invalid format")
            || lower.contains("no such file or directory")
            || lower.contains("address already in use")
    }

    private static func terminateProcess(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.6) {
            if process.isRunning && pid > 0 {
                _ = Darwin.kill(pid, SIGKILL)
            }
        }
    }

    /// Lightweight non-blocking loopback TCP connect probe to detect when `ssh -D` binds 127.0.0.1:<port>.
    private static func probeLoopbackTCP(port: UInt16, timeoutMs: Int32) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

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
