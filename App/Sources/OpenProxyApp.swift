import AppKit
import OpenProxyCore
import SwiftUI

public enum MenuBarPreferences {
    public static let keepInMenuBarKey = "openproxy.keepInMenuBarOnClose"

    public static var keepInMenuBarOnClose: Bool {
        get {
            if UserDefaults.standard.object(forKey: keepInMenuBarKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: keepInMenuBarKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: keepInMenuBarKey)
        }
    }
}

@MainActor
public final class OpenProxyAppDelegate: NSObject, NSApplicationDelegate {
    fileprivate var tunnelController: (any TunnelControlling)?
    fileprivate weak var viewModel: AppViewModel?
    fileprivate var reopenMainWindow: (@MainActor () -> Void)?
    private var hasStoppedTunnel = false
    private var isStoppingTunnel = false
    private var windowCloseObserver: NSObjectProtocol?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let closedWindow = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                self?.handleWindowWillClose(closedWindow)
            }
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !MenuBarPreferences.keepInMenuBarOnClose
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            NSApp.setActivationPolicy(.regular)
            reopenMainWindow?()
        }
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            for window in NSApp.windows where window.level == .normal && window.canBecomeMain {
                window.makeKeyAndOrderFront(nil)
            }
        }
        return true
    }

    private func handleWindowWillClose(_ closedWindow: NSWindow) {
        guard MenuBarPreferences.keepInMenuBarOnClose,
              !isStoppingTunnel,
              !hasStoppedTunnel,
              closedWindow.level == .normal,
              closedWindow.canBecomeMain else {
            return
        }
        // Defer one runloop tick so the closing window is no longer visible.
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  MenuBarPreferences.keepInMenuBarOnClose,
                  !self.isStoppingTunnel,
                  !self.hasStoppedTunnel else {
                return
            }
            let hasOtherMainWindow = NSApp.windows.contains { window in
                window !== closedWindow && window.isVisible && window.level == .normal && window.canBecomeMain
            }
            if !hasOtherMainWindow {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !hasStoppedTunnel, let tunnel = tunnelController else {
            return .terminateNow
        }
        guard !isStoppingTunnel else {
            return .terminateLater
        }
        isStoppingTunnel = true
        viewModel?.stopObserving()

        Task { @MainActor [weak self] in
            await Self.stopTunnelWithTimeout(tunnel, timeoutNanoseconds: 1_500_000_000)
            self?.hasStoppedTunnel = true
            self?.isStoppingTunnel = false
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    public func applicationWillTerminate(_ notification: Notification) {
        viewModel?.stopObserving()
        guard !hasStoppedTunnel, let tunnel = tunnelController else {
            return
        }
        hasStoppedTunnel = true

        // Best-effort synchronous fallback when termination bypasses `applicationShouldTerminate`,
        // enforcing the core invariant: quitting the App always stops the transparent proxy tunnel.
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            do {
                try await tunnel.stopTunnel()
            } catch {
                await tunnel.emergencyStop()
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + .milliseconds(800))
    }

    private static func stopTunnelWithTimeout(
        _ tunnel: any TunnelControlling,
        timeoutNanoseconds: UInt64
    ) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                do {
                    try await tunnel.stopTunnel()
                } catch {
                    await tunnel.emergencyStop()
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            }
            _ = await group.next()
            group.cancelAll()
        }
    }
}

@main
public struct OpenProxyApp: App {
    @NSApplicationDelegateAdaptor(OpenProxyAppDelegate.self) private var appDelegate
    @State private var viewModel: AppViewModel
    @State private var languageManager = LanguageManager.shared
    private let tunnelController: any TunnelControlling

