# Signing, Provisioning & Release Guide

Because OpenProxy embeds a macOS **Transparent Proxy System Extension** (`NETransparentProxyProvider`), running the live extension on macOS requires valid Apple code signing and Network Extension entitlements.

> Pure library tests (`swift test --package-path Packages/OpenProxyCore`), CLI tools (`Tools/openproxy-cli`, `Tools/openproxy-probe`), and unsigned compilation checks do **not** require an Apple Developer account.

---

## Target & Entitlement Overview

`project.yml` defines two macOS targets sharing `Config/Base.xcconfig`:

| Target | Bundle Identifier | Debug Entitlements | Release Entitlements |
| :--- | :--- | :--- | :--- |
| `OpenProxy` (App) | `$(OPENPROXY_BUNDLE_ID_PREFIX)` | `com.apple.developer.system-extension.install`<br>`com.apple.developer.networking.networkextension`: `["app-proxy-provider"]` | `com.apple.developer.system-extension.install`<br>`com.apple.developer.networking.networkextension`: `["app-proxy-provider-systemextension"]` |
| `OpenProxyExtension` (System Extension) | `$(OPENPROXY_BUNDLE_ID_PREFIX).extension` | `com.apple.developer.networking.networkextension`: `["app-proxy-provider"]` | `com.apple.developer.networking.networkextension`: `["app-proxy-provider-systemextension"]` |

Both targets build with `ENABLE_HARDENED_RUNTIME = YES` and `SWIFT_STRICT_CONCURRENCY = complete`.

---

## 1. Local Development Signing (Debug)

1. Sign in to Xcode with an **Apple Developer Program** account (`Xcode → Settings → Accounts`).
2. Copy the local signing template (which is gitignored):
   ```zsh
   cp Config/LocalSigning.xcconfig.example Config/LocalSigning.xcconfig
   ```
3. Edit `Config/LocalSigning.xcconfig` with your own Apple Team ID and a unique reverse-DNS prefix:
   ```xcconfig
   DEVELOPMENT_TEAM = YOUR_APPLE_TEAM_ID
   CODE_SIGN_STYLE = Automatic
   OPENPROXY_BUNDLE_ID_PREFIX = com.yourname.openproxy
   ```
4. Generate the Xcode project and build:
   ```zsh
   xcodegen generate
   xcodebuild -project OpenProxy.xcodeproj -scheme OpenProxy -configuration Debug \
     -allowProvisioningUpdates build
   ```
5. Verify the signed bundle and effective entitlements:
   ```zsh
   codesign --verify --deep --strict path/to/OpenProxy.app
   codesign -d --entitlements - path/to/OpenProxy.app
   codesign -d --entitlements - path/to/OpenProxy.app/Contents/Library/SystemExtensions/*.systemextension
   ```

---

## 2. Installing & Activating on macOS

macOS requires any application that activates a System Extension to reside in `/Applications`:

1. Copy the signed `OpenProxy.app` into `/Applications/OpenProxy.app`.
2. Launch `/Applications/OpenProxy.app`.
3. Open **Settings → System Extension** and click **Install & Activate**.
4. Approve the System Extension in **System Settings → General → Login Items & Extensions → Network Extensions** (and approve the Transparent Proxy VPN configuration prompt when starting the tunnel).
5. Verify activation in Terminal:
   ```zsh
   systemextensionsctl list
   ```
   Look for your extension bundle ID in state `[activated enabled]`.

### Uninstalling the System Extension

- In OpenProxy, open **Settings → System Extension → Uninstall Extension**, then quit and remove `/Applications/OpenProxy.app`.
- Alternatively, moving `/Applications/OpenProxy.app` to the Trash triggers macOS to deactivate and remove the embedded System Extension automatically.

---

## 3. Release Signing & Apple Notarization (Developer ID)

To distribute `OpenProxy.app` publicly outside Xcode:

1. **Apple Developer Portal Setup**:
   - Enable the **System Extension** and **Network Extensions** capabilities on both App IDs:
     - `$(OPENPROXY_BUNDLE_ID_PREFIX)`
     - `$(OPENPROXY_BUNDLE_ID_PREFIX).extension`
   - Ensure your Developer ID Application certificate and **Developer ID Provisioning Profiles** (with the `app-proxy-provider-systemextension` entitlement) are provisioned for both App IDs.
2. **Archive with Developer ID**:
   - Configure Release signing in `Config/LocalSigning.xcconfig` (or via Xcode Organizer / `-exportOptionsPlist` with `method = developer-id`), ensuring the Release entitlements files (`*.Release.entitlements`) are used and no `com.apple.security.get-task-allow` entitlement is present in the exported artifacts.
   - Include the root `LICENSE` and `NOTICE` files in your release archive/DMG.
3. **Notarize & Staple**:
   ```zsh
   # Submit a zip or dmg of the exported Developer ID app
   xcrun notarytool submit OpenProxy-release.zip \
     --keychain-profile "AC_NOTARY_PROFILE" --wait

   # Staple the notarization ticket and verify Gatekeeper assessment
   xcrun stapler staple /path/to/OpenProxy.app
   spctl --assess --type execute -vv /path/to/OpenProxy.app
   ```
4. **Clean-Mac Verification Checklist**:
   - Copy the notarized `OpenProxy.app` to `/Applications` on a Mac with standard SIP and Gatekeeper settings enabled.
   - Verify System Extension activation, proxy routing for a selected app, passthrough for unselected apps, clean tunnel stop on app quit, and clean extension removal on uninstall.
