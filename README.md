<div align="center">

<img src="App/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="96" height="96" alt="OpenProxy Icon" />

# OpenProxy

**Per-app transparent proxy routing for macOS — without touching the rest of your network.**

[![macOS 15+](https://img.shields.io/badge/macOS-15.0%2B-000000?style=flat-square&logo=apple&logoColor=white)](#requirements)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](#requirements)
[![Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-2563EB?style=flat-square)](LICENSE)
[![CI](https://img.shields.io/github/actions/workflow/status/MisterRaindrop/openProxy/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/MisterRaindrop/openProxy/actions/workflows/ci.yml)

<br />

<img src="docs/assets/screenshot-apps.png" width="840" alt="OpenProxy Apps view on macOS" />

</div>

**OpenProxy** is an open-source macOS app built with Swift 6, SwiftUI, and `NETransparentProxyProvider`. Drop an `.app` bundle or CLI binary into OpenProxy, route through `SOCKS5`, `HTTP CONNECT`, or built-in managed **SSH**, **Hysteria 2 (UDP)**, and **VLESS + REALITY (TCP)** tunnels with per-proxy monthly traffic quotas, and keep every other app—including Tailscale, corporate VPNs, and local dev servers—on macOS's default network path.

> [!NOTE]
> OpenProxy is a **local application-level router**, not a proxy provider or VPN kill-switch. It never modifies macOS system proxy settings, never installs a TUN interface or root CA certificate, never decrypts HTTPS traffic, and never persists observed connection history, visited domains, URLs, or destination IPs to disk (only your explicitly configured routing rules and proxy settings are stored locally in `routing.json`).

---

## Features

- **Drag-and-drop per-app routing** — Drop any `.app` bundle (including apps outside `/Applications` or in hidden folders), pick from running/installed apps, or add standalone CLI binaries (`curl`, `git`, `ssh`). Helper subprocesses inside an app bundle are matched automatically.
- **Multiple upstreams, managed tunnels & failover** — Route different apps or websites through `SOCKS5`, `HTTP CONNECT`, or built-in managed tunnels: **SSH Tunnel** (`/usr/bin/ssh -N -D`), **Hysteria 2 (QUIC/UDP)**, and **VLESS + REALITY (TLS 1.3)** supervised via `sing-box` with auto-reconnect, macOS wake recovery, port-scoped anti-loop bypass, and clean shutdown on app quit. Optionally assign a backup proxy attempted once only on primary dial/handshake failure before payload transfer (never on quota block).
- **Per-proxy monthly traffic accounting & hard quota circuit breaker** — Track real-time up/down byte totals and per-app traffic breakdowns per proxy (decimal SI units, customizable display mode in Settings: `Total + Up/Down`, `Total Only`, or `Up/Down Only`). Configure per-proxy monthly limits (`Total` or `Download Only` for cloud egress tiers), reset day (`1–28`), 80%/95% warnings, and temporary period bypass. Exceeding a quota enforces **strict Fail-Closed** blocking (`EDQUOT` immediate in-flight abort, no failover, no direct fallback) and can automatically stop the managed SSH or `sing-box` tunnel.
- **Per-site browser routing & portable JSON rule packs** — Evaluate ordered domain, wildcard (`*.example.com`), IP/CIDR, and port rules using `remoteHostname` and bounded (2 s / 4 KiB) plaintext TLS ClientHello SNI & HTTP `Host` peeking with raw byte replay. Import and export portable `openproxy-rules` v1 JSON rule packs (≤ 512 KiB, ≤ 200 rules) from files or clipboard with strict pattern validation, explicit local proxy/app-scope binding, conflict policies (`Add as New`, `Merge Compatible`, `Replace Same-Name`), and a built-in schema prompt template for generating rules with any AI assistant.
- **Per-app protocol policies** — Leave UDP untouched by default (`TCP Only`), enable `TCP + UDP` via SOCKS5 `UDP ASSOCIATE` per app, or choose `QUIC → TCP` to reject UDP 443 and encourage clean TCP fallback.
- **Live flow inspector & offline Dry-Run** — Watch active flows and bounded in-memory history, inspect exact rule matches and upstream errors, copy privacy-redacted diagnostics for bug reports, create rules in one click, and preview routing decisions offline without opening connections.
- **Native macOS UX + CLI & MCP** — Menu Bar resident mode (hide on window close), routing profiles, automatic in-place System Extension version upgrade, Launch at Login, live **English / 简体中文** language switching, a read-only CLI (`traffic-stats`, `export-redacted`), and a read-only stdio MCP server (with privacy-redacted export tools).

---

## Architecture

Unselected flows return immediately (`handleNewFlow -> false`) to macOS, while matched flows are routed by the privileged System Extension using credentials held strictly in memory:

```mermaid
flowchart LR
    APP["OpenProxy.app<br/>SwiftUI · Keychain · Managed Tunnels"] -. "Redacted Config + In-Memory Secrets" .-> EXT

    subgraph EXT_BOX["macOS Network Extension"]
        EXT["OpenProxyExtension<br/>NETransparentProxyProvider<br/>Metering & Quota Circuit Breaker"]
    end

    A1["Selected Apps & CLI"] --> EXT
    A2["Browser (SNI Rules)"] --> EXT
    A3["All Other Apps"] -. "Passthrough" .-> NET["macOS Default Network"]

    EXT -->|"App / Domain Rule"| P1["Upstream Proxy (SOCKS5 / HTTP)"]
    EXT -->|"Managed Tunnel"| P2["Local Supervisor (SSH / Hysteria 2 / VLESS+REALITY)"]
    EXT -->|"Hard Bypass (LAN / Loopback / Tailscale / Tunnel Host:Port)"| NET
```

For routing precedence, dynamic UDP admission, and IPC invariants, see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

---

## Getting Started

### Requirements

- **macOS 15.0 (Sequoia)** or later
- **Xcode 16+** (Swift 6.0) and **[XcodeGen](https://github.com/yonaskolb/XcodeGen)** (`brew install xcodegen`)
- Optional: **[sing-box](https://sing-box.sagernet.org/)** (`brew install sing-box`) if you use built-in managed **Hysteria 2** or **VLESS + REALITY** tunnels *(managed SSH tunnels use macOS's built-in `/usr/bin/ssh` with zero extra dependencies)*
- An **Apple Developer Program** account with Network Extension capability to run the live System Extension on your Mac *(not required for unit tests, CLI tools, or unsigned builds)*

### 1. Run Core Unit Tests

```zsh
swift test --package-path Packages/OpenProxyCore
```

### 2. Build & Sign Locally

OpenProxy is distributed as **source code** so you can audit and sign the System Extension with your own Apple Team ID:

```zsh
cp Config/LocalSigning.xcconfig.example Config/LocalSigning.xcconfig
# Edit Config/LocalSigning.xcconfig with your DEVELOPMENT_TEAM and OPENPROXY_BUNDLE_ID_PREFIX

xcodegen generate
open OpenProxy.xcodeproj
```

Install the signed `OpenProxy.app` into `/Applications`, activate the extension in **Settings → System Extension**, and approve it in **System Settings → General → Login Items & Extensions**. See [docs/SIGNING.md](docs/SIGNING.md) for Developer ID Release signing and Apple Notarization.

<details>
<summary>Unsigned build & UI preview mode (no Apple account required)</summary>

```zsh
xcodegen generate
xcodebuild -project OpenProxy.xcodeproj -scheme OpenProxy -configuration Debug \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

In `Debug` builds, launch with `--preview-fake` to explore every SwiftUI screen with in-memory fake services. (`--preview-fake` is compiled out of `Release` builds.)

</details>

<details>
<summary>CLI, read-only MCP server & standalone UDP probe</summary>

#### Read-only CLI (`openproxy-cli`)
Inspects saved configuration and system extension status with zero Keychain access and zero network calls:

```zsh
swift run --package-path Tools/openproxy-cli openproxy-cli status
swift run --package-path Tools/openproxy-cli openproxy-cli list-apps
swift run --package-path Tools/openproxy-cli openproxy-cli list-proxies
swift run --package-path Tools/openproxy-cli openproxy-cli list-rules
swift run --package-path Tools/openproxy-cli openproxy-cli traffic-stats
swift run --package-path Tools/openproxy-cli openproxy-cli dry-run \
  --app Safari --host example.com --port 443 --proto tcp
swift run --package-path Tools/openproxy-cli openproxy-cli export-redacted
swift run --package-path Tools/openproxy-cli openproxy-cli export-sanitized
```

> Set `OPENPROXY_EXTENSION_BUNDLE_ID` for exact extension matching in `status` if you customized `OPENPROXY_BUNDLE_ID_PREFIX`. Use `export-redacted` for public sharing or bug reports (strips credentials, hosts, SNIs, domain rules, app paths, profiles, and `ownerUID`), and `export-sanitized` for personal device migration (strips credentials while preserving hosts and rules). `list-proxies` redacts remote hosts by default (pass `--show-remote-hosts` to reveal).

#### Read-only MCP Server (`--mcp`)
```zsh
swift build -c release --package-path Tools/openproxy-cli
# Register binary with your MCP client: Tools/openproxy-cli/.build/release/openproxy-cli --mcp
```

Exposes read-only tools (`readOnlyHint: true`): `openproxy_status` (extension/revision status), `openproxy_list_rules` (returns your locally configured app/domain rules for troubleshooting), `openproxy_dry_run` (evaluates routing decisions and returns local outlet labels), `openproxy_export_redacted`, and `openproxy_export_sanitized` (both export tools return strictly privacy-redacted JSON without private hosts, paths, or credentials). Note that `openproxy_list_rules` and `openproxy_dry_run` expose your configured rule patterns and local outlet names to the connected MCP client.

#### Standalone Proxy & UDP Probe (`openproxy-probe`)
Independently tests TCP connect, TCP tunnel, `SOCKS5 UDP ASSOCIATE`, and bidirectional UDP forwarding via `--stun` or `--udp-echo`:

```zsh
swift run --package-path Tools/openproxy-probe openproxy-probe --help
swift run --package-path Tools/openproxy-probe openproxy-probe \
  --proxy socks5://127.0.0.1:1080 --target example.com:443
swift run --package-path Tools/openproxy-probe openproxy-probe \
  --proxy socks5://127.0.0.1:1080 --stun stun.example.net:3478
```

</details>

<details>
<summary>Repository layout</summary>

```text
openProxy/
├── project.yml                       # XcodeGen specification
├── Config/                           # Base.xcconfig & LocalSigning.xcconfig.example
├── Packages/OpenProxyCore/           # Pure Swift 6 library & Swift Testing suite
├── App/                              # OpenProxy.app (SwiftUI, MenuBarExtra, TunnelController)
├── Extension/                        # OpenProxyExtension.systemextension (NETransparentProxyProvider)
├── Tools/
│   ├── openproxy-cli/                # Read-only CLI & stdio MCP server
│   └── openproxy-probe/              # Standalone TCP & SOCKS5-UDP probe tool
└── docs/
    ├── ARCHITECTURE.md               # Architecture & security invariants
    └── SIGNING.md                    # Debug, Developer ID Release & Notarization guide
```

</details>

---

## Security & Privacy

- **Keychain-only credentials & `0o600` local storage** — Proxy passwords and managed tunnel secrets (Hysteria 2 password, VLESS UUID / REALITY public key / short ID) are stored long-term strictly in the user's Data Protection Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`), never written to `routing.json` or `NETransparentProxyManager.providerConfiguration`. Local config (`routing.json`) and the traffic ledger (`traffic-ledger.json`) are written atomically with `0o600` permissions inside `0o700` directories. When a managed `sing-box` tunnel runs, its temporary runtime JSON config is created with `0o600` permissions, unlinked on stop/shutdown, and swept on next startup if an unclean exit occurred.
- **Credential-isolated imports & edits** — Importing a JSON config enforces a 2 MiB size limit, validates port/tunnel invariants, strips all `credentialKey` references, and resets remote plaintext auth consent (`allowPlaintextRemoteAuth = false`). Editing any proxy or managed tunnel's server host, port, or protocol clears prior consent and blocks silent reuse of a previous endpoint's Keychain secrets. Hysteria 2 enforces TLS certificate verification by default (`insecureSkipVerify = false`).
- **Privacy-first traffic ledger & sharing redaction** — `traffic-ledger.json` stores only aggregated per-proxy / per-app byte counts with home-directory prefixes redacted to `~` (never domains, URLs, or remote IPs). UI "Export Redacted JSON", clipboard diagnostic summaries, and MCP export tools strip secrets, hosts, SNIs, rules, signing IDs, and local paths.
- **Port-scoped automatic anti-loop bypass** — Loopback (`127.0.0.0/8`, `::1`), link-local, multicast, RFC 1918 LAN (configurable), Tailscale CGNAT (`100.64.0.0/10`, configurable), OpenProxy itself, and configured upstream/managed-tunnel `(host/IP, port)` endpoints bypass interception without bypassing unrelated ports on the same IP.
- **Bounded IPC & Fail-Closed quotas** — Extension messages enforce a 2 MiB payload limit, protocol version, session ID, monotonic revision, and owner UID checks. Quota-enabled proxies fail closed (`EDQUOT`) until a valid current-period baseline is synced and never fail over or fall back to direct when exhausted.

Report vulnerabilities privately via [SECURITY.md](SECURITY.md).

---

## Known Limitations

- **Upstream UDP support varies** — A `SOCKS5 UDP ASSOCIATE` handshake succeeding does not guarantee the upstream forwards UDP packets; verify with `openproxy-probe --stun` or use the `QUIC → TCP` policy.
- **Manual profile switching** — Wi-Fi SSID tags label profiles for quick manual switching in the sidebar and menu bar; automatic background Wi-Fi switching is not enabled.
- **Source-first distribution** — Prebuilt notarized Developer ID binaries are not published yet; build and sign locally with Xcode.

---

## Contributing & License

Contributions are welcome—see [CONTRIBUTING.md](CONTRIBUTING.md) and [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

Licensed under the [Apache License, Version 2.0](LICENSE). See [NOTICE](NOTICE) and [CHANGELOG.md](CHANGELOG.md).
