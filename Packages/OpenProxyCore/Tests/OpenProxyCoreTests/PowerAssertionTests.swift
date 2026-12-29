import Testing
@testable import OpenProxyCore

@Suite("Power Assertion Keep-Awake Policy and Fake Controller")
struct PowerAssertionTests {
    private let disabled = PowerAssertionStatus(
        isEnabled: false, isHoldingAssertion: false, pausedForLowBattery: false
    )
    private let holding = PowerAssertionStatus(
        isEnabled: true, isHoldingAssertion: true, pausedForLowBattery: false
    )
    private let paused = PowerAssertionStatus(
        isEnabled: true, isHoldingAssertion: false, pausedForLowBattery: true
    )

    @Test("Keep-awake pauses only on battery at or below 20% when auto-pause is enabled")
    func lowBatteryPolicy() {
        func evaluate(
            isEnabled: Bool = true,
            pauseOnLowBattery: Bool = true,
            isOnBattery: Bool,
            batteryPercentage: Int?
        ) -> PowerAssertionStatus {
            PowerAssertionPolicy.evaluate(
                isEnabled: isEnabled,
                pauseOnLowBattery: pauseOnLowBattery,
                isOnBattery: isOnBattery,
                batteryPercentage: batteryPercentage
            )
        }

        #expect(PowerAssertionPolicy.defaultLowBatteryThreshold == 20)
        #expect(evaluate(isEnabled: false, isOnBattery: false, batteryPercentage: 10).hasSameState(as: disabled))
        #expect(evaluate(isEnabled: false, isOnBattery: true, batteryPercentage: 10).hasSameState(as: disabled))
        #expect(evaluate(isOnBattery: false, batteryPercentage: 10).hasSameState(as: holding))
        #expect(evaluate(isOnBattery: false, batteryPercentage: nil).hasSameState(as: holding))
        #expect(evaluate(isOnBattery: true, batteryPercentage: nil).hasSameState(as: holding))
        #expect(evaluate(isOnBattery: true, batteryPercentage: 21).hasSameState(as: holding))

        for percentage in [20, 15, 0] {
            #expect(evaluate(isOnBattery: true, batteryPercentage: percentage).hasSameState(as: paused))
            #expect(evaluate(
                pauseOnLowBattery: false, isOnBattery: true, batteryPercentage: percentage
            ).hasSameState(as: holding))
        }
    }

    @Test("Fake controller reports monotonic status transitions and terminates cleanly on release", .timeLimit(.minutes(1)))
    func fakeControllerLifecycle() async {
        let controller = FakePowerAssertionController()
        let initial = await controller.currentStatus()
        #expect(initial.hasSameState(as: disabled))
        #expect(initial.sequence == 0)

        let updates = await controller.statusStream()

        await controller.setEnabled(true)
        await controller.setEnabled(true) // idempotent repeated enable
        let active = await controller.currentStatus()
        #expect(active.hasSameState(as: holding))
        #expect(active.sequence > initial.sequence)

        await controller.simulatePowerSource(isOnBattery: true, batteryPercentage: 15)
        let lowBatteryPaused = await controller.currentStatus()
        #expect(lowBatteryPaused.hasSameState(as: paused))
        #expect(lowBatteryPaused.sequence > active.sequence)

        await controller.setPauseOnLowBattery(false)
        let resumed = await controller.currentStatus()
        #expect(resumed.hasSameState(as: holding))
        #expect(resumed.sequence > lowBatteryPaused.sequence)

        await controller.setPauseOnLowBattery(true)
        let pausedAgain = await controller.currentStatus()
        #expect(pausedAgain.hasSameState(as: paused))
        #expect(pausedAgain.sequence > resumed.sequence)

        await controller.simulatePowerSource(isOnBattery: false, batteryPercentage: 15)
        let backOnAC = await controller.currentStatus()
        #expect(backOnAC.hasSameState(as: holding))
        #expect(backOnAC.sequence > pausedAgain.sequence)

        await controller.setEnabled(false)
        await controller.setEnabled(false) // idempotent repeated disable
        let turnedOff = await controller.currentStatus()
        #expect(turnedOff.hasSameState(as: disabled))
        #expect(turnedOff.sequence > backOnAC.sequence)

        await controller.setEnabled(true)
        let reEnabled = await controller.currentStatus()
        #expect(reEnabled.hasSameState(as: holding))
        #expect(reEnabled.sequence > turnedOff.sequence)

        #expect(controller.synchronousReleaseCount == 0)
        controller.releaseSynchronously()
        controller.releaseSynchronously() // repeated synchronous release is safe
        #expect(controller.synchronousReleaseCount == 2)
        let afterRelease = await controller.currentStatus()
        #expect(afterRelease.hasSameState(as: disabled))
        #expect(afterRelease.sequence > reEnabled.sequence)

        // Post-termination updates must not re-enable or re-hold an assertion.
        await controller.setEnabled(true)
        await controller.simulatePowerSource(isOnBattery: false, batteryPercentage: 100)
        #expect(await controller.currentStatus() == afterRelease)

        // Pre-termination stream yields strictly monotonic updates ending in disabled and finishes.
        var streamed: [PowerAssertionStatus] = []
        for await status in updates {
            streamed.append(status)
        }
        #expect(streamed.first?.hasSameState(as: disabled) == true)
        #expect(streamed.last == afterRelease)
        for pair in zip(streamed, streamed.dropFirst()) {
            #expect(pair.1.sequence > pair.0.sequence)
        }

        let postTerminationStream = await controller.statusStream()
        var postStates: [PowerAssertionStatus] = []
        for await status in postTerminationStream {
            postStates.append(status)
        }
        #expect(postStates == [afterRelease])
    }

    @Test("Acquire and release failures including shutdown retry update status accurately", .timeLimit(.minutes(1)))
    func failureSemantics() async {
        let controller = FakePowerAssertionController()
        await controller.setSimulatedAcquireFailureCode(-536870212)
        await controller.setEnabled(true)

        let failedAcquire = await controller.currentStatus()
        #expect(failedAcquire.isEnabled)
        #expect(!failedAcquire.isHoldingAssertion)
        #expect(failedAcquire.failure == .acquireFailed(code: -536870212))

        // Recover once system acquire succeeds.
        await controller.setSimulatedAcquireFailureCode(nil)
        await controller.setEnabled(false)
        await controller.setEnabled(true)
        #expect((await controller.currentStatus()).hasSameState(as: holding))

        // Release failure retains holding state until release succeeds.
        await controller.setSimulatedReleaseFailureCode(-536870199)
        await controller.setEnabled(false)
        let failedRelease = await controller.currentStatus()
        #expect(!failedRelease.isEnabled)
        #expect(failedRelease.isHoldingAssertion)
        #expect(failedRelease.failure == .releaseFailed(code: -536870199))

        await controller.setSimulatedReleaseFailureCode(nil)
        await controller.setEnabled(false)
        #expect((await controller.currentStatus()).hasSameState(as: disabled))

        // Shutdown release failure followed by a successful synchronous retry clears stale failure status.
        await controller.setEnabled(true)
        #expect((await controller.currentStatus()).hasSameState(as: holding))
        await controller.setSimulatedReleaseFailureCode(-536870199)
        controller.releaseSynchronously()
        let failedShutdown = await controller.currentStatus()
        #expect(!failedShutdown.isEnabled)
        #expect(failedShutdown.isHoldingAssertion)
        #expect(failedShutdown.failure == .releaseFailed(code: -536870199))

        await controller.setSimulatedReleaseFailureCode(nil)
        controller.releaseSynchronously()
        let recoveredShutdown = await controller.currentStatus()
        #expect(recoveredShutdown.hasSameState(as: disabled))
        #expect(recoveredShutdown.sequence > failedShutdown.sequence)
    }

    @Test("Canceling a suspended stream observer unregisters its listener cleanly", .timeLimit(.minutes(1)))
    func streamCancellationAndRapidToggles() async {
        let controller = FakePowerAssertionController()
        let (readyStream, readyContinuation) = AsyncStream<Void>.makeStream()

        let observerTask = Task {
            let stream = await controller.statusStream()
            var iterator = stream.makeAsyncIterator()
            let initial = await iterator.next()
            #expect(initial?.hasSameState(as: disabled) == true)
            readyContinuation.finish()
            #expect(!Task.isCancelled)
            let afterCancel = await iterator.next()
            #expect(afterCancel == nil)
        }

        for await _ in readyStream {}
        // Allow the observer task to enter its suspended `iterator.next()` call before canceling.
        try? await Task.sleep(for: .milliseconds(20))
        #expect(controller.activeListenerCount == 1)

        observerTask.cancel()
        await observerTask.value

        // Wait briefly for AsyncStream's onTermination handler to unregister the listener.
        for _ in 0..<50 where controller.activeListenerCount > 0 {
            await Task.yield()
        }
        #expect(controller.activeListenerCount == 0)

        for index in 0..<10 {
            await controller.setEnabled(index.isMultiple(of: 2))
        }
        // index 9 -> false
        #expect((await controller.currentStatus()).hasSameState(as: disabled))
        await controller.setEnabled(true)
        #expect((await controller.currentStatus()).hasSameState(as: holding))
    }
}
