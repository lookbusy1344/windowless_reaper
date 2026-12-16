import CoreGraphics
import Foundation
import Logging
import Synchronization

/// Reads whether the display hardware is awake.
public protocol DisplayStateSource: Sendable {
    func isDisplayAwake() -> Bool
}

/// Production `DisplayStateSource`: `CGDisplayIsAsleep` on the main display.
public struct MainDisplayState: DisplayStateSource {
    public init() {}

    public func isDisplayAwake() -> Bool {
        CGDisplayIsAsleep(CGMainDisplayID()) == 0
    }
}

/// Production `SystemPowerStateObserver`. Reads the display state every
/// `pollInterval` and emits a transition when it changes.
///
/// macOS posts `NSWorkspace.screensDidSleepNotification` and
/// `screensDidWakeNotification` only to a process that runs the AppKit event
/// loop (`NSApp.run()`). The daemon does not run it, so it polls the display.
/// A display that is asleep reads as not visible. This covers display sleep
/// while the system is awake, and dark wake.
///
/// The poll timer pauses during system sleep. The system sleep and wake
/// signals come from `SleepWakeObserver`.
///
/// Only the main display is read. A secondary display that is asleep while
/// the main display is awake reads as visible.
///
/// **Lifecycle**: call `start()` once before the engine loop and `stop()`
/// once after. `isUserVisible()` is safe to call at any time. It reads a
/// `Mutex`-guarded bool and does not hop to an actor.
public final class DisplayStatePoller: SystemPowerStateObserver {
    /// Bounds the delay between a display change and the engine response.
    /// One `CGDisplayIsAsleep` call costs microseconds.
    public static let pollInterval = Duration(seconds: 2)

    private struct State {
        var visible: Bool
        var waiters: [UUID: AsyncStream<Bool>.Continuation] = [:]
        var pollTask: Task<Void, Never>?
    }

    private let state: Mutex<State>
    private let display: any DisplayStateSource
    private let clock: any Clock
    private let logger: Logger

    public init(
        display: any DisplayStateSource = MainDisplayState(),
        clock: any Clock = SystemClock(),
        logger: Logger = Logger(label: "wreaper.power")
    ) {
        state = Mutex(State(visible: display.isDisplayAwake()))
        self.display = display
        self.clock = clock
        self.logger = logger
    }

    public nonisolated func isUserVisible() -> Bool {
        state.withLock { $0.visible }
    }

    public func transitions() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let id = UUID()
            let current = state.withLock { s -> Bool in
                s.waiters[id] = continuation
                return s.visible
            }
            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in
                self?.state.withLock { $0.waiters[id] = nil }
            }
        }
    }

    public func refresh() {
        transition(to: display.isDisplayAwake())
    }

    public func start() async {
        let started = state.withLock { s -> Bool in
            guard s.pollTask == nil else { return false }
            let ticks = clock.tickStream(interval: Self.pollInterval)
            s.pollTask = Task { [weak self] in
                for await _ in ticks {
                    self?.refresh()
                }
            }
            return true
        }
        if started {
            logger.notice("display poll started video=\(isUserVisible() ? "on" : "off")")
        }
    }

    public func stop() async {
        let snapshot = state.withLock { s -> (task: Task<Void, Never>?, waiters: [AsyncStream<Bool>.Continuation]) in
            let task = s.pollTask
            s.pollTask = nil
            let waiters = Array(s.waiters.values)
            s.waiters.removeAll()
            return (task, waiters)
        }
        snapshot.task?.cancel()
        await snapshot.task?.value
        for w in snapshot.waiters {
            w.finish()
        }
    }

    private func transition(to newValue: Bool) {
        let snapshot = state.withLock { s -> (changed: Bool, waiters: [AsyncStream<Bool>.Continuation]) in
            let changed = s.visible != newValue
            s.visible = newValue
            return (changed, Array(s.waiters.values))
        }
        if snapshot.changed {
            logger.notice("power state video=\(newValue ? "on" : "off")")
            for w in snapshot.waiters {
                w.yield(newValue)
            }
        }
    }
}
