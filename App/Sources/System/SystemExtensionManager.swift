import Foundation
import OpenProxyCore
import SystemExtensions

/// One delegate per request keeps activation, status queries and removal independent.
final class SystemExtensionManager: NSObject, OSSystemExtensionRequestDelegate, Sendable {
    enum Operation: Sendable {
        case inspect, activate, deactivate
    }

    private let operation: Operation
    private let expectedBuildVersion: String?
    private let updates: AsyncThrowingStream<TunnelState, Error>.Continuation

    private init(
        _ operation: Operation,
        expectedBuildVersion: String? = nil,
        updates: AsyncThrowingStream<TunnelState, Error>.Continuation
    ) {
        self.operation = operation
        self.expectedBuildVersion = expectedBuildVersion
        self.updates = updates
    }

    static func perform(
        _ operation: Operation, identifier: String,
        expectedBuildVersion: String? = nil,
        onState: @Sendable (TunnelState) async -> Void
    ) async throws {
        let request: OSSystemExtensionRequest
        switch operation {
        case .inspect:
            request = .propertiesRequest(forExtensionWithIdentifier: identifier, queue: .main)
        case .activate:
            request = .activationRequest(forExtensionWithIdentifier: identifier, queue: .main)
        case .deactivate:
            request = .deactivationRequest(forExtensionWithIdentifier: identifier, queue: .main)
        }

        let (stream, updates) = AsyncThrowingStream<TunnelState, Error>.makeStream()
        let delegate = SystemExtensionManager(operation, expectedBuildVersion: expectedBuildVersion, updates: updates)
        request.delegate = delegate
        // OSSystemExtensionRequest.delegate is weak, including during the approval prompt.
        defer { withExtendedLifetime((request, delegate)) {} }
        if operation != .inspect { updates.yield(.activating) }
        OSSystemExtensionManager.shared.submitRequest(request)
        for try await state in stream { await onState(state) }
        try Task.checkCancellation()
    }

    func request(
        _ request: OSSystemExtensionRequest,
        actionForReplacingExtension existing: OSSystemExtensionProperties,
        withExtension replacement: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        guard existing.bundleIdentifier == request.identifier,
              replacement.bundleIdentifier == request.identifier else { return .cancel }
        return .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        updates.yield(.needsExtensionApproval)
    }

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        if properties.contains(where: \.isAwaitingUserApproval) {
            updates.yield(.needsExtensionApproval)
        } else if let active = properties.first(where: { $0.isEnabled && !$0.isUninstalling }) {
            if let expected = expectedBuildVersion, !expected.isEmpty, active.bundleVersion != expected {
                // Trigger seamless in-place replacement when the app bundles a newer extension build.
                let upgrade = OSSystemExtensionRequest.activationRequest(
                    forExtensionWithIdentifier: request.identifier,
                    queue: .main
                )
                upgrade.delegate = self
                updates.yield(.activating)
                OSSystemExtensionManager.shared.submitRequest(upgrade)
                return
            }
            updates.yield(.stopped)
        } else if properties.contains(where: \.isUninstalling) {
            updates.yield(.needsRestart)
        } else {
            updates.yield(.notInstalled)
        }
        updates.finish()
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        switch result {
        case .completed:
            updates.yield(operation == .deactivate ? .notInstalled : .stopped)
        case .willCompleteAfterReboot:
            updates.yield(.needsRestart)
        @unknown default:
            updates.yield(.error("系统扩展返回了未知状态"))
        }
        updates.finish()
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: any Error) {
        updates.yield(.error(error.localizedDescription))
        updates.finish(throwing: error)
    }
}