    public init() {
        let isPreviewFake: Bool
        #if DEBUG
        isPreviewFake = CommandLine.arguments.contains("--preview-fake")
        #else
        isPreviewFake = false
        #endif

        let tunnel: any TunnelControlling
        let credentials: any CredentialStoring
        let appDiscovery: any AppDiscovering
        let prober: any ProxyProbing
        let connections: any ConnectionObserving
        let configEditor: any ConfigEditing
        let launchAtLogin: any LaunchAtLoginControlling

        #if DEBUG
        if isPreviewFake {
            tunnel = FakeTunnelController()
            credentials = FakeCredentialStore()
            appDiscovery = FakeAppDiscovery()
            prober = FakeProxyProber()
            connections = FakeConnectionObserver()
            configEditor = FakeConfigEditor()
            launchAtLogin = FakeLaunchAtLoginController()
        } else {
            let live = LiveServiceFactory.make()
            tunnel = live.tunnel
            credentials = live.credentials
            appDiscovery = LiveAppDiscovery()
            prober = live.prober
            connections = live.connections
            configEditor = live.config
            launchAtLogin = live.launchAtLogin
        }
        #else
        _ = isPreviewFake
        let live = LiveServiceFactory.make()
        tunnel = live.tunnel
        credentials = live.credentials
        appDiscovery = LiveAppDiscovery()
        prober = live.prober
        connections = live.connections
        configEditor = live.config
        launchAtLogin = live.launchAtLogin
        #endif

        self.tunnelController = tunnel
        let vm = AppViewModel(
            tunnel: tunnel,
            credentials: credentials,
            appDiscovery: appDiscovery,
            prober: prober,
            connections: connections,
            configEditor: configEditor,
            launchAtLogin: launchAtLogin,
            isPreviewFakeMode: isPreviewFake
        )
        _viewModel = State(initialValue: vm)
    }

    public var body: some Scene {
        Window("OpenProxy", id: "main") {
            MainWindowHost(
                viewModel: viewModel,
                appDelegate: appDelegate,
                tunnelController: tunnelController
            )
            .environment(\.locale, languageManager.locale)
        }
        .defaultSize(width: 1020, height: 660)
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            MenuBarPopoverView(viewModel: viewModel)
                .environment(\.locale, languageManager.locale)
                .task {
                    appDelegate.tunnelController = tunnelController
                    appDelegate.viewModel = viewModel
                    await viewModel.start()
                }
        } label: {
            menuBarLabel
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarLabel: some View {
        HStack(spacing: 4) {
            Image(systemName: menuBarSymbolName)
                .symbolRenderingMode(.hierarchical)
            if viewModel.tunnelState.isRunning && viewModel.enabledProxiedAppCount > 0 {
                Text(verbatim: "\(viewModel.enabledProxiedAppCount)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
            }
        }
        .accessibilityLabel(L10n.t("OpenProxy 状态", "OpenProxy Status"))
    }

    private var menuBarSymbolName: String {
        if viewModel.isAwaitingAppProxyAssignment {
            return "exclamationmark.circle"
        }
        switch viewModel.tunnelState {
        case .connected:
            return "arrow.triangle.branch"
        case .missingCredentials, .error:
            return "exclamationmark.triangle.fill"
        case .needsExtensionApproval, .needsVPNPermission, .needsRestart:
            return "exclamationmark.shield"
        case .activating:
            return "arrow.triangle.2.circlepath"
        case .notInstalled, .stopped:
            return "network.slash"
        }
    }
}

private struct MainWindowHost: View {
    let viewModel: AppViewModel
    let appDelegate: OpenProxyAppDelegate
    let tunnelController: any TunnelControlling
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        OpenProxyRootView(viewModel: viewModel)
            .onAppear {
                appDelegate.tunnelController = tunnelController
                appDelegate.viewModel = viewModel
                appDelegate.reopenMainWindow = { [openWindow] in
                    openWindow(id: "main")
                }
                if NSApp.activationPolicy() != .regular {
                    NSApp.setActivationPolicy(.regular)
                }
            }
            .task {
                appDelegate.tunnelController = tunnelController
                appDelegate.viewModel = viewModel
                await viewModel.start()
            }
    }
}
