import Foundation
import OpenProxyCore
import ServiceManagement

public final class LaunchAtLoginManager: LaunchAtLoginControlling, Sendable {
    public init() {}

    public var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    public func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        let status = service.status
        if enabled {
            guard status != .enabled else { return }
            // A pending item is already registered. Re-registering cannot grant consent.
            if status != .requiresApproval { try service.register() }
            if service.status == .requiresApproval { throw LoginError.requiresApproval }
        } else if status == .enabled || status == .requiresApproval {
            try service.unregister()
        }
    }

    private enum LoginError: LocalizedError {
        case requiresApproval

        var errorDescription: String? {
            "请在“系统设置 → 通用 → 登录项与扩展”中允许 OpenProxy 登录时启动"
        }
    }
}
