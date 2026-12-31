# Changelog

All notable changes to OpenProxy will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.2.4] - 2026-12-31

### Fixed
- **Disconnected Status Clarity & One-Click Reconnect**: Fixed a split-brain UI bug where an unexpected transparent-proxy disconnect with the master switch enabled was displayed as “Paused” (`已暂停`). Both the main window and Menu Bar popover now clearly report **Disconnected (`未连接`)** and provide a one-click **Reconnect (`重新连接`)** action, while preserving distinct **Paused** and **Awaiting App Proxy** states.
- **Rule Synchronization Races**: Serialized rule synchronization with a stop-aware queue (`TunnelRuleSyncQueue`), checked live controller state before syncing, skipped redundant `applyConfig` calls when startup already applied the latest revision, retried once on transient disconnect races, and ensured `.missingCredentials` still syncs newer revisions.
- **Bounded Auto-Recovery**: Added bounded automatic reconnection (1.5 s delay, up to 2 attempts per rolling 60 s window, with bounded busy deferral and reassertion-failure tracking across `.connected → .activating → .stopped`) that automatically cancels on intentional pause or quit.

## [0.2.3] - 2026-12-29

### Added
- **Keep Mac Awake (Prevent Idle Sleep)** — Added a “Keep Mac Awake” toggle in Settings and a quick toggle with a status indicator in the Menu Bar popover. IOKit’s `kIOPMAssertionTypePreventUserIdleSystemSleep` keeps the Mac awake while allowing the display to turn off normally. With optional auto-pause enabled, Keep Mac Awake pauses on low battery (≤ 20%) and resumes automatically on AC power. OpenProxy releases the assertion synchronously on quit. A guidance panel explains `pmset` options for closed-lid use.

## [0.2.2] - 2026-12-21

### Added
- **Multi-Application Scope for Domain Rules**: Each domain rule can now target all applications (global) or any subset of configured applications (`appRuleIDs: [RuleID]`), with full backward compatibility for legacy single-`appRuleID` configs.
- **Multi-Select Rule Editor & Import Binding**: Added a multi-select application checklist (with Select All / Clear controls and selected-count badge) in the Domain Rule editor, summarized multi-app badges with tooltips in the rules list, and multi-app selection in the Rule Pack import sheet.
- **Portable Rule Pack `appScopes` Support**: Extended `openproxy-rules` v1 JSON export/import to support `appScopes: [...]` alongside legacy single `appScope`, with order-independent scope matching in `DomainRuleMergePlanner`.

## [0.2.1] - 2026-12-21

### Added
- **Portable Domain Rule Pack Import & Export (`openproxy-rules` v1)**: Import routing rules from local `.json` files or clipboard (with automatic Markdown code-fence stripping and an optional neutral AI schema prompt template) and export current domain rules as portable JSON without local UUIDs, credentials, or raw proxy hostnames (emitted as anonymous aliases such as `proxy-1`).
- **Safe Preview, Scope Preservation & Conflict Policies**: Preserves portable per-rule app scopes on export/re-import, requires explicit local binding for unknown/ambiguous outlets or app scopes, warns on catch-all `/0` CIDRs, checks config revision/active profile consistency before committing, and supports `Add as New` (default), `Merge Compatible`, and `Replace Same-Name` modes.

### Security & Hardening
- Validate all imported and manually edited domain/wildcard/CIDR patterns with `DomainPatternMatcher.isValidPattern`, rejecting control characters, NUL bytes, bare `*`, and malformed prefixes.
- Enforce bounded file reading (`BoundedFileReader`) before loading rule packs (512 KiB) or full configs (2 MiB) into memory, and run rule-pack file reading and JSON parsing off the main thread.
- Remove third-party default SNI values and neutralize UI placeholders, labels, and test samples to RFC 2606 / RFC 5737 examples.
- Sweep stale ephemeral `openproxy-singbox-*.json` temporary configs on startup after unclean exits, and render the sidebar version dynamically from `CFBundleShortVersionString`.

## [0.2.0] - 2026-12-18

