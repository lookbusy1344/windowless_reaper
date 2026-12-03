import CoreGraphics
import Foundation

/// Private SkyLight calls. No public API reports Space membership of a window.
@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> Int32

@_silgen_name("CGSCopySpacesForWindows")
private func CGSCopySpacesForWindows(_: Int32, _: Int32, _: CFArray) -> Unmanaged<CFArray>?

/// Real `SpaceWindowProbe` backed by the window server.
///
/// Lists the process's normal-level windows across all Spaces, then keeps
/// those the window server places in a Space. Excluded from the coverage gate
/// with the other system wrappers.
public struct CGSSpaceWindowProbe: SpaceWindowProbe {
    /// `kCGSAllSpacesMask`: current, other and full-screen Spaces.
    private static let allSpacesMask: Int32 = 0x7
    /// Window layer of ordinary document windows (`kCGNormalWindowLevel`).
    private static let normalWindowLayer = Int(CGWindowLevelForKey(.normalWindow))

    public init() {}

    public func windowsInAnySpace(pid: pid_t) -> Int {
        let options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return 0
        }
        let connection = CGSMainConnectionID()
        return windows
            .filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid }
            .filter { ($0[kCGWindowLayer as String] as? Int) == Self.normalWindowLayer }
            .compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
            .count { windowID in
                let spaces = CGSCopySpacesForWindows(connection, Self.allSpacesMask, [windowID] as CFArray)?
                    .takeRetainedValue() as? [Int]
                return !(spaces ?? []).isEmpty
            }
    }
}
