import Foundation
import Synchronization
import WindowlessReaperCore

/// Test-only `SleepWakeObserver` that does **not** yield the current state
/// when a subscriber attaches. Tests drive emissions explicitly via `emit(_:)`,
/// which makes the ordering of child events deterministic — required for
/// reproducing races between observers that report sleep state at different
/// times (e.g. IOKit vs NSWorkspace).
public final class ManualSleepWake: SleepWakeObserver {
    private struct State {
        var asleep: Bool
        var waiters: [UUID: AsyncStream<Bool>.Continuation] = [:]
    }

    private let state: Mutex<State>

    public init(asleep: Bool) {
        state = Mutex(State(asleep: asleep))
    }

    public func start() async {}
    public func stop() async {
        let drained = state.withLock { s -> [AsyncStream<Bool>.Continuation] in
            let copy = Array(s.waiters.values)
            s.waiters.removeAll()
            return copy
        }
        for w in drained {
            w.finish()
        }
    }

    public func consumeGraceTick() async -> Bool {
        false
    }

    public func clearAsleep() async {
        await emit(awake: true)
    }

    public func isAsleep() async -> Bool {
        state.withLock { $0.asleep }
    }

    /// Push a value to every active subscriber and update the recorded state.
    public func emit(awake: Bool) async {
        let waiters = state.withLock { s -> [AsyncStream<Bool>.Continuation] in
            s.asleep = !awake
            return Array(s.waiters.values)
        }
        for w in waiters {
            w.yield(awake)
        }
    }

    public func transitions() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let id = UUID()
            state.withLock { $0.waiters[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                self?.state.withLock { $0.waiters[id] = nil }
            }
        }
    }

    /// Test-only: number of active transition subscribers.
    public var waiterCount: Int {
        state.withLock { $0.waiters.count }
    }
}
