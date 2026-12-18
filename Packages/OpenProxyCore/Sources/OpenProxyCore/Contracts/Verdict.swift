import Foundation

public enum BypassReason: String, Codable, Sendable, Equatable, Hashable {
    case masterDisabled
    case selfProcess
    case registeredLocalProxyProcess
    case upstreamProxyEndpoint
    case differentOwnerUID
    case unresolvedIdentity
    case loopbackDestination
    case linkLocalDestination
    case privateLANDestination
    case tailscaleDestination
    case multicastOrBroadcast
    case udpNotManagedInP0
    case explicitSystemDefaultRule
    case noMatchingRule
}

public enum ProxyFailureReason: String, Codable, Sendable, Equatable, Hashable, Error {
    case missingCredentials
    case missingProxyReference
    case plaintextRemoteAuthNotAllowed
    case proxyUnreachable
    case proxyAuthFailed
    case proxyHandshakeTimeout
    case proxyProtocolError
    case upstreamRejectedTarget
    case missingDialTarget
    case fakeIPWithoutHostname
    case concurrencyLimitExceeded
    case rateLimitCircuitBroken
    case proxyQuotaExceeded
    case providerStopping
    case flowClosedUnexpectedly
    case rejectedByRule
    case udpUnsupportedByHTTPProxy
    case udpAssociateFailed
    case udpBlockedForQUICFallback

    /// Canonical POSIX errno mapped to `NEAppProxyFlowError` / close error behavior.
    public var posixErrorCode: Int32 {
        switch self {
        case .rejectedByRule, .plaintextRemoteAuthNotAllowed, .udpBlockedForQUICFallback:
            return ECONNREFUSED
        case .missingCredentials, .proxyAuthFailed:
            return EACCES
        case .proxyHandshakeTimeout:
            return ETIMEDOUT
        case .proxyUnreachable, .missingProxyReference, .providerStopping:
            return ENETUNREACH
        case .upstreamRejectedTarget, .fakeIPWithoutHostname, .missingDialTarget:
            return EHOSTUNREACH
        case .concurrencyLimitExceeded, .rateLimitCircuitBroken:
            return EAGAIN
        case .proxyQuotaExceeded:
            return EDQUOT
        case .proxyProtocolError, .flowClosedUnexpectedly, .udpAssociateFailed:
            return ECONNRESET
        case .udpUnsupportedByHTTPProxy:
            return EPROTONOSUPPORT
        }
    }

    public var userFacingSummary: String {
        switch self {
        case .missingCredentials:
            return "缺少代理认证凭证，请确保 OpenProxy 主程序正在运行"
        case .missingProxyReference:
            return "规则引用的上游代理不存在"
        case .plaintextRemoteAuthNotAllowed:
            return "未允许向非本机代理发送明文认证信息"
        case .proxyUnreachable:
            return "无法连接到上游代理服务器"
        case .proxyAuthFailed:
            return "上游代理认证失败，请检查用户名与密码"
        case .proxyHandshakeTimeout:
            return "上游代理握手超时"
        case .proxyProtocolError:
            return "上游代理协议响应异常"
        case .upstreamRejectedTarget:
            return "上游代理拒绝连接到目标主机"
        case .missingDialTarget:
            return "无法解析连接目标地址"
        case .fakeIPWithoutHostname:
            return "目标为 Fake-IP（198.18.0.0/15）且无域名，可能与其他代理工具冲突"
        case .concurrencyLimitExceeded:
            return "达到并发握手或活跃连接上限"
        case .rateLimitCircuitBroken:
            return "短时间建连频率异常，已触发防回环限流"
        case .proxyQuotaExceeded:
            return "代理已达到本月流量上限，已自动熔断"
        case .providerStopping:
            return "透明代理正在停止"
        case .flowClosedUnexpectedly:
            return "连接异常中断"
        case .rejectedByRule:
            return "已按规则拦截该连接"
        case .udpUnsupportedByHTTPProxy:
            return "HTTP CONNECT 代理不支持 UDP，请切换为 SOCKS5 代理或改用「仅 TCP」"
        case .udpAssociateFailed:
            return "SOCKS5 UDP ASSOCIATE 握手或中继失败"
        case .udpBlockedForQUICFallback:
            return "已按 QUIC → TCP 策略阻断 UDP 443，促使客户端回落 TCP"
        }
    }
}

/// Frozen synchronous verdict returned by `RuleMatcher` inside `handleNewFlow`.
public enum FlowVerdict: Codable, Sendable, Equatable, Hashable {
    /// `handleNewFlow` returns `false` immediately; flow stays on macOS system default path.
    case passthrough(BypassReason)
    /// `handleNewFlow` returns `true`, then closes both sides with error.
    case reject(RuleID, ProxyFailureReason)
    /// `handleNewFlow` returns `true`, performs upstream handshake first, then opens & relays flow.
    case relay(ProxyID, RuleID)
    /// `remoteHostname` is nil on TCP while domain rules apply to this app; accept flow,
    /// peek bounded ClientHello SNI / HTTP Host bytes without decrypting, and re-evaluate.
    case inspectSNI(fallbackOutlet: Outlet, appRuleID: RuleID?)
}

public struct MatchDecision: Codable, Sendable, Equatable {
    public let verdict: FlowVerdict
    public let matchedRuleName: String?
    public let explanation: String

    public init(verdict: FlowVerdict, matchedRuleName: String? = nil, explanation: String) {
        self.verdict = verdict
        self.matchedRuleName = matchedRuleName
        self.explanation = explanation
    }
}
