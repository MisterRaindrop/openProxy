# Contributing to OpenProxy

Thank you for your interest in contributing to **OpenProxy**! We welcome bug reports, documentation improvements, localization updates, and code contributions.

## Code of Conduct

This project adheres to the [Contributor Covenant Code of Conduct](CODE_OF_CONDUCT.md). By participating, you are expected to uphold this code.

## Development Setup

### Prerequisites
- macOS 15.0 (Sequoia) or newer
- Xcode 16+ (Swift 6.0)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

### Clone & Test Core Logic (No Signing Required)

The core routing engine, protocol clients, rule matcher, and codec live in `Packages/OpenProxyCore` and can be built and tested without an Apple Developer account:

```zsh
swift test --package-path Packages/OpenProxyCore
swift build --package-path Tools/openproxy-cli
swift build --package-path Tools/openproxy-probe
```

### Generate & Compile the macOS App

```zsh
xcodegen generate
xcodebuild -project OpenProxy.xcodeproj -scheme OpenProxy -configuration Debug \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

For real-device System Extension testing, copy `Config/LocalSigning.xcconfig.example` to `Config/LocalSigning.xcconfig` and follow [docs/SIGNING.md](docs/SIGNING.md). **Never commit `Config/LocalSigning.xcconfig` or `OpenProxy.xcodeproj`.**

### Previewing the UI Without a Signed Extension

In Debug builds only, you can launch the app with `--preview-fake` to exercise every SwiftUI screen with in-memory fake services.

## Architectural & Security Guidelines

Please preserve these core invariants in all changes:

1. **Swift 6 Strict Concurrency**: `SWIFT_STRICT_CONCURRENCY = complete` is enabled across the app and extension. Avoid `@unchecked Sendable` unless synchronization is clearly documented.
2. **Never Persist Secrets**: Proxy passwords belong exclusively in macOS Keychain (user app) and in-memory IPC delivery (extension). Never write passwords or tokens to `routing.json`, `providerConfiguration`, logs, or diagnostic exports.
3. **Fail Closed on Intercepted Flows, Fail Open on Unmatched Flows**: Flows that do not match an active rule must return `false` to macOS immediately. Intercepted flows whose upstream fails must return an explicit error rather than silently falling back to direct connections.
4. **No Privacy Leaks in Tests or Fixtures**: Use reserved example domains (`example.com`, `example.net`), RFC 5737 documentation IPs (`192.0.2.0/24`, `198.51.100.0/24`, `203.0.113.0/24`), or loopback (`127.0.0.1`) in tests and documentation. Never include personal paths, private infrastructure IPs, real credentials, or Apple Team IDs.
5. **Bilingual UI**: User-facing strings in `App/Sources/UI/` support both English and Simplified Chinese via `L10n.t(...)`.

## Submitting a Pull Request

1. Fork the repository and create a topic branch from `main`.
2. Add or update unit tests in `Packages/OpenProxyCore/Tests/OpenProxyCoreTests/` for any routing, rule, protocol, or codec change.
3. Run the full verification suite before opening your PR:
   ```zsh
   swift test --package-path Packages/OpenProxyCore
   swift build --package-path Tools/openproxy-cli
   swift build --package-path Tools/openproxy-probe
   xcodegen generate
   xcodebuild -project OpenProxy.xcodeproj -scheme OpenProxy -configuration Debug \
     CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
   ```
4. Keep commits focused and describe the behavior change and verification performed in the PR template.

## License

By contributing to OpenProxy, you agree that your contributions will be licensed under the [Apache License, Version 2.0](LICENSE).
