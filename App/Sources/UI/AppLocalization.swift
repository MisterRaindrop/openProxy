import Foundation
import Observation
import OpenProxyCore

// MARK: - App Language & Manager

public enum AppLanguage: String, Codable, Sendable, CaseIterable, Identifiable {
    case system
    case zhHans
    case en

    public var id: String { rawValue }

    @MainActor
    public var displayName: String {
        switch self {
        case .system:
            return L10n.t("跟随系统", "System Default")
        case .zhHans:
            return "简体中文"
        case .en:
            return "English"
        }
    }

    @MainActor
    public var pickerTitle: String {
        switch self {
        case .system:
            return L10n.t("跟随系统", "System")
        case .zhHans:
            return "简体中文"
        case .en:
            return "English"
        }
    }
}

@MainActor
@Observable
public final class LanguageManager {
    public static let shared = LanguageManager()

    private static let storageKey = "openproxy.appLanguage"

    public var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: Self.storageKey)
        }
    }

    private init() {
        if let raw = UserDefaults.standard.string(forKey: Self.storageKey),
           let stored = AppLanguage(rawValue: raw) {
            self.language = stored
        } else {
            self.language = .system
        }
    }

    public var isEnglish: Bool {
        switch language {
        case .en:
            return true
        case .zhHans:
            return false
        case .system:
            return Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") != true
        }
    }

    public var locale: Locale {
        Locale(identifier: isEnglish ? "en_US" : "zh_Hans_CN")
    }
}

// MARK: - Localization Helper

@MainActor
public enum L10n {
    public static func t(_ zh: String, _ en: String) -> String {
        LanguageManager.shared.isEnglish ? en : zh
    }

    public static var reconnect: String { t("重新连接", "Reconnect") }
    public static var proxyDisconnected: String { t("透明代理未连接", "Proxy Disconnected") }
    public static var reconnectHint: String {
        t("总开关已开启，但分流规则尚未生效。请重新连接透明代理。",
          "The master switch is on, but routing rules are inactive. Reconnect the proxy to apply them.")
    }
}

// MARK: - OpenProxyCore Model Localization Extensions

public extension TunnelState {
    @MainActor
    var localizedShortLabel: String {
        switch self {
        case .notInstalled:
            return L10n.t("未安装扩展", "Not Installed")
        case .needsExtensionApproval:
            return L10n.t("待系统批准扩展", "Approval Needed")
        case .needsVPNPermission:
            return L10n.t("待允许网络配置", "Permission Needed")
        case .activating:
            return L10n.t("激活中…", "Activating…")
        case .needsRestart:
            return L10n.t("需重启生效", "Restart Needed")
        case .stopped:
            return L10n.t("未连接", "Disconnected")
        case .connected:
            return L10n.t("运行中", "Running")
        case .missingCredentials:
            return L10n.t("缺少代理凭证", "Missing Credentials")
        case .error:
            return L10n.t("异常", "Error")
        }
    }

    @MainActor
    var localizedDetailedDescription: String {
        switch self {
        case .notInstalled:
            return L10n.t(
                "尚未安装系统透明代理扩展，当前不会接管任何应用流量。",
                "The transparent proxy system extension is not installed yet. No app traffic is being intercepted."
            )
        case .needsExtensionApproval:
            return L10n.t(
                "请在「系统设置 → 通用 → 登录项与扩展 → 网络扩展」中允许 OpenProxy 系统扩展。",
                "Allow the OpenProxy system extension in System Settings → General → Login Items & Extensions → Network Extensions."
            )
        case .needsVPNPermission:
            return L10n.t(
                "请在弹出的系统授权框中点击「允许」，以创建 OpenProxy 透明代理配置。",
                "Click Allow in the macOS prompt to create the OpenProxy transparent proxy configuration."
            )
        case .activating:
            return L10n.t(
                "正在与 macOS 系统网络扩展建立会话并同步分流规则…",
                "Connecting to the macOS network extension and syncing routing rules…"
            )
        case .needsRestart:
            return L10n.t(
                "系统扩展已更新或替换，需要重启 macOS 或重新激活以完成切换。",
                "The system extension was updated or replaced. Restart macOS or re-activate to finish switching."
            )
        case .stopped:
            return L10n.t("透明代理未运行，当前使用 macOS 默认网络路径。",
                          "The proxy is inactive. Apps use the default macOS network path.")
        case .connected(let appliedRevision, _):
            return L10n.t(
                "系统透明代理运行正常（已生效规则版本 r\(appliedRevision)）。",
                "System transparent proxy is running normally (applied rules revision r\(appliedRevision))."
            )
        case .missingCredentials(let proxyIDs):
            return L10n.t(
                "系统扩展内存中缺少 \(proxyIDs.count) 个代理的认证密码，相关连接将被拒绝；请重新保存代理配置。",
                "The system extension is missing in-memory passwords for \(proxyIDs.count) proxy/proxies; affected connections will fail until you re-save the proxy."
            )
        case .error(let message):
            return L10n.t(
                "系统扩展异常：\(message)",
                "System extension error: \(message)"
            )
        }
    }

