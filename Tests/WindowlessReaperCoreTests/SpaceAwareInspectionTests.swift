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
