// Only in the Linux and Windows package.
#if canImport(SlopUsageTool)
import XCTest
@testable import SlopUsageTool

final class ToolUpdaterTests: XCTestCase {
    func testOnlyANewerStableReleaseInstalls() {
        XCTAssertTrue(Updater.isNewer("0.10.0", than: "0.9.1"))
        XCTAssertTrue(Updater.isNewer("0.10.0", than: "0.10.0-test.2"))
        XCTAssertFalse(Updater.isNewer("0.10.0", than: "0.10.0"))
        XCTAssertFalse(Updater.isNewer("0.9.9", than: "0.10.0"))
        XCTAssertFalse(Updater.isNewer("0.11.0-beta.1", than: "0.10.0"))
        XCTAssertFalse(Updater.isNewer("9.9.9", than: "dev"))
        XCTAssertFalse(Updater.isNewer("<html>", than: "0.10.0"))
    }

    func testALoginCannotAddToTheInstallCommand() {
        XCTAssertTrue(Updater.isLogin("me+x@example.com"))
        for text in ["", "me; rm", "a'b", "$(x)", "é@example.com"] { XCTAssertFalse(Updater.isLogin(text), text) }
    }
}
#endif
