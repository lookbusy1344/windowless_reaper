import Foundation
import Synchronization
import WindowlessReaperCore

// MARK: - Clock

/// Virtual clock for time-sensitive tests. Advances only when `advance(by:)`
/// is called — wall-clock time is irrelevant. Proves that elapsed-time
/// semantics in the engine are decoupled from real time.
public final class TestClock: Clock, @unchecked Sendable {
    private struct State {
        var currentInstant: SuspendingClock.Instant
        var currentContinuous: ContinuousClock.Instant
        var continuations: [UUID: AsyncStream<SuspendingClock.Instant>.Continuation] = [:]
        var terminationCount = 0
    }

    private final class Storage: @unchecked Sendable {
        let state = Mutex(State(currentInstant: SuspendingClock.now, currentContinuous: ContinuousClock.now))
    }

    private let storage = Storage()

    public init() {}

    public func now() async -> SuspendingClock.Instant {
        storage.state.withLock { $0.currentInstant }
    }

    public func continuousNow() async -> ContinuousClock.Instant {
        storage.state.withLock { $0.currentContinuous }
    }

    /// Advance both suspending and continuous clocks — models normal wall-time progress.
    public func advance(by duration: Duration) async {
        let continuations: [AsyncStream<SuspendingClock.Instant>.Continuation] = storage.state.withLock { state in
            state.currentInstant = state.currentInstant.advanced(by: .seconds(duration.seconds))
            state.currentContinuous = state.currentContinuous.advanced(by: .seconds(duration.seconds))
            return Array(state.continuations.values)
        }
        let currentInstant = await now()
        for continuation in continuations {
            continuation.yield(currentInstant)
        }
    }

    /// Advance only the continuous clock — models system sleep, where wall
    /// time elapses but the suspending clock pauses. Used to exercise the
    /// engine's implicit-wake (clock-drift) detection.
    public func advanceContinuousOnly(by duration: Duration) async {
        storage.state.withLock {
            $0.currentContinuous = $0.currentContinuous.advanced(by: .seconds(duration.seconds))
        }
    }

    public func tickStream(interval _: Duration) -> AsyncStream<SuspendingClock.Instant> {
        let storage = storage
        return AsyncStream { continuation in
            let id = UUID()
            storage.state.withLock { state in
                state.continuations[id] = continuation
            }
            continuation.onTermination = { [storage] _ in
                storage.state.withLock { state in
                    state.terminationCount += 1
                    state.continuations[id] = nil
                }
            }
        }
    }

    public var subscriberCount: Int {
        get async {
            storage.state.withLock { $0.continuations.count }
        }
    }

    public var terminationCount: Int {
        get async {
            storage.state.withLock { $0.terminationCount }
        }
    }
}

// MARK: - AppEnumerator

public actor FakeAppEnumerator: AppEnumerator {
    private var apps: [RunningApp]
    public private(set) var callCount: Int = 0

    public init(apps: [RunningApp] = []) {
        self.apps = apps
    }

    public func setApps(_ apps: [RunningApp]) {
        self.apps = apps
    }

    public func enumerate() -> [RunningApp] {
        callCount += 1
        return apps
    }
}

// MARK: - WindowInspector

public actor FakeWindowInspector: WindowInspector {
    private var states: [pid_t: WindowState]
    private var defaultState: WindowState
    private var unreadableWindows: [pid_t: Int]
    public private(set) var requestedPIDs: [pid_t] = []

    public init(
        states: [pid_t: WindowState] = [:],
        default defaultState: WindowState = .none,
        unreadableWindows: [pid_t: Int] = [:]
    ) {
        self.states = states
        self.defaultState = defaultState
        self.unreadableWindows = unreadableWindows
    }

    public func setState(_ state: WindowState, for pid: pid_t) {
        states[pid] = state
    }

    public func inspect(pid: pid_t) -> WindowInspection {
        requestedPIDs.append(pid)
        return WindowInspection(
            state: states[pid] ?? defaultState,
            unreadableWindows: unreadableWindows[pid] ?? 0
        )
    }
}

// MARK: - Terminator

public actor FakeTerminator: Terminator {
    public private(set) var terminatedPIDs: [pid_t] = []
    private var vetoes: Set<pid_t> = []

    public init() {}

    public func vetoTermination(for pid: pid_t) {
        vetoes.insert(pid)
    }

    public func terminate(pid: pid_t) -> Bool {
        if vetoes.contains(pid) {
            return false
        }
        terminatedPIDs.append(pid)
        return true
    }
}

// MARK: - SystemPowerStateObserver

public final class FakePowerState: SystemPowerStateObserver {
    private struct State {
        var visible: Bool
        var refreshCount = 0
        var waiters: [UUID: AsyncStream<Bool>.Continuation] = [:]
    }