    @MainActor
    var detailedDescription: String {
        localizedDetailedDescription
    }
}

public extension ProxyFailureReason {
    @MainActor
    var localizedSummary: String {
        switch self {
        case .missingCredentials:
            return L10n.t(
                "缺少代理认证凭证，请确保 OpenProxy 主程序正在运行",
                "Missing proxy credentials. Make sure the OpenProxy app is running."
            )
        case .missingProxyReference:
            return L10n.t(
                "规则引用的上游代理不存在",
                "The upstream proxy referenced by this rule does not exist."
            )
        case .plaintextRemoteAuthNotAllowed:
            return L10n.t(
                "未允许向非本机代理发送明文认证信息",
                "Plaintext authentication to non-loopback proxies is not allowed."
            )
        case .proxyUnreachable:
            return L10n.t(
                "无法连接到上游代理服务器",
                "Unable to connect to the upstream proxy server."
            )
        case .proxyAuthFailed:
            return L10n.t(
                "上游代理认证失败，请检查用户名与密码",
                "Upstream proxy authentication failed. Check the username and password."
            )
        case .proxyHandshakeTimeout:
            return L10n.t(
                "上游代理握手超时",
                "Upstream proxy handshake timed out."
            )
        case .proxyProtocolError:
            return L10n.t(
                "上游代理协议响应异常",
                "Unexpected upstream proxy protocol response."
            )
        case .upstreamRejectedTarget:
            return L10n.t(
                "上游代理拒绝连接到目标主机",
                "The upstream proxy rejected the connection to the destination host."
            )
        case .missingDialTarget:
            return L10n.t(
                "无法解析连接目标地址",
                "Unable to resolve the connection destination."
            )
        case .fakeIPWithoutHostname:
            return L10n.t(
                "目标为 Fake-IP（198.18.0.0/15）且无域名，可能与其他代理工具冲突",
                "Destination is a Fake-IP (198.18.0.0/15) without a hostname, possibly conflicting with another proxy tool."
            )
        case .concurrencyLimitExceeded:
            return L10n.t(
                "达到并发握手或活跃连接上限",
                "Concurrent handshake or active flow limit exceeded."
            )
        case .rateLimitCircuitBroken:
            return L10n.t(
                "短时间建连频率异常，已触发防回环限流",
                "Abnormal connection rate detected; anti-loop circuit breaker triggered."
            )
        case .providerStopping:
            return L10n.t(
                "透明代理正在停止",
                "The transparent proxy is stopping."
            )
        case .flowClosedUnexpectedly:
            return L10n.t(
                "连接异常中断",
                "Connection closed unexpectedly."
            )
        case .rejectedByRule:
            return L10n.t(
                "已按规则拦截该连接",
                "Connection blocked by rule."
            )
        case .udpUnsupportedByHTTPProxy:
            return L10n.t(
                "HTTP CONNECT 代理不支持 UDP，请切换为 SOCKS5 代理或改用「仅 TCP」",
                "HTTP CONNECT proxies do not support UDP. Switch to a SOCKS5 proxy or use TCP Only."
            )
        case .udpAssociateFailed:
            return L10n.t(
                "SOCKS5 UDP ASSOCIATE 握手或中继失败",
                "SOCKS5 UDP ASSOCIATE handshake or relay failed."
            )
        case .udpBlockedForQUICFallback:
            return L10n.t(
                "已按 QUIC → TCP 策略阻断 UDP 443，促使客户端回落 TCP",
                "Blocked UDP 443 under QUIC → TCP policy so the client falls back to TCP."
            )
        case .proxyQuotaExceeded:
            return L10n.t(
                "代理已达到本月流量上限，已自动熔断（未切换备用代理或直连）",
                "Proxy reached its monthly traffic quota and was automatically blocked (no failover or direct fallback)."
            )
        }
    }
}

