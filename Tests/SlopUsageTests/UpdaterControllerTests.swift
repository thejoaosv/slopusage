import XCTest
@testable import SlopUsage

@MainActor
final class UpdaterControllerTests: XCTestCase {
    func testTheBannerMovesOnToANewerVersionAndStaysClosedForOneTheUserClosed() {
        let updater = UpdaterController()
        updater.offer("0.10.1")
        updater.offer("0.11.0")
        XCTAssertEqual(updater.availableUpdateVersion, "0.11.0")

        updater.closeBanner()
        updater.offer("0.11.0")
        XCTAssertNil(updater.availableUpdateVersion)
        updater.offer("0.12.0")
        XCTAssertEqual(updater.availableUpdateVersion, "0.12.0")
    }
}
