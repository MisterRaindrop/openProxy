import Foundation
import IOKit.pwr_mgt
import IOKit.ps
import OpenProxyCore
import Synchronization

public enum KeepAwakePreferences {
    public static let keepSystemAwakeKey = "openproxy.keepSystemAwake"
    public static let pauseOnLowBatteryKey = "openproxy.keepAwakePauseOnLowBattery"

    public static var keepSystemAwake: Bool {
        get { UserDefaults.standard.bool(forKey: keepSystemAwakeKey) }
        set { UserDefaults.standard.set(newValue, forKey: keepSystemAwakeKey) }
    }

    public static var pauseOnLowBattery: Bool {
        get {
            if UserDefaults.standard.object(forKey: pauseOnLowBatteryKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: pauseOnLowBatteryKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: pauseOnLowBatteryKey) }
    }
}

public final class PowerAssertionManager: PowerAssertionControlling, Sendable {
    private struct State {
        var isEnabled = false
        var pauseOnLowBattery = true
        var assertionID: IOPMAssertionID?
        var nextSequence: UInt64 = 1
        var lastStatus = PowerAssertionStatus()
        var listeners: [UUID: AsyncStream<PowerAssertionStatus>.Continuation] = [:]
        var isTerminated = false

        mutating func releaseAssertion() -> PowerAssertionFailure? {
            guard let assertionID else { return nil }
            let result = IOPMAssertionRelease(assertionID)
            if PowerAssertionManager.isConfirmedReleasedOrMissing(result) {
                self.assertionID = nil
                return nil
            }
            // Retain assertionID on transient release errors so subsequent updates or
            // shutdown retry releasing it without allocating a duplicate assertion.
            return .releaseFailed(code: result)
        }

        mutating func updateStatusIfChanged(
            isEnabled: Bool,
            isHoldingAssertion: Bool,
            pausedForLowBattery: Bool,
            failure: PowerAssertionFailure?
        ) -> PowerAssertionStatus? {
            let candidate = PowerAssertionStatus(
                isEnabled: isEnabled,
                isHoldingAssertion: isHoldingAssertion,
                pausedForLowBattery: pausedForLowBattery,
                failure: failure,
                sequence: lastStatus.sequence
            )
            guard !candidate.hasSameState(as: lastStatus) else { return nil }
            let seq = nextSequence
            nextSequence &+= 1
            let next = PowerAssertionStatus(
                isEnabled: isEnabled,
                isHoldingAssertion: isHoldingAssertion,
                pausedForLowBattery: pausedForLowBattery,
                failure: failure,
                sequence: seq
            )
            lastStatus = next
            return next
        }
    }

    internal static func isConfirmedReleasedOrMissing(_ result: IOReturn) -> Bool {
        // pmconfigd returns kIOReturnBadArgument when an assertion ID is no longer registered.
        result == kIOReturnSuccess
            || result == kIOReturnBadArgument
            || result == kIOReturnInvalid
            || result == kIOReturnNotFound
    }

    private let state = Mutex(State())
    private let observer = WeakBox()

    public init() {
        Self.onMain { [weak self] in
            guard let self, !self.state.withLock({ $0.isTerminated }) else { return }
            self.observer.start(self)
            // An off-main caller may have enabled the assertion before registration.
            self.update()
        }
    }

    deinit {
        releaseSynchronously()
    }

    public func currentStatus() async -> PowerAssertionStatus {
        state.withLock { $0.lastStatus }
    }

