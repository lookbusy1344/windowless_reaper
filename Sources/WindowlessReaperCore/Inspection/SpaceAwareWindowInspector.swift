import Foundation

/// Counts a process's windows that belong to at least one Space.
///
/// Every real window (on screen, minimised or on another Space) belongs to a
/// Space. Ordered-out and placeholder windows belong to none.
public protocol SpaceWindowProbe: Sendable {
    func windowsInAnySpace(pid: pid_t) -> Int
}

/// Corrects the Accessibility view of an app's windows.
///
/// `kAXWindowsAttribute` lists only windows on the active Space. While a
/// full-screen app or another desktop is active, an app with an open window
/// elsewhere reads as `.none`. This inspector asks the Space probe before
/// accepting `.none`.
public struct SpaceAwareWindowInspector: WindowInspector {
    private let base: any WindowInspector
    private let probe: any SpaceWindowProbe

    /// Defaults to the production pair: Accessibility, corrected by the window server.
    public init(
        base: any WindowInspector = AXWindowInspector(),
        probe: any SpaceWindowProbe = CGSSpaceWindowProbe()
    ) {
        self.base = base
        self.probe = probe
    }

    public func inspect(pid: pid_t) async -> WindowInspection {
        let inspection = await base.inspect(pid: pid)
        guard inspection.state == .none, probe.windowsInAnySpace(pid: pid) > 0 else {
            return inspection
        }
        return WindowInspection(state: .otherSpace, unreadableWindows: inspection.unreadableWindows)
    }
}
