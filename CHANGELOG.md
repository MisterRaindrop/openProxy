# Changelog

All notable changes to OpenProxy will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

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
