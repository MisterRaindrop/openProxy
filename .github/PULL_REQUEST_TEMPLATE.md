## Summary
Briefly describe what this pull request changes and why.

## Changes
- ...

## Verification
Check all items that apply:
- [ ] `swift test --package-path Packages/OpenProxyCore` passes
- [ ] `swift build --package-path Tools/openproxy-cli` and `Tools/openproxy-probe` pass
- [ ] `xcodegen generate` + unsigned `xcodebuild` (`Debug` and `Release`) pass
- [ ] Signed real-device test performed (if touching `Extension/` or `App/Sources/System/`)

## Privacy & Security Checklist
- [ ] No `Config/LocalSigning.xcconfig`, Team IDs, signing profiles, or generated `*.xcodeproj` committed
- [ ] No personal paths, private infrastructure IPs, real credentials, or sensitive fixtures introduced
- [ ] No secrets persisted to disk, `providerConfiguration`, logs, or exported JSON
