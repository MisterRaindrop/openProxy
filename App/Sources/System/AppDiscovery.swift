import AppKit
import Foundation
import OpenProxyCore
import Security

public enum AppDiscoveryError: LocalizedError, Sendable {
    case fileNotFound(String)
    case invalidApplicationBundle(String)
    case relaunchTargetMissing
    case failedToTerminate(String)

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let path):
            return "找不到应用或文件：\(path)"
        case .invalidApplicationBundle(let path):
            return "无法解析应用可执行文件：\(path)"
        case .relaunchTargetMissing:
            return "无法定位需要重启的应用程序路径"
        case .failedToTerminate(let name):
            return "应用「\(name)」未能自动退出，可能存在未保存的弹窗，请手动重启"
        }
    }
}

/// Discovers running and installed macOS applications, inspects dropped `.app` bundles or binaries,
/// and politely relaunches running apps so existing connections pick up updated routing rules.
public final class LiveAppDiscovery: AppDiscovering, Sendable {
    public init() {}

    public func inspectApplication(at url: URL) throws -> DiscoveredApp {
        let standardizedURL = url.standardizedFileURL
        let rawPath = standardizedURL.path
        guard FileManager.default.fileExists(atPath: rawPath) else {
            throw AppDiscoveryError.fileNotFound(rawPath)
        }

        let normalizedPath = PathNormalizer.normalize(rawPath, resolveSymlinks: true)
        let isTranslocated = PathNormalizer.isAppTranslocated(rawPath) || PathNormalizer.isAppTranslocated(normalizedPath)
        let resolvedURL = URL(fileURLWithPath: normalizedPath)

        let runningSnapshot = Self.runningApplicationIndex()

        if Self.isApplicationBundle(at: resolvedURL) {
            let bundle = Bundle(url: resolvedURL)
            let displayName = Self.resolveDisplayName(bundle: bundle, bundleURL: resolvedURL)
            let bundleIdentifier = bundle?.bundleIdentifier

            guard let rawExecutableURL = bundle?.executableURL ?? Self.fallbackExecutableURL(in: resolvedURL) else {
                throw AppDiscoveryError.invalidApplicationBundle(normalizedPath)
            }
            let normalizedExecutable = PathNormalizer.normalize(rawExecutableURL.path, resolveSymlinks: true)
            let signingIdentifier = Self.extractSigningIdentifier(at: resolvedURL)
                ?? Self.extractSigningIdentifier(at: URL(fileURLWithPath: normalizedExecutable))

            let matchedRunning = Self.matchRunningApp(
                in: runningSnapshot,
                bundlePath: normalizedPath,
                bundleIdentifier: bundleIdentifier,
                executablePath: normalizedExecutable
            )

            return DiscoveredApp(
                displayName: displayName,
                bundleIdentifier: bundleIdentifier,
                signingIdentifier: signingIdentifier,
                bundlePath: normalizedPath,
                executablePath: normalizedExecutable,
                isRunning: matchedRunning != nil,
                runningPID: matchedRunning?.pid,
                isCustomPath: !Self.isStandardApplicationPath(normalizedPath),
                isTranslocated: isTranslocated
            )
        } else {
            let displayName = resolvedURL.lastPathComponent
            let signingIdentifier = Self.extractSigningIdentifier(at: resolvedURL)
            let matchedRunning = Self.matchRunningApp(
                in: runningSnapshot,
                bundlePath: nil,
                bundleIdentifier: nil,
                executablePath: normalizedPath
            )

            return DiscoveredApp(
                displayName: displayName.isEmpty ? "Unknown Binary" : displayName,
                bundleIdentifier: nil,
                signingIdentifier: signingIdentifier,
                bundlePath: nil,
                executablePath: normalizedPath,
                isRunning: matchedRunning != nil,
                runningPID: matchedRunning?.pid,
                isCustomPath: true,
                isTranslocated: isTranslocated
            )
        }
    }

