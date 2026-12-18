import AppKit
import OpenProxyCore
import SwiftUI

@MainActor
public final class OpenProxyAppDelegate: NSObject, NSApplicationDelegate {
    fileprivate var tunnelController: (any TunnelControlling)?
    fileprivate var sshTunnelManager: (any SSHTunnelManaging)?
    fileprivate var singBoxTunnels: (any SingBoxTunnelManaging)?
    fileprivate weak var viewModel: AppViewModel?
    private var hasStoppedTunnel = false
    private var isStoppingTunnel = false

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !hasStoppedTunnel, let tunnel = tunnelController else {
            sshTunnelManager?.terminateAllSynchronously()
            singBoxTunnels?.terminateAllSynchronously()
            return .terminateNow
        }
        guard !isStoppingTunnel else {
            return .terminateLater
        }
        isStoppingTunnel = true
        viewModel?.stopObserving()
        let sshManager = sshTunnelManager
        let singBoxManager = singBoxTunnels

        Task { @MainActor [weak self, viewModel] in
            await viewModel?.refreshTrafficUsageNow()
            await sshManager?.stopAll()
            await singBoxManager?.stopAll()
            await Self.stopTunnelWithTimeout(tunnel, timeoutNanoseconds: 1_500_000_000)
            self?.hasStoppedTunnel = true
            self?.isStoppingTunnel = false
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    public func applicationWillTerminate(_ notification: Notification) {
        viewModel?.stopObserving()
        sshTunnelManager?.terminateAllSynchronously()
        singBoxTunnels?.terminateAllSynchronously()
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
    private let sshTunnelManager: any SSHTunnelManaging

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
        let sshTunnels: any SSHTunnelManaging
        let singBoxTunnels: any SingBoxTunnelManaging
        let trafficObserver: any TrafficObserving
        let trafficLedgerStore: any TrafficLedgerStoring

        #if DEBUG
        if isPreviewFake {
            tunnel = FakeTunnelController()
            credentials = FakeCredentialStore()
            appDiscovery = FakeAppDiscovery()
            prober = FakeProxyProber()
            connections = FakeConnectionObserver()
            configEditor = FakeConfigEditor()
            launchAtLogin = FakeLaunchAtLoginController()
            sshTunnels = FakeSSHTunnelManager()
            singBoxTunnels = FakeSingBoxTunnelManager()
            trafficObserver = FakeTrafficObserver()
            trafficLedgerStore = FakeTrafficLedgerStore()
        } else {
            let live = LiveServiceFactory.make()
            tunnel = live.tunnel
            credentials = live.credentials
            appDiscovery = LiveAppDiscovery()
            prober = live.prober
            connections = live.connections
            configEditor = live.config
            launchAtLogin = live.launchAtLogin
            sshTunnels = live.sshTunnels
            singBoxTunnels = live.singBoxTunnels
            trafficObserver = live.trafficObserver
            trafficLedgerStore = live.trafficLedger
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
        sshTunnels = live.sshTunnels
        singBoxTunnels = live.singBoxTunnels
        trafficObserver = live.trafficObserver
        trafficLedgerStore = live.trafficLedger
        #endif

        self.tunnelController = tunnel
        self.sshTunnelManager = sshTunnels
        let vm = AppViewModel(
            tunnel: tunnel,
            credentials: credentials,
            appDiscovery: appDiscovery,
            prober: prober,
            connections: connections,
            configEditor: configEditor,
            launchAtLogin: launchAtLogin,
            sshTunnels: sshTunnels,
            singBoxTunnels: singBoxTunnels,
            trafficObserver: trafficObserver,
            trafficLedgerStore: trafficLedgerStore,
            isPreviewFakeMode: isPreviewFake
        )
        _viewModel = State(initialValue: vm)
        appDelegate.singBoxTunnels = singBoxTunnels
    }

    public var body: some Scene {
        Window("OpenProxy", id: "main") {
            OpenProxyRootView(viewModel: viewModel)
                .environment(\.locale, languageManager.locale)
                .task {
                    appDelegate.tunnelController = tunnelController
                    appDelegate.sshTunnelManager = sshTunnelManager
                    appDelegate.viewModel = viewModel
                    await viewModel.start()
                }
        }
        .defaultSize(width: 1020, height: 660)
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            MenuBarPopoverView(viewModel: viewModel)
                .environment(\.locale, languageManager.locale)
                .task {
                    appDelegate.tunnelController = tunnelController
                    appDelegate.sshTunnelManager = sshTunnelManager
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