public extension BypassReason {
    @MainActor
    var localizedDescription: String {
        switch self {
        case .masterDisabled:
            return L10n.t("总开关已关闭，保持系统默认路径", "Master switch is off; using system default path.")
        case .selfProcess:
            return L10n.t("OpenProxy 自身进程流量自动绕过", "OpenProxy's own process traffic is bypassed automatically.")
        case .registeredLocalProxyProcess:
            return L10n.t("已注册的本机上游代理进程自动防回环绕过", "Registered local proxy process is bypassed to prevent loops.")
        case .upstreamProxyEndpoint:
            return L10n.t("目标为上游代理服务器地址，自动绕过防回环", "Destination matches an upstream proxy endpoint; bypassed to prevent loops.")
        case .differentOwnerUID:
            return L10n.t("属于其他登录用户会话，保持系统默认路径", "Flow belongs to another user UID; using system default path.")
        case .unresolvedIdentity:
            return L10n.t("无法识别来源进程，按安全策略回退系统默认路径", "Process identity unresolved; safely falling back to system default path.")
        case .loopbackDestination:
            return L10n.t("目标为本机回环地址，已按绕过策略直连", "Loopback destination bypassed by scope policy.")
        case .linkLocalDestination:
            return L10n.t("目标为链路本地地址，已按绕过策略直连", "Link-local destination bypassed by scope policy.")
        case .privateLANDestination:
            return L10n.t("目标为局域网私网地址，已按绕过策略直连", "Private LAN destination bypassed by scope policy.")
        case .tailscaleDestination:
            return L10n.t("目标为 Tailscale / CGNAT 网段，已按绕过策略直连", "Tailscale / CGNAT destination bypassed by scope policy.")
        case .multicastOrBroadcast:
            return L10n.t("目标为组播或广播地址，已按绕过策略直连", "Multicast or broadcast destination bypassed by scope policy.")
        case .udpNotManagedInP0:
            return L10n.t("该应用未启用 UDP 代理策略，UDP 保持系统默认路径", "UDP is not managed for this app; staying on system default path.")
        case .explicitSystemDefaultRule:
            return L10n.t("命中规则明确指定「系统默认路径」", "Matched rule explicitly routes to System Default.")
        case .noMatchingRule:
            return L10n.t("未命中任何已启用的应用或域名规则，保持系统默认路径", "No enabled app or domain rule matched; using system default path.")
        }
    }
}

public extension ProtocolPolicy {
    @MainActor
    var displayName: String {
        switch self {
        case .tcpOnly:
            return L10n.t("仅 TCP", "TCP Only")
        case .tcpAndUDP:
            return "TCP + UDP (SOCKS5)"
        case .blockUDP443:
            return L10n.t("QUIC → TCP (阻断 UDP 443)", "QUIC → TCP (Block UDP 443)")
        }
    }

    @MainActor
    var shortBadgeLabel: String {
        switch self {
        case .tcpOnly:
            return L10n.t("仅 TCP", "TCP Only")
        case .tcpAndUDP:
            return "TCP+UDP"
        case .blockUDP443:
            return "QUIC→TCP"
        }
    }

    @MainActor
    var summaryDescription: String {
        switch self {
        case .tcpOnly:
            return L10n.t(
                "仅接管该应用的 TCP 连接，UDP 保持系统默认路径",
                "Proxies TCP connections only; UDP stays on macOS system default path"
            )
        case .tcpAndUDP:
            return L10n.t(
                "接管 TCP 并通过 SOCKS5 UDP ASSOCIATE 中继 UDP 流量",
                "Proxies TCP and relays UDP traffic via SOCKS5 UDP ASSOCIATE"
            )
        case .blockUDP443:
            return L10n.t(
                "TCP 走代理并阻断 UDP 443，促使浏览器/客户端回落至 TCP",
                "Proxies TCP and blocks UDP 443 so browsers/clients fall back to TCP"
            )
        }
    }
}

public extension RuleTransportFilter {
    @MainActor
    var displayName: String {
        switch self {
        case .any:
            return L10n.t("全部 (TCP + UDP)", "All (TCP + UDP)")
        case .tcp:
            return L10n.t("仅 TCP", "TCP Only")
        case .udp:
            return L10n.t("仅 UDP", "UDP Only")
        }
    }

