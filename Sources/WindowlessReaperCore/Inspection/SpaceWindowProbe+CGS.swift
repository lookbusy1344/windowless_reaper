import CoreGraphics
import Foundation

/// Private SkyLight calls, re-exported by CoreGraphics. No public API reports
/// Space membership or ordering of another process's window.
@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> Int32

@_silgen_name("CGSCopySpacesForWindows")
private func CGSCopySpacesForWindows(_: Int32, _: Int32, _: CFArray) -> Unmanaged<CFArray>?

@_silgen_name("CGSWindowIsOrderedIn")
private func CGSWindowIsOrderedIn(_: Int32, _: CGWindowID, _: UnsafeMutablePointer<DarwinBoolean>) -> CGError

/// Real `WindowServerSource` backed by the window server.
public struct CGSWindowServerSource: WindowServerSource {
    /// `kCGSAllSpacesMask`: current, other and full-screen Spaces.
    private static let allSpacesMask: Int32 = 0x7

    public init() {}

    public func windows(ownedBy pid: pid_t) -> [WindowServerWindow] {
        let options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let connection = CGSMainConnectionID()
        return windows
            .filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid }
            .compactMap { info in
                guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                      let layer = info[kCGWindowLayer as String] as? Int
                else { return nil }
                return WindowServerWindow(
                    layer: layer,
                    spaceIDs: Self.spaces(of: id, connection: connection),
                    isOrderedIn: Self.isOrderedIn(id, connection: connection)
                )
            }
    }

    private static func spaces(of id: CGWindowID, connection: Int32) -> [Int] {
        CGSCopySpacesForWindows(connection, allSpacesMask, [id] as CFArray)?.takeRetainedValue() as? [Int] ?? []
    }

    /// A failed query reads as ordered in, so the window keeps its app alive.
    private static func isOrderedIn(_ id: CGWindowID, connection: Int32) -> Bool {
        var orderedIn: DarwinBoolean = false
        return CGSWindowIsOrderedIn(connection, id, &orderedIn) != .success || orderedIn.boolValue
    }
}