    public func statusStream() async -> AsyncStream<PowerAssertionStatus> {
        let (stream, continuation) = AsyncStream<PowerAssertionStatus>.makeStream()
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { $0.listeners[id] = nil }
        }
        let terminated = state.withLock { state in
            continuation.yield(state.lastStatus)
            if !state.isTerminated { state.listeners[id] = continuation }
            return state.isTerminated
        }
        if terminated { continuation.finish() }
        return stream
    }

    public func setEnabled(_ enabled: Bool) async {
        update { $0.isEnabled = enabled }
    }

    public func setPauseOnLowBattery(_ enabled: Bool) async {
        update { $0.pauseOnLowBattery = enabled }
    }

    private func update(_ change: (inout State) -> Void = { _ in }) {
        state.withLock { state in
            guard !state.isTerminated else { return }
            change(&state)
            let power = state.isEnabled && state.pauseOnLowBattery
                ? Self.powerSource() : (isOnBattery: false, batteryPercentage: nil)
            let desired = PowerAssertionPolicy.evaluate(
                isEnabled: state.isEnabled,
                pauseOnLowBattery: state.pauseOnLowBattery,
                isOnBattery: power.isOnBattery,
                batteryPercentage: power.batteryPercentage
            )
            var failure: PowerAssertionFailure?
            if !desired.isHoldingAssertion {
                failure = state.releaseAssertion()
            } else if state.assertionID == nil {
                var id: IOPMAssertionID = 0
                let result = IOPMAssertionCreateWithName(
                    kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    "OpenProxy Always-On Proxy Routing" as CFString,
                    &id
                )
                if result == kIOReturnSuccess {
                    state.assertionID = id
                } else {
                    state.assertionID = nil
                    failure = .acquireFailed(code: result)
                }
            }

            if let status = state.updateStatusIfChanged(
                isEnabled: desired.isEnabled,
                isHoldingAssertion: state.assertionID != nil,
                pausedForLowBattery: desired.pausedForLowBattery,
                failure: failure
            ) {
                for listener in state.listeners.values { listener.yield(status) }
            }
        }
    }

    public nonisolated func releaseSynchronously() {
        let listeners = state.withLock { state -> [AsyncStream<PowerAssertionStatus>.Continuation]? in
            if state.isTerminated {
                let failure = state.releaseAssertion()
                _ = state.updateStatusIfChanged(
                    isEnabled: false,
                    isHoldingAssertion: state.assertionID != nil,
                    pausedForLowBattery: false,
                    failure: failure
                )
                return nil
            }
            state.isTerminated = true
            state.isEnabled = false
            let failure = state.releaseAssertion()
            let listeners = Array(state.listeners.values)
            state.listeners.removeAll()
            if let finalStatus = state.updateStatusIfChanged(
                isEnabled: false,
                isHoldingAssertion: state.assertionID != nil,
                pausedForLowBattery: false,
                failure: failure
            ) {
                for listener in listeners { listener.yield(finalStatus) }
            }
            return listeners
        }
        guard let listeners else { return }
        Self.onMain { [observer] in observer.stop() }
        // finish() invokes onTermination, which takes the same mutex.
        for listener in listeners { listener.finish() }
    }

    private static func powerSource() -> (isOnBattery: Bool, batteryPercentage: Int?) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return (false, nil) }

        for source in sources {
            guard let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  details[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  details[kIOPSIsPresentKey] as? Bool != false else { continue }
            let onBattery = details[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue
            guard let current = details[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = details[kIOPSMaxCapacityKey] as? Int, maximum > 0
            else { return (onBattery, nil) }
            let percentage = Double(current) * 100 / Double(maximum)
            return (onBattery, Int(min(100, max(0, percentage))))
        }
        return (false, nil)
    }

    private static func onMain(_ action: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { action() }
        } else {
            DispatchQueue.main.async(execute: action)
        }
    }

    // Serialize callback access and context disposal on the source's own run loop.
    @MainActor
    private final class WeakBox {
        private weak var manager: PowerAssertionManager?
        private var observation: (source: CFRunLoopSource, context: Unmanaged<WeakBox>)?
        private var fallbackTimer: Timer?

        nonisolated init() {}

        func start(_ manager: PowerAssertionManager) {
            self.manager = manager
            let context = Unmanaged.passRetained(self)
            if let source = IOPSNotificationCreateRunLoopSource({ pointer in
                guard let pointer else { return }
                let box = Unmanaged<WeakBox>.fromOpaque(pointer).takeUnretainedValue()
                MainActor.assumeIsolated { box.manager?.update() }
            }, context.toOpaque())?.takeRetainedValue() {
                observation = (source, context)
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
                return
            }
            context.release()
            // Fallback to periodic polling if power-source notification registration fails.
            let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.manager?.update()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            fallbackTimer = timer
        }

        func stop() {
            fallbackTimer?.invalidate()
            fallbackTimer = nil
            guard let observation else { return }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), observation.source, .commonModes)
            CFRunLoopSourceInvalidate(observation.source)
            self.observation = nil
            observation.context.release()
        }
    }
}
