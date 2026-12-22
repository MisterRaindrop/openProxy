# OpenProxy Architecture

OpenProxy separates pure routing/protocol logic, the native macOS UI, and the privileged Network Extension into three cleanly decoupled layers.

## Component Overview

```text
┌──────────────────────────────────────────────────────────────────────┐
│  OpenProxy.app (User Session)                                        │
│  - SwiftUI Views (Apps, Proxies, Rules, Connections, Settings)       │
│  - MenuBarExtra + AppViewModel                                       │
│  - KeychainCredentialStore (User Data Protection Keychain)           │
│  - ConfigStore (~/Library/Application Support/OpenProxy/routing.json)│
│  - SystemExtensionManager & TunnelController                         │
└───────────────────────┬──────────────────────────────────────────────┘
                        │  startVPNTunnel(options:) + sendProviderMessage
                        │  (Versioned IPCEnvelope; credentials in memory only)
                        ▼
┌──────────────────────────────────────────────────────────────────────┐
│  OpenProxyExtension.systemextension (Root NETransparentProxyProvider)│
│  - ProcessIdentityResolver (audit_token + proc_pidpath_audittoken)   │
│  - RuntimeSnapshotStore (atomic routing & credential snapshots)      │
│  - TransparentProxyProvider (dynamic TCP / TCP+UDP rules)            │
│  - FlowRegistry & UDPFlowRelay (SOCKS5 UDP ASSOCIATE + 120s idle GC) │
└───────────────────────┬──────────────────────────────────────────────┘
                        │  Both targets depend on
                        ▼
┌──────────────────────────────────────────────────────────────────────┐
│  Packages/OpenProxyCore (Pure Swift 6 Library, macOS 15+)            │
│  - Contracts: RoutingConfig, AppRule, DomainRule, IPCEnvelope        │
│  - Rules: DestinationClassifier, HardBypassFilter, TLSSNIExtractor,  │
│           RuleMatcher, DryRunEvaluator                               │
│  - Protocols: HTTPConnectClient, SOCKS5TCPClient, SOCKS5UDPClient,   │
│               TCPRelayEngine, FailoverConnector, ProxyProbeService   │
│  - Storage & Diagnostics: ConfigCodec, ConnectionLogBuffer           │
└──────────────────────────────────────────────────────────────────────┘
```

## Routing & Evaluation Precedence

For every outbound flow delivered to `TransparentProxyProvider`:

1. **Hard Bypass Filter (`HardBypassFilter`)**
   - Flows belonging to OpenProxy itself (app or system extension) or registered local proxy processes return `false` immediately.
   - Loopback (`127.0.0.0/8`, `::1`), link-local, multicast, unspecified addresses, and configured upstream proxy endpoints return `false` immediately.
   - RFC 1918 private networks and Tailscale CGNAT (`100.64.0.0/10`) return `false` when enabled in `DestinationScopePolicy` (enabled by default).
   - Processes belonging to a different UID than `config.ownerUID` or whose identity cannot be resolved return `false` under the default `.passthrough` policy.

2. **Ordered Domain / IP / Port Rules (`DomainRule`)**
   - Evaluated top-to-bottom. A rule matches when:
     - `appRuleIDs` is empty (global rule) or contains the matched `AppRule.id` (supports binding one or multiple applications),
     - `ports` is empty or contains the destination port,
     - `transport` is `.any` or matches `.tcp` / `.udp`, and
     - `hostPatterns` matches the destination hostname, SNI, or IP/CIDR.
   - **Zero-Decryption SNI Inspection**: When a TCP flow has no `remoteHostname` yet an enabled domain rule with hostname patterns could apply, the provider accepts the flow and peeks at most 4 KiB within 2 seconds (`FirstPacketStream`) to extract a plaintext TLS ClientHello SNI or HTTP `Host` header, re-evaluates rules, and replays the exact original bytes to the chosen upstream.

3. **Per-App Rules (`AppRule`)**
   - If no domain rule matched, the process is matched against enabled app rules by normalized `.app` bundle prefix (covering helper subprocesses inside the bundle), exact executable path (for standalone CLI binaries), or code-signing identifier.
   - Per-app protocol policies:
     - `tcpOnly`: only TCP flows are handled; UDP returns `false`.
     - `tcpAndUDP`: TCP and UDP are relayed through the assigned SOCKS5 proxy (`UDP ASSOCIATE`).
     - `blockUDP443`: TCP is proxied while UDP port 443 is rejected to encourage QUIC-to-TCP fallback.

4. **Default Fallback**
   - Unmatched flows return `false` to macOS so unmodified traffic stays on the system default path.

## Dynamic UDP Admission

To avoid touching unrelated UDP traffic (such as local discovery or VoIP apps) when UDP routing is unused:

- `TransparentProxyProvider` installs only a TCP `NENetworkRule` when `config.hasAnyEnabledUDPRule == false`.
- When any enabled app uses `tcpAndUDP` / `blockUDP443`, OR any enabled domain rule with `transport == .udp || .any` routes to `.proxy` or `.block`, the provider dynamically installs both TCP and UDP rules.

## Key Security & Lifecycle Invariants

- **App-Owned Tunnel Lifecycle**: Quitting `OpenProxy.app` stops the transparent proxy tunnel (`applicationShouldTerminate` with timeout + synchronous fallback in `applicationWillTerminate`).
- **Root Extension vs. User Keychain**: Because `NETransparentProxyProvider` runs as root while the host app runs as the logged-in user, passwords are stored in the user's Data Protection Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) and passed into the extension strictly in memory via `startVPNTunnel(options:)` / `sendProviderMessage`.
- **Fail-Closed Intercepted Flows**: Once a flow is intercepted for a proxy rule, upstream connection/authentication failures close the flow and record a diagnostic event instead of silently falling back to a direct connection.
- **Pre-Payload Failover Only**: If a proxy has a `fallbackProxyID`, `FailoverConnector` attempts the backup proxy at most once and only if the primary fails during dial or proxy handshake—never after application bytes have been transmitted.
- **Bounded Memory Diagnostics**: Active flows (`FlowRegistry`) and historical events (`ConnectionLogBuffer`) live solely in bounded memory buffers and are never persisted to disk.