    public func listRunningApplications() async -> [DiscoveredApp] {
        let snapshots = await MainActor.run {
            Self.collectRunningSnapshots()
        }

        let currentPID = ProcessInfo.processInfo.processIdentifier
        let selfBundleID = Bundle.main.bundleIdentifier

        var seenKeys = Set<String>()
        var results: [DiscoveredApp] = []

        for item in snapshots {
            if item.pid == currentPID { continue }
            if let selfBundleID, item.bundleIdentifier == selfBundleID { continue }

            // Include regular apps, accessory/menu-bar apps, and any non-system `.app` bundle
            // (including standalone or hidden-directory app bundles outside /Applications).
            let hasAppBundle = item.bundlePath?.lowercased().hasSuffix(".app") == true
            let isSystemCore = (item.bundlePath ?? item.executablePath ?? "").hasPrefix("/System/Library/")
            if item.activationPolicy == .prohibited {
                guard hasAppBundle && !isSystemCore else { continue }
            }

            guard let targetPath = item.bundlePath ?? item.executablePath else { continue }
            let targetURL = URL(fileURLWithPath: targetPath)

            let discovered: DiscoveredApp
            if let inspected = try? inspectApplication(at: targetURL) {
                discovered = DiscoveredApp(
                    id: inspected.id,
                    displayName: inspected.displayName,
                    bundleIdentifier: inspected.bundleIdentifier ?? item.bundleIdentifier,
                    signingIdentifier: inspected.signingIdentifier,
                    bundlePath: inspected.bundlePath,
                    executablePath: inspected.executablePath,
                    isRunning: true,
                    runningPID: item.pid,
                    isCustomPath: inspected.isCustomPath,
                    isTranslocated: inspected.isTranslocated
                )
            } else if let execPath = item.executablePath {
                let normExec = PathNormalizer.normalize(execPath, resolveSymlinks: true)
                let normBundle = item.bundlePath.map { PathNormalizer.normalize($0, resolveSymlinks: true) }
                discovered = DiscoveredApp(
                    displayName: item.localizedName ?? URL(fileURLWithPath: normExec).lastPathComponent,
                    bundleIdentifier: item.bundleIdentifier,
                    signingIdentifier: Self.extractSigningIdentifier(at: URL(fileURLWithPath: normBundle ?? normExec)),
                    bundlePath: normBundle,
                    executablePath: normExec,
                    isRunning: true,
                    runningPID: item.pid,
                    isCustomPath: !Self.isStandardApplicationPath(normBundle ?? normExec),
                    isTranslocated: PathNormalizer.isAppTranslocated(normBundle ?? normExec)
                )
            } else {
                continue
            }

            let dedupKey = discovered.id.lowercased()
            if seenKeys.insert(dedupKey).inserted {
                results.append(discovered)
            }
        }

        return results.sorted { lhs, rhs in
            if lhs.isCustomPath != rhs.isCustomPath {
                return lhs.isCustomPath && !rhs.isCustomPath
            }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }

    public func listInstalledApplications() async -> [DiscoveredApp] {
        let runningSnapshots = await MainActor.run {
            Self.collectRunningSnapshots()
        }
        let selfBundleID = Bundle.main.bundleIdentifier

        return await Task.detached(priority: .userInitiated) {
            let roots: [URL] = [
                URL(fileURLWithPath: "/Applications", isDirectory: true),
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
                URL(fileURLWithPath: "/System/Applications", isDirectory: true)
            ]

            var appURLs: [URL] = []
            for root in roots {
                appURLs.append(contentsOf: Self.scanApplications(under: root, maxDepth: 2))
            }

            var seenKeys = Set<String>()
            var apps: [DiscoveredApp] = []

            for url in appURLs {
                guard let inspected = try? Self.inspectApplicationSync(at: url, runningSnapshots: runningSnapshots) else {
                    continue
                }
                if let selfBundleID, inspected.bundleIdentifier == selfBundleID {
                    continue
                }
                let dedupKey = inspected.id.lowercased()
                if seenKeys.insert(dedupKey).inserted {
                    apps.append(inspected)
                }
            }

            return apps.sorted {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
        }.value
    }

    public func relaunchApplication(bundlePath: String?, bundleIdentifier: String?, runningPID: Int32?) async throws {
        let resolvedInfo: (appURL: URL?, pidToWait: Int32?, appName: String) = await MainActor.run {
            let runningApps = NSWorkspace.shared.runningApplications
            var targetRunning: NSRunningApplication?

            if let runningPID {
                targetRunning = runningApps.first(where: { $0.processIdentifier == runningPID })
            }
            if targetRunning == nil, let bundleIdentifier, !bundleIdentifier.isEmpty {
                targetRunning = runningApps.first(where: { $0.bundleIdentifier == bundleIdentifier })
            }
            if targetRunning == nil, let bundlePath, !bundlePath.isEmpty {
                let normTarget = PathNormalizer.normalize(bundlePath)
                targetRunning = runningApps.first(where: { app in
                    guard let url = app.bundleURL else { return false }
                    return PathNormalizer.pathsEqual(url.path, normTarget)
                })
            }

            var resolvedURL: URL?
            if let bundlePath, !bundlePath.isEmpty {
                let normalized = PathNormalizer.normalize(bundlePath)
                if FileManager.default.fileExists(atPath: normalized) {
                    resolvedURL = URL(fileURLWithPath: normalized)
                }
            }
            if resolvedURL == nil {
                resolvedURL = targetRunning?.bundleURL
            }
            if resolvedURL == nil, let bundleIdentifier, !bundleIdentifier.isEmpty {
                resolvedURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
            }

            let appName = targetRunning?.localizedName
                ?? resolvedURL?.deletingPathExtension().lastPathComponent
                ?? bundleIdentifier
                ?? "应用"

            if let targetRunning {
                targetRunning.terminate()
                return (resolvedURL, targetRunning.processIdentifier, appName)
            }

            return (resolvedURL, nil, appName)
        }

        guard let appURL = resolvedInfo.appURL else {
            throw AppDiscoveryError.relaunchTargetMissing
        }

        if let pidToWait = resolvedInfo.pidToWait {
            var terminated = false
            for _ in 0..<35 {
                let stillAlive = await MainActor.run {
                    NSWorkspace.shared.runningApplications.contains {
                        $0.processIdentifier == pidToWait && !$0.isTerminated
                    }
                }
                if !stillAlive {
                    terminated = true
                    break
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if !terminated {
                throw AppDiscoveryError.failedToTerminate(resolvedInfo.appName)
            }
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
    }

    // MARK: - Internal Helpers

    private struct RunningAppSnapshot: Sendable {
        let pid: Int32
        let localizedName: String?
        let bundleIdentifier: String?
        let bundlePath: String?
        let executablePath: String?
        let activationPolicy: NSApplication.ActivationPolicy
    }

    private static func runningApplicationIndex() -> [RunningAppSnapshot] {
        collectRunningSnapshots()
    }

    private static func collectRunningSnapshots() -> [RunningAppSnapshot] {
        NSWorkspace.shared.runningApplications.map { app in
            RunningAppSnapshot(
                pid: app.processIdentifier,
                localizedName: app.localizedName,
                bundleIdentifier: app.bundleIdentifier,
                bundlePath: app.bundleURL.map { PathNormalizer.normalize($0.path, resolveSymlinks: true) },
                executablePath: app.executableURL.map { PathNormalizer.normalize($0.path, resolveSymlinks: true) },
                activationPolicy: app.activationPolicy
            )
        }
    }

    private static func inspectApplicationSync(at url: URL, runningSnapshots: [RunningAppSnapshot]) throws -> DiscoveredApp {
        let standardizedURL = url.standardizedFileURL
        let rawPath = standardizedURL.path
        guard FileManager.default.fileExists(atPath: rawPath) else {
            throw AppDiscoveryError.fileNotFound(rawPath)
        }

        let normalizedPath = PathNormalizer.normalize(rawPath, resolveSymlinks: true)
        let isTranslocated = PathNormalizer.isAppTranslocated(rawPath) || PathNormalizer.isAppTranslocated(normalizedPath)
        let resolvedURL = URL(fileURLWithPath: normalizedPath)

        let bundle = Bundle(url: resolvedURL)
        let displayName = resolveDisplayName(bundle: bundle, bundleURL: resolvedURL)
        let bundleIdentifier = bundle?.bundleIdentifier
        guard let rawExecutableURL = bundle?.executableURL ?? fallbackExecutableURL(in: resolvedURL) else {
            throw AppDiscoveryError.invalidApplicationBundle(normalizedPath)
        }
        let normalizedExecutable = PathNormalizer.normalize(rawExecutableURL.path, resolveSymlinks: true)
        let signingIdentifier = extractSigningIdentifier(at: resolvedURL)
            ?? extractSigningIdentifier(at: URL(fileURLWithPath: normalizedExecutable))

        let matchedRunning = matchRunningApp(
            in: runningSnapshots,
            bundlePath: normalizedPath,
            bundleIdentifier: bundleIdentifier,
            executablePath: normalizedExecutable
        )

        return DiscoveredApp(
            displayName: displayName,
            bundleIdentifier: bundleIdentifier,
            signingIdentifier: signingIdentifier,
            bundlePath: normalizedPath,
            executablePath: normalizedExecutable,
            isRunning: matchedRunning != nil,
            runningPID: matchedRunning?.pid,
            isCustomPath: !isStandardApplicationPath(normalizedPath),
            isTranslocated: isTranslocated
        )
    }

    private static func matchRunningApp(
        in snapshots: [RunningAppSnapshot],
        bundlePath: String?,
        bundleIdentifier: String?,
        executablePath: String
    ) -> RunningAppSnapshot? {
        if let bundlePath {
            if let hit = snapshots.first(where: { snap in
                guard let snapBundle = snap.bundlePath else { return false }
                return PathNormalizer.pathsEqual(snapBundle, bundlePath)
            }) {
                return hit
            }
        }
        if let hit = snapshots.first(where: { snap in
            guard let snapExec = snap.executablePath else { return false }
            return PathNormalizer.pathsEqual(snapExec, executablePath)
        }) {
            return hit
        }
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            if let hit = snapshots.first(where: { $0.bundleIdentifier == bundleIdentifier }) {
                return hit
            }
        }
        return nil
    }

    private static func scanApplications(under root: URL, maxDepth: Int) -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }

        var found: [URL] = []
        func walk(_ directory: URL, depth: Int) {
            guard depth <= maxDepth else { return }
            guard let contents = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                options: [.skipsHiddenFiles]
            ) else {
                return
            }

            for item in contents {
                if item.pathExtension.lowercased() == "app" {
                    found.append(item)
                } else if depth < maxDepth {
                    let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                    if values?.isDirectory == true && values?.isPackage != true {
                        walk(item, depth: depth + 1)
                    }
                }
            }
        }

        walk(root, depth: 0)
        return found
    }

    private static func isApplicationBundle(at url: URL) -> Bool {
        if url.pathExtension.lowercased() == "app" {
            return true
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        return Bundle(url: url)?.executableURL != nil
    }

    private static func resolveDisplayName(bundle: Bundle?, bundleURL: URL) -> String {
        if let displayName = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
           !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return displayName
        }
        if let name = bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        let fsName = FileManager.default.displayName(atPath: bundleURL.path)
        if fsName.lowercased().hasSuffix(".app") {
            return String(fsName.dropLast(4))
        }
        return fsName.isEmpty ? bundleURL.deletingPathExtension().lastPathComponent : fsName
    }

    private static func fallbackExecutableURL(in bundleURL: URL) -> URL? {
        let macOSDir = bundleURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(at: macOSDir, includingPropertiesForKeys: [.isExecutableKey]) else {
            return nil
        }
        return items.first(where: { (try? $0.resourceValues(forKeys: [.isExecutableKey]).isExecutable) == true })
            ?? items.first
    }

    private static func isStandardApplicationPath(_ normalizedPath: String) -> Bool {
        let lower = normalizedPath.lowercased()
        let userApps = PathNormalizer.normalize(
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path,
            resolveSymlinks: true
        ).lowercased()

        return lower.hasPrefix("/applications/")
            || lower.hasPrefix("/system/applications/")
            || lower.hasPrefix("/system/library/coreservices/")
            || lower.hasPrefix(userApps + "/")
    }

    /// Best-effort optional extraction of code signing identifier via `SecCodeCopySigningInformation`.
    /// Never requires a Team ID or valid notarized signature (supports ad-hoc & unsigned apps).
    private static func extractSigningIdentifier(at url: URL) -> String? {
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode)
        guard createStatus == errSecSuccess, let code = staticCode else {
            return nil
        }

        var infoCF: CFDictionary?
        let copyStatus = SecCodeCopySigningInformation(
            code,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &infoCF
        )
        guard copyStatus == errSecSuccess,
              let info = infoCF as? [String: Any],
              let identifier = info[kSecCodeInfoIdentifier as String] as? String,
              !identifier.isEmpty else {
            return nil
        }
        return identifier
    }
}
