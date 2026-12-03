import CoreGraphics
import Foundation

/// One window of a process as the window server reports it.
public struct WindowServerWindow: Sendable, Equatable {
    /// Window layer; ordinary document windows sit on `kCGNormalWindowLevel`.
    public let layer: Int
    /// Spaces the window server assigns the window to.
    public let spaceIDs: [Int]
    /// Whether the window is in the window list. Closed windows that the app
    /// keeps for reuse are ordered out.
    public let isOrderedIn: Bool

    public init(layer: Int, spaceIDs: [Int], isOrderedIn: Bool) {
        self.layer = layer
        self.spaceIDs = spaceIDs
        self.isOrderedIn = isOrderedIn
    }
}

/// Lists a process's windows from the window server.
public protocol WindowServerSource: Sendable {
    func windows(ownedBy pid: pid_t) -> [WindowServerWindow]
}

/// Counts a process's open normal-level windows that belong to a Space.
public struct WindowServerSpaceProbe: SpaceWindowProbe {
    /// Window layer of ordinary document windows (`kCGNormalWindowLevel`).
    private static let normalWindowLayer = Int(CGWindowLevelForKey(.normalWindow))

    private let source: any WindowServerSource

    public init(source: any WindowServerSource = CGSWindowServerSource()) {
        self.source = source
    }

    public func windowsInAnySpace(pid: pid_t) -> Int {
        source.windows(ownedBy: pid).count { window in
            window.isOrderedIn && window.layer == Self.normalWindowLayer && !window.spaceIDs.isEmpty
        }
    }
}
