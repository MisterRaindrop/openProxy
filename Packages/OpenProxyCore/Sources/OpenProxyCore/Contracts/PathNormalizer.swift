import Foundation

/// Single shared path normalization utility used by both user-mode App and root-mode System Extension.
public enum PathNormalizer {
    private static let dataVolumePrefix = "/System/Volumes/Data"
    private static let appTranslocationMarker = "/AppTranslocation/"

    /// Normalizes a filesystem path for deterministic matching across user and root contexts.
    /// - Resolves symlinks if the path exists on disk (best-effort, non-throwing).
    /// - Strips `/System/Volumes/Data` firmlink prefix when present.
    /// - Standardizes relative segments and redundant slashes.
    public static func normalize(_ rawPath: String, resolveSymlinks: Bool = true) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var path = (trimmed as NSString).expandingTildeInPath
        if resolveSymlinks {
            let url = URL(fileURLWithPath: path)
            let resolved = url.resolvingSymlinksInPath().path
            if !resolved.isEmpty {
                path = resolved
            }
        }
        path = (path as NSString).standardizingPath

        if path.hasPrefix(dataVolumePrefix + "/") {
            path = String(path.dropFirst(dataVolumePrefix.count))
        } else if path == dataVolumePrefix {
            path = "/"
        }

        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    /// Normalizes a `.app` bundle root into a component-boundary prefix ending with `/`.
    public static func normalizeBundlePrefix(_ rawBundlePath: String, resolveSymlinks: Bool = true) -> String {
        let normalized = normalize(rawBundlePath, resolveSymlinks: resolveSymlinks)
        guard !normalized.isEmpty else { return "" }
        return normalized.hasSuffix("/") ? normalized : normalized + "/"
    }

    /// Returns true if `executablePath` lies strictly inside `bundlePath` (component-boundary safe).
    public static func isExecutable(_ executablePath: String, insideBundle bundlePath: String) -> Bool {
        let normExec = normalize(executablePath, resolveSymlinks: false)
        let normPrefix = normalizeBundlePrefix(bundlePath, resolveSymlinks: false)
        guard !normExec.isEmpty, !normPrefix.isEmpty else { return false }
        return normExec.lowercased().hasPrefix(normPrefix.lowercased())
    }

    /// Case-insensitive exact path comparison suitable for standard macOS APFS volumes.
    public static func pathsEqual(_ lhs: String, _ rhs: String) -> Bool {
        let l = normalize(lhs, resolveSymlinks: false)
        let r = normalize(rhs, resolveSymlinks: false)
        guard !l.isEmpty, !r.isEmpty else { return false }
        return l.lowercased() == r.lowercased()
    }

    /// Detects macOS App Translocation randomized mount paths where path-based matching is unstable.
    public static func isAppTranslocated(_ path: String) -> Bool {
        path.contains(appTranslocationMarker)
    }
}
