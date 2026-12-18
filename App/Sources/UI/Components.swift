import AppKit
import Foundation
import OpenProxyCore
import SwiftUI

// MARK: - Semantic Tone & Formatting Helpers

public enum StatusTone: Sendable, Equatable {
    case green
    case blue
    case amber
    case red
    case purple
    case gray

    public var foregroundColor: Color {
        switch self {
        case .green: return Color(nsColor: .systemGreen)
        case .blue: return Color.accentColor
        case .amber: return Color(nsColor: .systemOrange)
        case .red: return Color(nsColor: .systemRed)
        case .purple: return Color(nsColor: .systemPurple)
        case .gray: return Color.secondary
        }
    }

    public var backgroundColor: Color {
        foregroundColor.opacity(0.14)
    }

    public var dotColor: Color {
        switch self {
        case .green: return Color(nsColor: .systemGreen)
        case .blue: return Color.accentColor
        case .amber: return Color(nsColor: .systemOrange)
        case .red: return Color(nsColor: .systemRed)
        case .purple: return Color(nsColor: .systemPurple)
        case .gray: return Color.secondary.opacity(0.65)
        }
    }
}

public enum FormatHelpers {
    public static func timestampString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    public static func byteString(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .binary)
    }

    /// Formats traffic quota / usage bytes in decimal units (B / KB / MB / GB) matching cloud provider billing.
    public static func decimalByteString(_ bytes: UInt64) -> String {
        let value = Double(bytes)
        if value >= 1_000_000_000 {
            return String(format: "%.2f GB", value / 1_000_000_000)
        } else if value >= 1_000_000 {
            let mb = value / 1_000_000
            return mb >= 100 ? String(format: "%.0f MB", mb) : String(format: "%.2f MB", mb)
        } else if value >= 1_000 {
            return String(format: "%.1f KB", value / 1_000)
        } else {
            return "\(bytes) B"
        }
    }

    @MainActor
    public static func redactPath(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return L10n.t("未知", "Unknown") }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        // Also redact `/Users/<name>/` style prefixes if different from current home
        if path.hasPrefix("/Users/") {
            let parts = path.split(separator: "/", omittingEmptySubsequences: true)
            if parts.count >= 2 {
                let rest = parts.dropFirst(2).joined(separator: "/")
                return rest.isEmpty ? "~" : "~/\(rest)"
            }
        }
        return path
    }
}

// MARK: - Model Display Extensions

public extension TunnelState {
    var statusTone: StatusTone {
        switch self {
        case .connected:
            return .green
        case .stopped:
            return .gray
        case .notInstalled:
            return .gray
        case .activating, .needsExtensionApproval, .needsVPNPermission, .needsRestart:
            return .amber
        case .missingCredentials, .error:
            return .red
        }
    }

    var isCriticalAlert: Bool {
        switch self {
        case .notInstalled, .needsExtensionApproval, .needsVPNPermission, .needsRestart, .missingCredentials, .error:
            return true
        case .activating, .stopped, .connected:
            return false
        }
    }

    var isTransitioning: Bool {
        if case .activating = self { return true }
        return false
    }
}

public extension AppRule {
    @MainActor
    var displayPath: String {
        switch target {
        case .bundlePrefix(let bundlePath, _, _):
            return FormatHelpers.redactPath(bundlePath)
        case .executablePath(let path, _):
            return FormatHelpers.redactPath(path)
        case .signingIdentifier(let sig):
            return L10n.t("签名标识：\(sig)", "Signing ID: \(sig)")
        }
    }

    var iconLookupPath: String? {
        switch target {
        case .bundlePrefix(let bundlePath, _, _):
            return PathNormalizer.normalize(bundlePath, resolveSymlinks: false)
        case .executablePath(let path, _):
            return PathNormalizer.normalize(path, resolveSymlinks: false)
        case .signingIdentifier:
            return nil
        }
    }

    var bundleIdentifier: String? {
        switch target {
        case .bundlePrefix(_, let bid, _):
            return bid
        case .executablePath, .signingIdentifier:
            return nil
        }
    }

    var signingIdentifier: String? {
        switch target {
        case .bundlePrefix(_, _, let sig), .executablePath(_, let sig):
            return sig
        case .signingIdentifier(let sig):
            return sig
        }
    }
}

public extension ProxyProtocol {
    var displayName: String {
        switch self {
        case .socks5: return "SOCKS5"
        case .httpConnect: return "HTTP CONNECT"
        }
    }

    var shortName: String {
        switch self {
        case .socks5: return "SOCKS5"
        case .httpConnect: return "HTTP"
        }
    }
}

