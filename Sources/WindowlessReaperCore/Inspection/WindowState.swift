public enum WindowState: Sendable, Equatable, CustomStringConvertible {
    case none
    case minimised
    case visible
    /// AX lists no window, but the app owns a window on another Space.
    case otherSpace
    case unknown

    public var description: String {
        switch self {
        case .none: "none"
        case .minimised: "minimised"
        case .visible: "visible"
        case .otherSpace: "other-space"
        case .unknown: "unknown"
        }
    }
}
