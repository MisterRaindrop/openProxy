# Security Policy

## Supported Versions

OpenProxy is currently in pre-1.0 active development. Security fixes are applied to the `main` branch and included in the next release.

| Version | Supported |
| ------- | --------- |
| `main` (`0.2.x`) | Yes |

## Reporting a Vulnerability

**Please do not report security vulnerabilities through public GitHub issues.**

Instead, please report them privately using **GitHub Security Advisories**:

1. Navigate to the repository's **Security** tab on GitHub (`https://github.com/MisterRaindrop/openProxy/security/advisories`).
2. Click **Report a vulnerability**.
3. Include:
   - Affected component (`App`, `Extension`, `OpenProxyCore`, `openproxy-cli`, or `openproxy-probe`)
   - Steps to reproduce or a minimal proof of concept
   - Expected vs. actual security impact
   - macOS version and build configuration (`Debug` / `Release`)

We aim to acknowledge reports within 72 hours and coordinate disclosure once a fix is verified.

## Security Model & Non-Goals

OpenProxy is designed around the following security boundaries:

- **In-Memory Extension Credentials**: Proxy passwords and managed tunnel secrets are stored long-term in the user's macOS Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) and delivered to the System Extension strictly in memory. They are never written to `providerConfiguration`, `routing.json`, or exported JSON. Ephemeral `0o600` runtime config files required by external `sing-box` child processes are unlinked on stop/shutdown and swept on startup.
- **Credential-Isolated Imports & Edits**: Imported JSON files have `credentialKey` stripped and `allowPlaintextRemoteAuth` reset to `false`. Changing a proxy's host, port, or protocol invalidates prior consent and prevents silent credential reuse.
- **Zero TLS Decryption**: OpenProxy never installs a root CA and never decrypts HTTPS payloads. Domain matching uses `remoteHostname` or bounded plaintext TLS ClientHello SNI / HTTP `Host` inspection with raw byte replay.
- **Local IPC Validation**: Extension IPC messages enforce a 2 MiB size cap, protocol version matching, session ID and monotonic revision checks, and owner UID verification.
- **Explicit Non-Goals**:
  - OpenProxy is **not** a system-wide kill-switch. When OpenProxy is quit, paused, or its System Extension is inactive, traffic reverts to macOS's default network path.
  - Upstream proxies using plaintext authentication (SOCKS5 username/password or HTTP Basic) over non-loopback networks transmit credentials in cleartext unless protected by an external tunnel (such as WireGuard, Tailscale, or SSH). OpenProxy requires explicit user confirmation before enabling plaintext auth to non-loopback hosts.