    private let _state: Mutex<State>

    public init(initiallyVisible: Bool = true) {
        _state = Mutex(State(visible: initiallyVisible))
    }

    public var refreshCount: Int {
        _state.withLock { $0.refreshCount }
    }

    public func refresh() {
        _state.withLock { $0.refreshCount += 1 }
    }

    public func setVisible(_ v: Bool) {
        let snapshot = _state.withLock { s -> (changed: Bool, waiters: [AsyncStream<Bool>.Continuation]) in
            let changed = s.visible != v
            s.visible = v
            return (changed, Array(s.waiters.values))
        }
        if snapshot.changed {
            for w in snapshot.waiters {
                w.yield(v)
            }
        }
    }

    public nonisolated func isUserVisible() -> Bool {
        _state.withLock { $0.visible }
    }

    public func transitions() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let id = UUID()
            let current = _state.withLock { s -> Bool in
                s.waiters[id] = continuation
                return s.visible
            }
            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in
                self?._state.withLock { $0.waiters[id] = nil }
            }
        }
    }

    /// Test-only: number of active transition subscribers.
    public var waiterCount: Int {
        _state.withLock { $0.waiters.count }
    }

    public func start() async {}

    public func stop() async {
        let waiters = _state.withLock { s -> [AsyncStream<Bool>.Continuation] in
            let copy = Array(s.waiters.values)
            s.waiters.removeAll()
            return copy
        }
        for w in waiters {
            w.finish()
        }
    }
}

// MARK: - PowerPressureObserver

public final class FakePowerPressure: PowerPressureObserver {
    private let current: Mutex<PressureSnapshot>

    public init(_ initial: PressureSnapshot = .nominal) {
        current = Mutex(initial)
    }

    public nonisolated func snapshot() -> PressureSnapshot {
        current.withLock { $0 }
    }

    public func set(_ snapshot: PressureSnapshot) {
        current.withLock { $0 = snapshot }
    }

    public func start() async {}
    public func stop() async {}
}

// MARK: - SleepWakeObserver

public final class FakeSleepWake: SleepWakeObserver {
    private struct State {
        var graceTickPending: Bool = false
        var asleep: Bool = false
        var started: Bool = false
        var stopped: Bool = false
        var waiters: [UUID: AsyncStream<Bool>.Continuation] = [:]
    }

    private let state: Mutex<State> = Mutex(State())

    public init() {}

    public var started: Bool {
        get async { state.withLock { $0.started } }
    }

    public var stopped: Bool {
        get async { state.withLock { $0.stopped } }
    }

    public func start() async {
        state.withLock { $0.started = true }
    }

    public func stop() async {
        let drained = state.withLock { s -> [AsyncStream<Bool>.Continuation] in
            s.stopped = true
            let copy = Array(s.waiters.values)
            s.waiters.removeAll()
            return copy
        }
        for w in drained {
            w.finish()
        }
    }

    public func simulateSleep() async {
        let waiters = state.withLock { s -> [AsyncStream<Bool>.Continuation] in
            let changed = !s.asleep
            s.asleep = true
            return changed ? Array(s.waiters.values) : []
        }
        for w in waiters {
            w.yield(false)
        }
    }

    public func simulateWake() async {
        let waiters = state.withLock { s -> [AsyncStream<Bool>.Continuation] in
            let changed = s.asleep
            s.asleep = false
            s.graceTickPending = true
            return changed ? Array(s.waiters.values) : []
        }
        for w in waiters {
            w.yield(true)
        }
    }

    public func clearAsleep() async {
        await simulateWake()
    }

    public func consumeGraceTick() async -> Bool {
        state.withLock { s in
            let pending = s.graceTickPending
            s.graceTickPending = false
            return pending
        }
    }

    public func isAsleep() async -> Bool {
        state.withLock { $0.asleep }
    }

    public func transitions() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let id = UUID()
            let current = state.withLock { s -> Bool in
                s.waiters[id] = continuation
                return !s.asleep
            }
            continuation.yield(current)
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

// MARK: - DisplayStateSource

/// Display hardware state that a test sets directly.
public final class FakeDisplayState: DisplayStateSource {
    private struct State {
        var awake: Bool
        var readCount = 0
    }

    private let state: Mutex<State>

    public init(awake: Bool) {
        state = Mutex(State(awake: awake))
    }

    public func set(awake value: Bool) {
        state.withLock { $0.awake = value }
    }

    /// Number of `isDisplayAwake()` calls, so a test can wait for a poll.
    public var readCount: Int {
        state.withLock { $0.readCount }
    }

    public func isDisplayAwake() -> Bool {
        state.withLock { s in
            s.readCount += 1
            return s.awake
        }
    }
}
