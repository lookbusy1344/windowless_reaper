import Foundation
import Testing
import WindowlessReaperCore

/// Accessibility lists only the windows on the active Space. An app whose
/// window sits on another Space (e.g. behind a full-screen app) reads as
/// `.none` from AX alone; the Space probe must stop that from being reaped.
private struct StubSpaceProbe: SpaceWindowProbe {
    let counts: [pid_t: Int]

    func windowsInAnySpace(pid: pid_t) -> Int {
        counts[pid, default: 0]
    }
}

@Suite("SpaceAwareWindowInspector", .timeLimit(.minutes(1)))
struct SpaceAwareInspectionTests {
    private let pid: pid_t = 100

    private func inspect(axState: WindowState, spaceWindows: Int, unreadable: Int = 0) async -> WindowInspection {
        let inspector = SpaceAwareWindowInspector(
            base: FakeWindowInspector(states: [pid: axState], unreadableWindows: [pid: unreadable]),
            probe: StubSpaceProbe(counts: [pid: spaceWindows])
        )
        return await inspector.inspect(pid: pid)
    }

    @Test("AX sees no window but a window sits on another Space → otherSpace")
    func windowOnOtherSpace() async {
        #expect(await inspect(axState: .none, spaceWindows: 1) == WindowInspection(state: .otherSpace))
    }

    @Test("AX sees no window and no window belongs to any Space → none")
    func trulyWindowless() async {
        #expect(await inspect(axState: .none, spaceWindows: 0) == WindowInspection(state: .none))
    }

    @Test(
        "AX states other than none pass through unchanged",
        arguments: [WindowState.visible, .minimised, .unknown]
    )
    func passThrough(state: WindowState) async {
        #expect(await inspect(axState: state, spaceWindows: 0, unreadable: 2)
            == WindowInspection(state: state, unreadableWindows: 2))
    }

    @Test("otherSpace blocks eviction")
    func otherSpaceIsNotWindowless() {
        let snap = AppSnapshot(bundleID: BundleID("dev.example.app"), windowStates: [100: .none, 101: .otherSpace])
        #expect(!snap.isFullyWindowless)
    }

    @Test("otherSpace prints as other-space")
    func description() {
        #expect(WindowState.otherSpace.description == "other-space")
    }
}

// MARK: - WindowServerSpaceProbe

private struct StubWindowServer: WindowServerSource {
    let windowsByPID: [pid_t: [WindowServerWindow]]

    func windows(ownedBy pid: pid_t) -> [WindowServerWindow] {
        windowsByPID[pid, default: []]
    }
}

private enum Layer {
    static let normal = 0
    static let overlay = 1000
}

/// Window lists recorded from the window server. Closing the last window of
/// Claude Desktop or JayJay orders it out but keeps it, still assigned to the
/// active Space.
private enum Recorded {
    static let activeSpace = 1
    static let otherSpace = 3

    static let closedMainWindow = WindowServerWindow(layer: Layer.normal, spaceIDs: [activeSpace], isOrderedIn: false)
    static let placeholder = WindowServerWindow(layer: Layer.normal, spaceIDs: [], isOrderedIn: false)
    static let overlay = WindowServerWindow(layer: Layer.overlay, spaceIDs: [], isOrderedIn: false)
    static let openWindow = WindowServerWindow(layer: Layer.normal, spaceIDs: [activeSpace], isOrderedIn: true)
    static let windowOnOtherSpace = WindowServerWindow(layer: Layer.normal, spaceIDs: [otherSpace], isOrderedIn: true)

    /// Claude Desktop with its only window closed: 8 windows, none open.
    static let claudeClosed: [WindowServerWindow] =
        [placeholder, overlay, closedMainWindow] + Array(repeating: placeholder, count: 5)
}

@Suite("WindowServerSpaceProbe", .timeLimit(.minutes(1)))
struct WindowServerSpaceProbeTests {
    private let pid: pid_t = 100
    private let otherPID: pid_t = 200

    private func count(_ windows: [WindowServerWindow], others: [WindowServerWindow] = []) -> Int {
        WindowServerSpaceProbe(source: StubWindowServer(windowsByPID: [pid: windows, otherPID: others]))
            .windowsInAnySpace(pid: pid)
    }

    @Test("closed window still assigned to a Space is not counted")
    func closedWindowInSpace() {
        #expect(count([Recorded.closedMainWindow]) == 0)
    }

    @Test("recorded Claude Desktop with its window closed counts zero")
    func recordedClaudeClosed() {
        #expect(count(Recorded.claudeClosed) == 0)
    }

    @Test("window ordered in on another Space is counted")
    func orderedInOtherSpace() {
        #expect(count([Recorded.windowOnOtherSpace]) == 1)
    }

    @Test("window ordered in on the active Space is counted")
    func orderedInActiveSpace() {
        #expect(count([Recorded.openWindow]) == 1)
    }

    @Test("ordered-in window in no Space is not counted")
    func orderedInNoSpace() {
        #expect(count([WindowServerWindow(layer: Layer.normal, spaceIDs: [], isOrderedIn: true)]) == 0)
    }

    @Test("ordered-in window above the normal layer is not counted")
    func orderedInOverlay() {
        let overlay = WindowServerWindow(layer: Layer.overlay, spaceIDs: [Recorded.otherSpace], isOrderedIn: true)
        #expect(count([overlay]) == 0)
    }

    @Test("counts each qualifying window among closed and placeholder ones")
    func mixed() {
        #expect(count(Recorded.claudeClosed + [Recorded.windowOnOtherSpace, Recorded.openWindow]) == 2)
    }

    @Test("windows of other processes are not counted")
    func otherProcess() {
        #expect(count([], others: [Recorded.windowOnOtherSpace]) == 0)
    }

    @Test("closed app reads as none end to end, so it can be reaped")
    func closedAppIsWindowless() async {
        let inspector = SpaceAwareWindowInspector(
            base: FakeWindowInspector(states: [pid: .none]),
            probe: WindowServerSpaceProbe(source: StubWindowServer(windowsByPID: [pid: Recorded.claudeClosed]))
        )
        #expect(await inspector.inspect(pid: pid) == WindowInspection(state: .none))
    }

    @Test("app with a window on another Space reads as otherSpace end to end")
    func otherSpaceAppIsKept() async {
        let inspector = SpaceAwareWindowInspector(
            base: FakeWindowInspector(states: [pid: .none]),
            probe: WindowServerSpaceProbe(
                source: StubWindowServer(windowsByPID: [pid: Recorded.claudeClosed + [Recorded.windowOnOtherSpace]])
            )
        )
        #expect(await inspector.inspect(pid: pid) == WindowInspection(state: .otherSpace))
    }
}
