import CoreWLAN
import Network
import OpenProxyCore

public actor WiFiProfileWatcher {
    private var observation: Task<Void, Never>?

    public init() {}

    deinit { observation?.cancel() }

    /// Delivers the initial state (including nil), then changes in order. Starting again
    /// replaces the subscription. The owner decides whether to activate a matching profile.
    public func start(onSSIDChange: @escaping @Sendable (String?) async -> Void) {
        stop()
        observation = Task {
            let monitor = NWPathMonitor()
            defer { monitor.cancel() }
            var hasSample = false
            var previous: String?
            for await path in monitor {
                guard !Task.isCancelled else { break }
                let ssid = Self.ssid(for: path)
                guard !hasSample || previous != ssid else { continue }
                hasSample = true
                previous = ssid
                await onSSIDChange(ssid)
            }
        }
    }

    public func stop() {
        observation?.cancel()
        observation = nil
    }

    public static func matchingProfile(for ssid: String?, in profiles: [RoutingProfile]) -> RoutingProfile? {
        guard let ssid, !ssid.isEmpty else { return nil }
        return profiles.first { $0.ssidTriggers.contains(ssid) }
    }

    private static func ssid(for path: NWPath) -> String? {
        guard path.status == .satisfied, path.usesInterfaceType(.wifi),
              let ssid = CWWiFiClient.shared().interface()?.ssid(), !ssid.isEmpty else { return nil }
        return ssid
    }
}
