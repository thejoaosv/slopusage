// Only in the Linux and Windows package.
#if canImport(SlopUsageTool)
import XCTest
@testable import SlopUsageTool

final class ToolUpdaterTests: XCTestCase {
    func testALoginCannotAddToTheInstallCommand() {
        XCTAssertTrue(Updater.isLogin("me+x@example.com"))
        for text in ["", "me; rm", "a'b", "$(x)", "é@example.com"] { XCTAssertFalse(Updater.isLogin(text), text) }
    }
}
#endif