    var shortLabel: String {
        switch self {
        case .any: return "ALL"
        case .tcp: return "TCP"
        case .udp: return "UDP"
        }
    }
}

public extension DestinationScope {
    @MainActor
    var displayName: String {
        switch self {
        case .loopback:
            return L10n.t("本机回环", "Loopback")
        case .linkLocal:
            return L10n.t("链路本地", "Link-Local")
        case .privateLAN:
            return L10n.t("局域网私网", "Private LAN")
        case .tailscaleCGNAT:
            return "Tailscale / CGNAT"
        case .multicastOrBroadcast:
            return L10n.t("组播 / 广播", "Multicast / Broadcast")
        case .fakeIP:
            return "Fake-IP (198.18/15)"
        case .publicInternet:
            return L10n.t("公网目标", "Public Internet")
        }
    }
}

public extension FlowVerdict {
    @MainActor
    var displayLabel: String {
        switch self {
        case .relay:
            return L10n.t("走代理", "Proxied")
        case .passthrough:
            return L10n.t("系统默认路径", "System Default")
        case .reject:
            return L10n.t("拦截", "Blocked")
        case .inspectSNI:
            return L10n.t("TLS SNI 探测", "TLS SNI Peek")
        }
    }
}

public extension ProbeExecutorSource {
    @MainActor
    var displayLabel: String {
        switch self {
        case .appProcess:
            return L10n.t("App 进程", "App Process")
        case .systemExtension:
            return L10n.t("系统扩展", "System Extension")
        case .standaloneTool:
            return L10n.t("独立探测工具", "Standalone Tool")
        }
    }
}

public extension ProbeStageStatus {
    @MainActor
    var displayLabel: String {
        switch self {
        case .passed:
            return L10n.t("通过", "Passed")
        case .failed:
            return L10n.t("失败", "Failed")
        case .skipped:
            return L10n.t("跳过", "Skipped")
        }
    }
}

public extension ConnectionAction {
    @MainActor
    var displayLabel: String {
        switch self {
        case .proxied:
            return L10n.t("走代理", "Proxied")
        case .systemDefault:
            return L10n.t("系统默认", "System Default")
        case .rejected:
            return L10n.t("已拦截", "Blocked")
        case .failed:
            return L10n.t("失败", "Failed")
        }
    }
}

public extension TrafficDisplayMode {
    @MainActor
    var displayName: String {
        switch self {
        case .both:
            return L10n.t("总流量 + 上下行", "Total + Up/Down")
        case .totalOnly:
            return L10n.t("仅总流量", "Total Only")
        case .splitOnly:
            return L10n.t("仅上下行", "Up/Down Only")
        }
    }

    @MainActor
    var shortLabel: String {
        switch self {
        case .both:
            return L10n.t("总流量+上下行", "Total + Split")
        case .totalOnly:
            return L10n.t("仅总流量", "Total")
        case .splitOnly:
            return L10n.t("仅上下行", "Up/Down")
        }
    }
}

public extension TrafficQuotaDirection {
    @MainActor
    var displayName: String {
        switch self {
        case .total:
            return L10n.t("总流量（上行+下行）", "Total (Up + Down)")
        case .downloadOnly:
            return L10n.t("仅下行（云出站计费）", "Download Only (Cloud Egress)")
        }
    }

    @MainActor
    var shortBadgeLabel: String {
        switch self {
        case .total:
            return L10n.t("总流量口径", "Total Quota")
        case .downloadOnly:
            return L10n.t("仅下行口径", "Download Quota")
        }
    }
}

public extension QuotaExceededAction {
    @MainActor
    var displayName: String {
        switch self {
        case .blockProxy:
            return L10n.t("仅熔断该代理（不切换备用代理）", "Block Proxy Only (No Failover)")
        case .blockAndStopSSH:
            return L10n.t("熔断该代理并断开托管隧道（SSH / Hy2 / VLESS）", "Block Proxy & Stop Managed Tunnel")
        }
    }

    @MainActor
    var shortSummary: String {
        switch self {
        case .blockProxy:
            return L10n.t("仅熔断代理（不切备用）", "Block proxy only (no failover)")
        case .blockAndStopSSH:
            return L10n.t("熔断并断开托管隧道（不切备用）", "Block & stop tunnel (no failover)")
        }
    }
}
