import Foundation
import Synchronization
import Testing
import WindowlessReaperCore

/// macOS delivers `screensDidSleep` / `screensDidWake` only to a process
/// that runs `NSApp.run()`. The daemon reads the display state on a timer
/// instead. These tests drive the poller with a fake display and a test
/// clock.
@Suite("Display state poller", .timeLimit(.minutes(1)))
struct DisplayStatePollerTests {
    /// Collects every value that a `transitions()` stream emits.
    private final class Recorder: Sendable {
        private let values = Mutex<[Bool]>([])
        private let finished = Mutex(false)

        func listen(to stream: AsyncStream<Bool>) -> Task<Void, Never> {
            Task {
                for await value in stream {
                    values.withLock { $0.append(value) }
                }
                finished.withLock { $0 = true }
            }
        }

        var snapshot: [Bool] {
            values.withLock { $0 }
        }

        var isFinished: Bool {
            finished.withLock { $0 }
        }
    }

    @Test("initial state comes from the display", arguments: [true, false])
    func seedsFromDisplay(awake: Bool) {
        let poller = DisplayStatePoller(display: FakeDisplayState(awake: awake), clock: TestClock())
        #expect(poller.isUserVisible() == awake)
    }

    @Test("display sleep while the system is awake is reported on the next poll")
    func displaySleepReported() async {
        let display = FakeDisplayState(awake: true)
        let clock = TestClock()
        let poller = DisplayStatePoller(display: display, clock: clock)
        let recorder = Recorder()
        let listener = recorder.listen(to: poller.transitions())
        await poller.start()
        #expect(await AsyncWait.until { await clock.subscriberCount == 1 })

        display.set(awake: false)
        #expect(poller.isUserVisible() == true, "state changes only on a poll")
        await clock.advance(by: DisplayStatePoller.pollInterval)

        #expect(await AsyncWait.until { recorder.snapshot == [true, false] })
        #expect(poller.isUserVisible() == false)

        await poller.stop()
        listener.cancel()
    }

    @Test("display wake is reported on the next poll")
    func displayWakeReported() async {
        let display = FakeDisplayState(awake: false)
        let clock = TestClock()
        let poller = DisplayStatePoller(display: display, clock: clock)
        let recorder = Recorder()
        let listener = recorder.listen(to: poller.transitions())
        await poller.start()
        #expect(await AsyncWait.until { await clock.subscriberCount == 1 })

        display.set(awake: true)
        await clock.advance(by: DisplayStatePoller.pollInterval)

        #expect(await AsyncWait.until { recorder.snapshot == [false, true] })
        #expect(poller.isUserVisible() == true)

        await poller.stop()
        listener.cancel()
    }

    @Test("polls with no change emit nothing")
    func unchangedStateEmitsNothing() async {
        let display = FakeDisplayState(awake: true)
        let clock = TestClock()
        let poller = DisplayStatePoller(display: display, clock: clock)
        let recorder = Recorder()
        let listener = recorder.listen(to: poller.transitions())
        await poller.start()
        #expect(await AsyncWait.until { await clock.subscriberCount == 1 })

        let unchangedPolls = 3
        let readsBefore = display.readCount
        for _ in 0 ..< unchangedPolls {
            await clock.advance(by: DisplayStatePoller.pollInterval)
        }
        #expect(await AsyncWait.until { display.readCount == readsBefore + unchangedPolls })
        #expect(recorder.snapshot == [true])

        display.set(awake: false)
        await clock.advance(by: DisplayStatePoller.pollInterval)
        #expect(await AsyncWait.until { recorder.snapshot == [true, false] })
        display.set(awake: true)
        await clock.advance(by: DisplayStatePoller.pollInterval)
        #expect(await AsyncWait.until { recorder.snapshot == [true, false, true] })

        await poller.stop()
        listener.cancel()
    }

    @Test("start twice runs one poll timer, and stop ends it and the streams")
    func startIdempotentStopEnds() async {
        let clock = TestClock()
        let poller = DisplayStatePoller(display: FakeDisplayState(awake: true), clock: clock)
        let recorder = Recorder()
        _ = recorder.listen(to: poller.transitions())

        await poller.start()
        await poller.start()
        #expect(await AsyncWait.until { await clock.subscriberCount == 1 })
        #expect(await clock.subscriberCount == 1)

        await poller.stop()
        #expect(await AsyncWait.until { await clock.subscriberCount == 0 })
        #expect(await AsyncWait.until { recorder.isFinished })
    }

    @Test("engine stops ticking when the display sleeps and resumes when it wakes")
    func engineFollowsDisplay() async {
        let safari = BundleID("com.apple.Safari")
        let enumerator = FakeAppEnumerator(apps: [RunningApp(bundleID: safari, pid: 1)])
        let tickClock = TestClock()
        let pollClock = TestClock()
        let display = FakeDisplayState(awake: true)
        let engine = ReaperEngine(
            config: Config(settings: Settings.defaults, rules: [safari: Rule(timeout: Duration(seconds: 10))]),
            enumerator: enumerator,
            inspector: FakeWindowInspector(default: .visible),
            terminator: FakeTerminator(),
            clock: tickClock,
            sleepWake: FakeSleepWake(),
            powerState: DisplayStatePoller(display: display, clock: pollClock)
        )

        let task = Task { await engine.run() }
        #expect(await AsyncWait.until { await tickClock.subscriberCount == 1 })
        #expect(await AsyncWait.until { await pollClock.subscriberCount == 1 })
        #expect(await AsyncWait.until { await enumerator.callCount == 1 })

        display.set(awake: false)
        await pollClock.advance(by: DisplayStatePoller.pollInterval)
        #expect(await AsyncWait.until { await tickClock.subscriberCount == 0 }, "tick stream must stop while the display sleeps")
        await tickClock.advance(by: Duration(seconds: 30))
        #expect(await enumerator.callCount == 1, "no enumeration while the display sleeps")

        display.set(awake: true)
        await pollClock.advance(by: DisplayStatePoller.pollInterval)
        #expect(await AsyncWait.until { await enumerator.callCount == 2 }, "epoch on wake scans at once")

        task.cancel()
        #expect(await AsyncWait.awaitCompletion(of: task))
    }
}
