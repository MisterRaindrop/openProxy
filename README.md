<div align="center">

<img src="App/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="108" height="108" alt="OpenProxy App Icon" />

# OpenProxy

**Drag an app. Pick a proxy. Leave the rest of your Mac untouched.**

*An open-source, native macOS per-app transparent proxy router built with Swift 6, SwiftUI, and `NETransparentProxyProvider`.*

[![macOS 15+](https://img.shields.io/badge/macOS-15.0%2B-000000?style=flat-square&logo=apple&logoColor=white)](#requirements)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](#requirements)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-2563EB?style=flat-square)](LICENSE)
[![Zero HTTPS MITM](https://img.shields.io/badge/HTTPS_MITM-None-16A34A?style=flat-square)](#security--privacy)
[![CI](https://img.shields.io/github/actions/workflow/status/MisterRaindrop/openProxy/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/MisterRaindrop/openProxy/actions/workflows/ci.yml)

[Why OpenProxy](#why-openproxy) •
[Features](#features) •
[How It Works](#how-it-works) •
[Quick Start](#quick-start) •
[CLI & MCP](#cli--mcp) •
[Security](#security--privacy)

</div>

---

## Why OpenProxy?

Sometimes you only want **one or two apps**—a desktop AI client, a browser, or a CLI binary—to go through your SOCKS5 or HTTP proxy, while keeping **everything else** on your normal network.

Traditional workarounds all have sharp edges:

- **System-wide proxies & TUN modes** hijack every app on your Mac and frequently collide with Tailscale, corporate VPNs, and local dev servers.
- **Environment variables (`HTTPS_PROXY`)** are silently ignored by many native macOS apps and helper subprocesses.
- **Commercial per-app routers** are closed-source, subscription-gated, or store proxy credentials in plaintext.

**OpenProxy solves this cleanly at the macOS Network Extension layer:**

1. Drop any `.app` bundle (or pick a running app / CLI binary) into OpenProxy.
2. Assign it to one of your SOCKS5 or HTTP CONNECT upstreams.
3. Unselected apps return immediately (`handleNewFlow -> false`) to macOS—**zero system proxy changes, zero TUN routes, zero HTTPS decryption.**

---

## Features

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>Drag-and-Drop Per-App Routing</h3>
      Drop any <code>.app</code> into the window—including apps outside <code>/Applications</code> or inside hidden folders—or select from running apps, installed apps, and standalone CLI binaries (<code>curl</code>, <code>git</code>, <code>ssh</code>). Helper subprocesses inside an app bundle are covered automatically.
    </td>
    <td width="50%" valign="top">
      <h3>Multi-Proxy &amp; Pre-Payload Failover</h3>
      Route different apps or websites through different <code>SOCKS5</code> or <code>HTTP CONNECT</code> upstreams (loopback like <code>127.0.0.1:7890</code>, LAN, or remote). Configure an optional backup proxy attempted once only if primary dial/handshake fails before any payload bytes are sent.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>Per-Site Browser Routing (Zero MITM)</h3>
      Ordered domain, wildcard (<code>*.example.com</code>), IP/CIDR, and port rules let the same browser send different sites to different proxies—using <code>remoteHostname</code> plus bounded (2 s / 4 KiB) plaintext TLS ClientHello SNI &amp; HTTP <code>Host</code> peeking with raw byte replay. No root CA ever.
    </td>
    <td width="50%" valign="top">
      <h3>Per-App Protocol Policies &amp; UDP</h3>
      Keep unrelated UDP untouched by default (<code>TCP Only</code>), opt specific apps into <code>TCP + UDP</code> via SOCKS5 <code>UDP ASSOCIATE</code>, or choose <code>QUIC → TCP</code> to reject UDP 443 and encourage clean TCP fallback.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>Live Inspector &amp; Offline Dry-Run</h3>
      Watch active flows and bounded in-memory connection history (never written to disk), inspect exactly which rule matched or why an upstream failed, create rules in one click, and preview rule decisions offline with Dry-Run.
    </td>
    <td width="50%" valign="top">
      <h3>Native macOS UX + CLI &amp; MCP</h3>
      Pure SwiftUI with Menu Bar quick controls, routing profiles, Launch at Login, live <b>English / 简体中文</b> language switching, one-click Emergency Stop, a read-only CLI, and a stdio MCP server for AI workflows.
    </td>
  </tr>
</table>

---

## How It Works

```mermaid
flowchart LR
    subgraph Mac["Your Mac (macOS 15+)"]
        A1["Selected App A<br/>(e.g. Desktop Client)"]
        A2["Browser<br/>(Per-Site SNI Rules)"]
        A3["Everything Else<br/>(Slack, Tailscale, Dev Servers)"]

        EXT["OpenProxy System Extension<br/>NETransparentProxyProvider"]
        APP["OpenProxy.app (SwiftUI)<br/>User Keychain → In-Memory IPC"]
    end

    P1["Proxy A<br/>SOCKS5 / HTTP"]
    P2["Proxy B<br/>(or Failover)"]
    NET["macOS Default Network<br/>(Untouched)"]

    APP -. "Config + In-Memory Secrets" .-> EXT
    A1 --> EXT
    A2 --> EXT
    A3 -. "Not matched → passthrough" .-> NET

    EXT -->|"App Rule"| P1
    EXT -->|"Domain / SNI Rule"| P2
    EXT -->|"Hard Bypass (LAN / Loopback / Tailscale)"| NET
```

### What OpenProxy Deliberately Does *Not* Do

| Boundary | OpenProxy Guarantee |
| :--- | :--- |
| **No HTTPS Decryption** | Never installs a root CA certificate and never inspects encrypted payloads. |
| **No Built-In Proxy Server** | Pure local router—bring your own lawful `SOCKS5` or `HTTP CONNECT` upstream. |
| **No System Proxy / TUN Hijack** | Leaves macOS system proxy settings and routing tables untouched. |
| **No Disk Connection Logs** | Flow history lives strictly in a bounded memory ring buffer and clears on stop. |
| **Not a Kill-Switch** | When paused, quit, or inactive, all traffic flows over macOS's default network path. |

---

## Quick Start

### Requirements

- **macOS 15.0 (Sequoia)** or later
- **Xcode 16+** (Swift 6.0)
- **[XcodeGen](https://github.com/yonaskolb/XcodeGen)** (`brew install xcodegen`)
- *(Optional, for running the live System Extension on your Mac)* An **Apple Developer Program** account with Network Extension capability

### 1. Run Core Unit Tests *(No Apple Account Needed)*

```zsh
swift test --package-path Packages/OpenProxyCore
```

### 2. Build & Sign Locally for Your Mac

> OpenProxy is currently distributed as **source code** so you can audit and sign the System Extension with your own Apple Team ID.

```zsh
# 1. Create your local signing config (gitignored — never committed)
cp Config/LocalSigning.xcconfig.example Config/LocalSigning.xcconfig

# 2. Set DEVELOPMENT_TEAM and your own OPENPROXY_BUNDLE_ID_PREFIX in Config/LocalSigning.xcconfig
#    e.g. OPENPROXY_BUNDLE_ID_PREFIX = com.yourname.openproxy

# 3. Generate the Xcode project and open it
xcodegen generate
open OpenProxy.xcodeproj
```

Install the built `OpenProxy.app` into `/Applications`, launch it, activate the extension in **Settings → System Extension**, and approve it in **System Settings → General → Login Items & Extensions**.

<details>
<summary><b>Unsigned CI Build &amp; UI Preview Mode (No Signing Required)</b></summary>

Compile both `OpenProxy` and `OpenProxyExtension` without a signing identity:

```zsh
xcodegen generate
xcodebuild -project OpenProxy.xcodeproj -scheme OpenProxy -configuration Debug \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

In `Debug` builds, launch with `--preview-fake` to explore every SwiftUI view using in-memory fake services without activating a System Extension. (`--preview-fake` is compiled out of `Release` builds.)

</details>

<details>
<summary><b>Repository Layout</b></summary>

```text
openProxy/
├── project.yml                      # XcodeGen single source of truth
├── Config/
│   ├── Base.xcconfig                # Shared macOS 15 / Swift 6 settings
│   └── LocalSigning.xcconfig.example
├── Packages/OpenProxyCore/          # Pure Swift 6 engine (Contracts, Rules, SNI, Protocols, Storage, Tests)
├── App/                             # OpenProxy.app (SwiftUI UI, MenuBarExtra, SystemExtension & Tunnel)
├── Extension/                       # OpenProxyExtension.systemextension (NETransparentProxyProvider)
├── Tools/
│   ├── openproxy-cli/               # Read-only CLI & stdio MCP server
│   └── openproxy-probe/             # Standalone TCP & SOCKS5-UDP diagnostic tool
└── docs/
    ├── ARCHITECTURE.md              # Routing precedence, dynamic UDP & security invariants
    └── SIGNING.md                   # Local Debug, Developer ID Release & Notarization guide
```

</details>

---

## CLI & MCP

`openproxy-cli` is a standalone, **read-only** tool that queries your saved configuration and extension status with zero Keychain access and zero network calls.

```zsh
# Extension installation state & saved config summary
swift run --package-path Tools/openproxy-cli openproxy-cli status

# Evaluate routing rules offline (inferred identity; no live DNS)
swift run --package-path Tools/openproxy-cli openproxy-cli dry-run \
  --app Safari --host example.com --port 443 --proto tcp
```

<details>
<summary><b>All CLI Commands, MCP Server Setup &amp; Standalone UDP Probe</b></summary>

#### Additional `openproxy-cli` Commands
```zsh
swift run --package-path Tools/openproxy-cli openproxy-cli list-apps
swift run --package-path Tools/openproxy-cli openproxy-cli list-proxies
swift run --package-path Tools/openproxy-cli openproxy-cli list-rules
swift run --package-path Tools/openproxy-cli openproxy-cli export-sanitized
```

> If you customized `OPENPROXY_BUNDLE_ID_PREFIX`, set `OPENPROXY_EXTENSION_BUNDLE_ID=com.yourname.openproxy.extension` for exact matching in `status`. Note that `export-sanitized` strips proxy credentials while keeping hosts, app paths, and domain rules.

#### Read-Only MCP Server (`--mcp`)
```zsh
swift build -c release --package-path Tools/openproxy-cli
# Point your MCP client to: Tools/openproxy-cli/.build/release/openproxy-cli --mcp
```

Exposed read-only tools (`readOnlyHint: true`):
- `openproxy_status` — Saved configuration summary & extension installation state
- `openproxy_list_rules` — Domain / IP / port rules in evaluation order
- `openproxy_dry_run` — Offline rule match preview
- `openproxy_export_sanitized` — Credential-stripped routing backup JSON

#### Standalone Proxy & UDP Probe (`openproxy-probe`)
The in-app connectivity check tests TCP connect and TCP tunnel. Use `openproxy-probe` to independently verify `SOCKS5 UDP ASSOCIATE` and real bidirectional UDP forwarding:

```zsh
swift run --package-path Tools/openproxy-probe openproxy-probe --help
swift run --package-path Tools/openproxy-probe openproxy-probe \
  --proxy socks5://127.0.0.1:1080 --target example.com:443
swift run --package-path Tools/openproxy-probe openproxy-probe \
  --proxy socks5://127.0.0.1:1080 --stun stun.example.net:3478
```

</details>

---

## Security & Privacy

- **Keychain-Only Secrets**: Proxy passwords live in your user Data Protection Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) and are delivered to the System Extension strictly in memory—never written to `providerConfiguration`, disk JSON, or logs.
- **Safe Imports & Edits**: Config imports enforce a 2 MiB size cap, strip all `credentialKey` references, and reset remote plaintext auth consent (`allowPlaintextRemoteAuth = false`). Editing a proxy's host, port, or protocol clears prior consent and never silently reuses the previous endpoint's Keychain password.
- **Built-In Anti-Loop Hard Bypass**: Loopback (`127.0.0.0/8`, `::1`), link-local, multicast, RFC 1918 LAN (configurable), Tailscale CGNAT (`100.64.0.0/10`, configurable), OpenProxy's own processes, and configured upstream endpoints bypass interception automatically.
- **Bounded IPC**: Extension messages enforce a 2 MiB payload cap, protocol version, session ID, monotonic revision, and owner UID checks.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), [docs/SIGNING.md](docs/SIGNING.md), and [SECURITY.md](SECURITY.md) for full details.

---

## Known Limitations

- **Upstream UDP Forwarding**: Accepting `SOCKS5 UDP ASSOCIATE` does not guarantee an upstream forwards UDP payloads; verify with `openproxy-probe --stun` or use the `QUIC → TCP` per-app policy.
- **Profiles**: Wi-Fi SSID tags help identify profiles for manual switching from the sidebar and menu bar; automatic background Wi-Fi switching is not enabled.
- **Source-First Distribution**: Prebuilt notarized Developer ID binaries are not published yet; build and sign locally with Xcode using [docs/SIGNING.md](docs/SIGNING.md).

---

## Contributing & License

Contributions, bug reports, and ideas are warmly welcome—see [CONTRIBUTING.md](CONTRIBUTING.md) and [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

Licensed under the **[Apache License, Version 2.0](LICENSE)** · See [NOTICE](NOTICE) and [CHANGELOG.md](CHANGELOG.md).
