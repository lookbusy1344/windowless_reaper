import Foundation
import Testing
import WindowlessReaperCore

/// The engine parks in `waitUntilAwake` / `waitUntilVisible` until an
/// observer reports a transition. A wake or screen-on notification that
/// macOS does not deliver must not park the engine for good. While parked,
/// the engine re-reads the display state on `recheckClock`. A display that
/// is on proves a full wake, so a stale sleep flag is cleared.
@Suite("Missed wake recovery", .timeLimit(.minutes(1)))
struct MissedWakeRecoveryTests {
    private static let safari = BundleID("com.apple.Safari")

    private struct Rig {
        let engine: ReaperEngine
        let sleepWake: FakeSleepWake
        let powerState: FakePowerState
        let enumerator: FakeAppEnumerator
        let clock: TestClock
        let recheckClock: TestClock
    }

    private func makeRig(sleepWake: FakeSleepWake, powerState: FakePowerState) -> Rig {
        let enumerator = FakeAppEnumerator(apps: [RunningApp(bundleID: Self.safari, pid: 1)])
        let clock = TestClock()
        let recheckClock = TestClock()
        let engine = ReaperEngine(
            config: Config(
                settings: Settings.defaults,
                rules: [Self.safari: Rule(timeout: Duration(seconds: 10))]
            ),
            enumerator: enumerator,
            inspector: FakeWindowInspector(default: .none),
            terminator: FakeTerminator(),
            clock: clock,
            sleepWake: sleepWake,
            powerState: powerState,
            recheckClock: recheckClock
        )
        return Rig(
            engine: engine,
            sleepWake: sleepWake,
            powerState: powerState,
            enumerator: enumerator,
            clock: clock,
            recheckClock: recheckClock
        )
    }

    @Test("sleep flag stuck after a missed wake clears on the recheck when the display is on")
    func stuckSleepFlagClearsWhenDisplayOn() async {
        let sleepWake = FakeSleepWake()
        await sleepWake.simulateSleep()
        let rig = makeRig(sleepWake: sleepWake, powerState: FakePowerState(initiallyVisible: true))

        let task = Task { await rig.engine.run() }
        #expect(await AsyncWait.until { await rig.recheckClock.subscriberCount == 1 })
        #expect(await rig.enumerator.callCount == 0)

        await rig.recheckClock.advance(by: ReaperEngine.wakeRecheckInterval)

        #expect(await AsyncWait.until { await rig.clock.subscriberCount > 0 }, "tick stream must start after the recheck")
        #expect(await sleepWake.isAsleep() == false)
        #expect(await AsyncWait.until { await rig.recheckClock.subscriberCount == 0 }, "recheck timer must stop once running")

        task.cancel()
        #expect(await AsyncWait.awaitCompletion(of: task))
    }

    @Test("missed screen-on notification recovers on the recheck")
    func missedScreenWakeRecovers() async {
        let powerState = FakePowerState(initiallyVisible: false)
        let rig = makeRig(sleepWake: FakeSleepWake(), powerState: powerState)

        let task = Task { await rig.engine.run() }
        #expect(await AsyncWait.until { await rig.recheckClock.subscriberCount == 1 })

        // Display comes on, but no screensDidWake notification arrives.
        powerState.setHardwareVisible(true)
        #expect(powerState.isUserVisible() == false)

        await rig.recheckClock.advance(by: ReaperEngine.wakeRecheckInterval)

        #expect(await AsyncWait.until { await rig.clock.subscriberCount > 0 }, "tick stream must start after the recheck")
        #expect(await AsyncWait.until { await rig.enumerator.callCount >= 1 })

        task.cancel()
        #expect(await AsyncWait.awaitCompletion(of: task))
    }

    @Test("recheck keeps the sleep flag while the display is off")
    func recheckKeepsSleepFlagWhileDisplayOff() async {
        let sleepWake = FakeSleepWake()
        await sleepWake.simulateSleep()
        let rig = makeRig(sleepWake: sleepWake, powerState: FakePowerState(initiallyVisible: false))

        let task = Task { await rig.engine.run() }
        #expect(await AsyncWait.until { await rig.recheckClock.subscriberCount == 1 })

        for _ in 0 ..< 3 {
            await rig.recheckClock.advance(by: ReaperEngine.wakeRecheckInterval)
        }
        #expect(await AsyncWait.until { rig.powerState.refreshCount >= 3 }, "each recheck must read the display state")

        #expect(await sleepWake.isAsleep() == true, "dark wake: display off must not clear the sleep flag")
        #expect(await rig.clock.subscriberCount == 0)
        #expect(await rig.enumerator.callCount == 0)

        task.cancel()
        #expect(await AsyncWait.awaitCompletion(of: task))
    }

    @Test("first tick after a recovered wake is a grace skip")
    func recoveredWakeArmsGraceTick() async {
        let sleepWake = FakeSleepWake()
        await sleepWake.simulateSleep()
        _ = await sleepWake.consumeGraceTick()
        let rig = makeRig(sleepWake: sleepWake, powerState: FakePowerState(initiallyVisible: true))

        let task = Task { await rig.engine.run() }
        #expect(await AsyncWait.until { await rig.recheckClock.subscriberCount == 1 })

        await rig.recheckClock.advance(by: ReaperEngine.wakeRecheckInterval)
        #expect(await AsyncWait.until { await rig.clock.subscriberCount > 0 })

        // The epoch's immediate tick consumed the grace flag: no enumeration.
        #expect(await rig.enumerator.callCount == 0, "AX grace period must apply after a recovered wake")
        await rig.clock.advance(by: Duration(seconds: 1))
        #expect(await AsyncWait.until { await rig.enumerator.callCount == 1 })

        task.cancel()
        #expect(await AsyncWait.awaitCompletion(of: task))
    }
}