public extension FlowVerdict {
    var statusTone: StatusTone {
        switch self {
        case .relay: return .green
        case .passthrough: return .gray
        case .reject: return .red
        case .inspectSNI: return .purple
        }
    }
}

public extension ProbeStageStatus {
    var statusTone: StatusTone {
        switch self {
        case .passed: return .green
        case .failed: return .red
        case .skipped: return .gray
        }
    }

    var systemImage: String {
        switch self {
        case .passed: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        case .skipped: return "minus.circle"
        }
    }
}

public extension ConnectionAction {
    var statusTone: StatusTone {
        switch self {
        case .proxied: return .green
        case .systemDefault: return .gray
        case .rejected: return .amber
        case .failed: return .red
        }
    }
}

// MARK: - Native macOS Reusable Components

/// Renders the real macOS application icon via `NSWorkspace.shared.icon(forFile:)`,
/// gracefully falling back to a clean stylized SF Symbol badge when a preview/fake path isn't on disk.
public struct AppIconView: View {
    public let filePath: String?
    public var fallbackLabel: String?
    public var size: CGFloat

    public init(filePath: String?, fallbackLabel: String? = nil, size: CGFloat = 32) {
        self.filePath = filePath
        self.fallbackLabel = fallbackLabel
        self.size = size
    }

    public var body: some View {
        Group {
            if let nsImage = resolvedNSImage {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .fill(Color.accentColor.gradient)
                    if let initial = fallbackLabel?.trimmingCharacters(in: .whitespacesAndNewlines).first {
                        Text(String(initial).uppercased())
                            .font(.system(size: size * 0.46, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                    } else {
                        Image(systemName: "app.fill")
                            .font(.system(size: size * 0.5))
                            .foregroundStyle(.white)
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    }

    private var resolvedNSImage: NSImage? {
        guard let filePath, !filePath.isEmpty else { return nil }
        let expanded = PathNormalizer.normalize(filePath, resolveSymlinks: false)
        guard FileManager.default.fileExists(atPath: expanded) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: expanded)
        icon.size = NSSize(width: size * 2, height: size * 2)
        return icon
    }
}

/// Compact macOS status dot with optional gentle pulse for transitional states.
public struct StatusDot: View {
    public let tone: StatusTone
    public var size: CGFloat
    public var isPulsing: Bool

    @State private var pulse = false

    public init(tone: StatusTone, size: CGFloat = 8, isPulsing: Bool = false) {
        self.tone = tone
        self.size = size
        self.isPulsing = isPulsing
    }

    public init(state: TunnelState, size: CGFloat = 8) {
        self.tone = state.statusTone
        self.size = size
        self.isPulsing = state.isTransitioning
    }

    public var body: some View {
        Circle()
            .fill(tone.dotColor)
            .frame(width: size, height: size)
            .opacity(isPulsing ? (pulse ? 0.35 : 1.0) : 1.0)
            .animation(
                isPulsing ? .easeInOut(duration: 0.85).repeatForever(autoreverses: true) : .default,
                value: pulse
            )
            .onAppear {
                if isPulsing { pulse = true }
            }
            .onChange(of: isPulsing) { _, newValue in
                pulse = newValue
            }
    }
}

/// Native macOS status capsule / badge pill matching the prototype's semantic pills.
public struct StatusPill: View {
    public let text: String
    public let tone: StatusTone
    public var systemImage: String?
    public var compact: Bool

    public init(
        _ text: String,
        tone: StatusTone = .gray,
        systemImage: String? = nil,
        compact: Bool = false
    ) {
        self.text = text
        self.tone = tone
        self.systemImage = systemImage
        self.compact = compact
    }

    public var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: compact ? 10.5 : 11, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tone.foregroundColor)
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, compact ? 2 : 3)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(tone.backgroundColor)
        )
    }
}

/// Elevated native macOS surface card with optional header bar and subtle 1px separator stroke.
public struct SectionCard<HeaderTrailing: View, Content: View>: View {
    public let title: String?
    public let subtitle: String?
    private let headerTrailing: HeaderTrailing
    private let content: Content

    public init(
        title: String? = nil,
        subtitle: String? = nil,
        @ViewBuilder headerTrailing: () -> HeaderTrailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.headerTrailing = headerTrailing()
        self.content = content()
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let title {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        if let subtitle {
                            Text(subtitle)
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Spacer()
                    headerTrailing
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))

                Divider()
            }

            content
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 1)
        )
    }
}

public extension SectionCard where HeaderTrailing == EmptyView {
    init(
        title: String? = nil,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.init(title: title, subtitle: subtitle, headerTrailing: { EmptyView() }, content: content)
    }
}
