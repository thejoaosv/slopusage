import XCTest
@testable import SlopUsage

@MainActor
final class DefaultTabTests: XCTestCase {
    func testColdLaunchAndReopenUseTheDefaultEvenAfterAnotherTabWasSelected() {
        let defaults = isolatedDefaults()
        let popover = PopoverState()

        popover.show(dashboardTab: .allUsage)
        popover.show(dashboardTab: .preferred(in: defaults))
        XCTAssertEqual(popover.dashboardTab, .priority)

        defaults.set(DashboardTab.allUsage.rawValue, forKey: DashboardTab.defaultKey)
        popover.dashboardTab = .priority
        popover.show(dashboardTab: .preferred(in: defaults))
        XCTAssertEqual(popover.dashboardTab, .allUsage)
    }

    func testBackReturnsToSettingsOnlyFromWhatWasOpenedThere() {
        let popover = PopoverState()
        for open in [{ popover.toggle(.accounts) }, { popover.toggle(.machines) }, { popover.openSettings(.alerts) }] {
            popover.toggle(.settings)
            open()
            XCTAssertTrue(popover.back())
            XCTAssertEqual(popover.screen, .settings)
            XCTAssertTrue(popover.back())
            XCTAssertEqual(popover.screen, .dashboard)

            open()
            XCTAssertTrue(popover.back())
            XCTAssertEqual(popover.screen, .dashboard, "the dashboard's shortcuts go back to it")
        }
    }

    func testTheSettingsShortcutClosesSettingsFromAnyOfItsPages() {
        let popover = PopoverState()
        popover.toggle(.settings)
        popover.toggle(.machines)
        popover.toggle(.settings)
        XCTAssertEqual(popover.screen, .dashboard)
        popover.openSettings(.menuBar)
        popover.toggle(.settings)
        XCTAssertEqual(popover.screen, .dashboard)
        popover.toggle(.accounts)
        popover.toggle(.settings)
        XCTAssertEqual(popover.screen, .settings)
    }

    func testBackGoesFromAHubAccountToItsHubThenToTheAccountsList() {
        let popover = PopoverState()
        popover.openAccounts(nil)
        let hub = UUID()
        popover.customizeHubID = hub
        popover.customizeProviderID = "claude@hub"

        XCTAssertTrue(popover.back())
        XCTAssertNil(popover.customizeProviderID)
        XCTAssertEqual(popover.customizeHubID, hub, "the account goes back to its hub's page")
        XCTAssertTrue(popover.back())
        XCTAssertNil(popover.customizeHubID)
        XCTAssertEqual(popover.screen, .accounts)

        popover.customizeHubID = hub
        popover.openAccounts("claude@1")
        XCTAssertNil(popover.customizeHubID, "an account opened from the dashboard goes back to the list")
        popover.customizeHubID = hub
        popover.screen = .dashboard
        XCTAssertNil(popover.customizeHubID, "leaving Accounts forgets the hub")
    }
}
