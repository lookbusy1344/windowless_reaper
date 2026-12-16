import AppKit
import Testing
import WindowlessReaperCore

/// `clearAsleep()` stands in for a missed wake notification. Each observer
/// must leave the same state as a real wake: awake, grace tick armed, and
/// `true` sent to subscribers. The IOKit cases are in `IOKitSleepWakeTests`.
@Suite("clearAsleep", .timeLimit(.minutes(1)))
struct ClearAsleepTests {
    @Test("NSWorkspace: clears the flag set by willSleepNotification")
    func workspaceClearsSleep() async {
        let observer = NSWorkspaceSleepWake()
        await observer.start()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(observer.isAsleep() == true)
        var iterator = observer.transitions().makeAsyncIterator()
        #expect(await iterator.next() == false)

        await observer.clearAsleep()

        #expect(observer.isAsleep() == false)
        #expect(observer.consumeGraceTick() == true)
        #expect(await iterator.next() == true)
        await observer.stop()
    }

    @Test("Composite: clears every child")
    func compositeClearsAllChildren() async {
        let a = FakeSleepWake()
        let b = FakeSleepWake()
        await a.simulateSleep()
        await b.simulateSleep()
        let composite = CompositeSleepWakeObserver([a, b])

        await composite.clearAsleep()

        #expect(await a.isAsleep() == false)
        #expect(await b.isAsleep() == false)
        #expect(await composite.isAsleep() == false)
    }
}
