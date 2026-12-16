import ApplicationServices
import Logging
import Testing
import WindowlessReaperCore

/// A window can report no `kAXMinimizedAttribute` for a few seconds after a
/// display wake. The inspector then treats the window as visible, so the read
/// failure is expected and logs at debug level. Other AX errors stay warnings.
@Suite("AX minimised read log level", .timeLimit(.minutes(1)))
struct AXMinimisedLogLevelTests {
    @Test("unsupported attribute logs at debug level")
    func unsupportedIsDebug() {
        #expect(AXWindowInspector.minimisedReadFailureLevel(.attributeUnsupported) == .debug)
    }

    @Test("other AX errors log as warnings", arguments: [AXError.failure, .noValue, .invalidUIElement, .apiDisabled])
    func otherErrorsWarn(status: AXError) {
        #expect(AXWindowInspector.minimisedReadFailureLevel(status) == .warning)
    }
}
