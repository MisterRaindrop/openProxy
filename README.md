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

**OpenProxy** is an open-source macOS app built with Swift 6, SwiftUI, and `NETransparentProxyProvider`. Drop an `.app` bundle or CLI binary into OpenProxy, choose a `SOCKS5` or `HTTP CONNECT` upstream, and keep every other app—including Tailscale, corporate VPNs, and local dev servers—on macOS's default network path.

> [!NOTE]
> OpenProxy is a **local application-level router**, not a proxy provider or VPN kill-switch. It never modifies macOS system proxy settings, never installs a TUN interface or root CA certificate, never decrypts HTTPS traffic, and never persists connection history to disk.

---

## Features

- **Drag-and-drop per-app routing** — Drop any `.app` bundle (including apps outside `/Applications` or in hidden folders), pick from running/installed apps, or add standalone CLI binaries (`curl`, `git`, `ssh`). Helper subprocesses inside an app bundle are matched automatically.
- **Multiple upstreams & failover** — Route different apps or websites through different `SOCKS5` or `HTTP CONNECT` proxies (loopback such as `127.0.0.1:7890`, LAN, or remote). Optionally assign a backup proxy attempted once only if primary dial or handshake fails before payload transfer.
- **Per-site browser routing without HTTPS MITM** — Evaluate ordered domain, wildcard (`*.example.com`), IP/CIDR, and port rules using `remoteHostname` and bounded (2 s / 4 KiB) plaintext TLS ClientHello SNI & HTTP `Host` peeking with raw byte replay.
- **Per-app protocol policies** — Leave UDP untouched by default (`TCP Only`), enable `TCP + UDP` via SOCKS5 `UDP ASSOCIATE` per app, or choose `QUIC → TCP` to reject UDP 443 and encourage clean TCP fallback.
- **Live flow inspector & offline Dry-Run** — Watch active flows and bounded in-memory history, inspect exact rule matches and upstream errors, create rules in one click, and preview routing decisions offline without opening connections.
- **Native macOS UX + CLI & MCP** — Menu Bar resident mode (hide on window close), routing profiles, Launch at Login, live **English / 简体中文** language switching, a read-only CLI, and a stdio MCP server.

---

## Architecture

Unselected flows return immediately (`handleNewFlow -> false`) to macOS, while matched flows are routed by the privileged System Extension using credentials held strictly in memory:

```mermaid
flowchart LR
    APP["OpenProxy.app<br/>SwiftUI · User Keychain"] -. "Config + In-Memory Secrets" .-> EXT

    subgraph EXT_BOX["macOS Network Extension"]
        EXT["OpenProxyExtension<br/>NETransparentProxyProvider"]
    end

    A1["Selected Apps & CLI"] --> EXT
    A2["Browser (SNI Rules)"] --> EXT
    A3["All Other Apps"] -. "Passthrough" .-> NET["macOS Default Network"]

    EXT -->|"App / Domain Rule"| P1["Proxy A (SOCKS5 / HTTP)"]
    EXT -->|"Alternate / Failover"| P2["Proxy B"]
    EXT -->|"Hard Bypass (LAN / Loopback / Tailscale)"| NET
```

For routing precedence, dynamic UDP admission, and IPC invariants, see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

---

## Getting Started

### Requirements

- **macOS 15.0 (Sequoia)** or later
- **Xcode 16+** (Swift 6.0) and **[XcodeGen](https://github.com/yonaskolb/XcodeGen)** (`brew install xcodegen`)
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
swift run --package-path Tools/openproxy-cli openproxy-cli dry-run \
  --app Safari --host example.com --port 443 --proto tcp
swift run --package-path Tools/openproxy-cli openproxy-cli export-sanitized
```

> Set `OPENPROXY_EXTENSION_BUNDLE_ID` for exact extension matching in `status` if you customized `OPENPROXY_BUNDLE_ID_PREFIX`. Note that `export-sanitized` strips proxy credentials while preserving hosts, app paths, and rules.

#### Read-only MCP Server (`--mcp`)
```zsh
swift build -c release --package-path Tools/openproxy-cli
# Register binary with your MCP client: Tools/openproxy-cli/.build/release/openproxy-cli --mcp
```

Exposes four read-only tools (`readOnlyHint: true`): `openproxy_status`, `openproxy_list_rules`, `openproxy_dry_run`, and `openproxy_export_sanitized`.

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

- **Keychain-only credentials** — Passwords are stored in the user's Data Protection Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) and delivered to the System Extension strictly in memory.
- **Credential-isolated imports & edits** — Importing a JSON config enforces a 2 MiB size limit, strips all `credentialKey` references, and resets remote plaintext auth consent (`allowPlaintextRemoteAuth = false`). Editing a proxy's host, port, or protocol clears prior consent and prevents silent reuse of a previous endpoint's password.
- **Automatic anti-loop bypass** — Loopback (`127.0.0.0/8`, `::1`), link-local, multicast, RFC 1918 LAN (configurable), Tailscale CGNAT (`100.64.0.0/10`, configurable), OpenProxy itself, and configured upstream endpoints bypass interception.
- **Bounded IPC** — Extension messages enforce a 2 MiB payload limit, protocol version, session ID, monotonic revision, and owner UID checks.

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