### Added
- **Native Managed Tunnels**: Built-in supervision for **SSH Tunnels** (`/usr/bin/ssh -N -D`), **Hysteria 2 (QUIC/UDP)**, and **VLESS + REALITY (TLS 1.3)** via `sing-box`, with automatic reconnect, macOS wake recovery, categorized diagnostics, and synchronous termination on app quit.
- **Per-Proxy Monthly Traffic Accounting & Hard Quota Circuit Breaker**: Real-time TCP/UDP byte metering in the System Extension, persistent monthly ledger (`traffic-ledger.json`) with per-app traffic breakdown, customizable traffic display mode (`Total + Up/Down`, `Total Only`, `Up/Down Only`), per-proxy `Total` or `Download Only` quota counting, reset day (`1–28`), 80%/95% warnings, period bypass, and strict Fail-Closed (`EDQUOT`) in-flight abort with optional automatic managed-tunnel stop.
- **Menu Bar Resident Mode & Extension Auto-Upgrade**: Hide main window to Menu Bar on close by default, prominent "Open OpenProxy" action, and automatic in-place System Extension version upgrades when app build version increments.
- **CLI & Privacy-Redacted Export**: Added `openproxy-cli traffic-stats`, `openproxy-cli export-redacted`, `openproxy_export_redacted` MCP tool, and separate "Export Redacted JSON" vs "Export Migration Backup" UI actions.

### Security
- Store Hysteria 2 passwords and VLESS+REALITY secrets strictly in macOS Keychain with automatic migration of legacy plaintext fields; strip managed tunnel secrets and inactive Wi-Fi profiles/SSIDs before sending configuration to `NETransparentProxyManager.providerConfiguration` or IPC.
- Enforce TLS certificate verification by default for Hysteria 2 (`insecureSkipVerify = false`) with explicit warning when disabled.
- Block silent Keychain secret reuse when a managed tunnel's server host, port, or protocol changes.
- Enforce atomic `0o600` persistence for `routing.json` and `traffic-ledger.json`, redact home directory prefixes across ledger keys and paths, and strictly redact clipboard diagnostics and MCP exports.
- Scope dynamic upstream anti-loop bypass to exact resolved `(IP, port)` pairs and verify backup proxy quota immediately before failover dialing.

## [0.1.0] - 2026-12-17

### Added
- Native macOS 15+ SwiftUI application and `NETransparentProxyProvider` System Extension.
- Per-app transparent routing with whole-window `.app` drag-and-drop, running/installed app discovery, standalone CLI binary support, and polite relaunch helper.
- Multi-proxy management for `SOCKS5` and `HTTP CONNECT` upstreams with default outlet selection, pre-payload failover proxy, macOS Keychain password storage, and remote plaintext authentication confirmation.
- Ordered domain, wildcard, IP/CIDR, and port rules with zero-decryption TLS ClientHello SNI and HTTP `Host` peeking, plus an offline Dry-Run evaluator.
- Per-app protocol policies (`TCP Only`, `TCP + UDP` via SOCKS5 `UDP ASSOCIATE`, and `QUIC → TCP` blocking UDP 443).
- Real-time active flow and bounded in-memory connection history viewer with rule-match/failure inspection and one-click rule creation.
- Routing profiles, menu bar popover controls, Launch at Login (`SMAppService`), bilingual UI (`English` / `简体中文` / `Follow System`), credential-stripped JSON config export/import, and Emergency Stop.
- Read-only CLI and stdio JSON-RPC 2.0 MCP server (`Tools/openproxy-cli`) and standalone TCP/SOCKS5-UDP diagnostic tool (`Tools/openproxy-probe`).

### Security
- Strip `credentialKey` references and reset `allowPlaintextRemoteAuth` consent on configuration import, with a 2 MiB import size cap.
- Clear prior remote plaintext consent and avoid silent Keychain credential reuse when editing a proxy's host, port, or protocol.
- Enforce strict loopback IP/hostname validation (`127.0.0.0/8`, `::1`, `localhost`) and a 2 MiB IPC payload cap in `TransparentProxyProvider`.
- Restrict `--preview-fake` UI preview mode to `DEBUG` builds only.
