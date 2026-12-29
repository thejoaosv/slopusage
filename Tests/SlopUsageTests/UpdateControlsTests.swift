import AppKit
import SwiftUI
import XCTest
@testable import SlopUsage

/// Where the app offers updates: the Options menu's Check for Updates…, and the Settings Updates section.
/// The footer's update button is in `DashboardLiveLayoutTests`.
@MainActor
final class UpdateControlsTests: QuietWindowTestCase {
    /// Opens the real menu, which shows on a screen for one pass of its tracking loop.
    func testTheOptionsMenuChecksForUpdatesBetweenSettingsAndReportAnIssueWhileSparkleCan() async throws {
        try QuietTestProcess.requireFocus()
        let updater = UpdaterController()
        for canCheck in [false, true] {
            updater.canCheckForUpdates = canCheck
            let items = try await optionsMenuItems(updater: updater)
            XCTAssertEqual(items.map(\.title), [
                "Accounts", "Settings", "", "Check for Updates…", "", "Report an Issue…", "About SlopUsage", "Quit SlopUsage",
            ])
            XCTAssertEqual(items[3].isEnabled, canCheck, "Check for Updates… follows canCheckForUpdates (\(canCheck))")
        }
    }

    func testSettingsShowsTheUpdatesSectionAndDisablesItInADevBuild() async throws {
        for active in [false, true] {
            let switches = try await settingsSwitches(updaterActive: active)
            XCTAssertEqual(switches.count, 3, "Launch at Login, Check Automatically and Beta Updates (active: \(active))")
            XCTAssertEqual(switches.dropFirst().map(\.isEnabled), [active, active], "the update switches follow isActive")
        }
    }

    /// Clicks the footer's round Options button and reads the menu AppKit tracks. The click blocks in the
    /// menu's tracking loop, so the menu closes itself on that loop's next pass.
    private func optionsMenuItems(updater: UpdaterController) async throws -> [NSMenuItem] {
        let container = makeContainer()
        let footer = PopoverFooter(screen: .dashboard)
            .frame(width: PanelMetrics.width)
            .slopUsageEnvironment(container, updater: updater)
        let (window, host) = show(footer)
        nonisolated(unsafe) var items: [NSMenuItem]?
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            nonisolated(unsafe) let object = note.object
            MainActor.assumeIsolated {
                guard let menu = object as? NSMenu, menu.items.contains(where: { $0.title == "Quit SlopUsage" }) else { return }
                items = menu.items
                nonisolated(unsafe) let tracked = menu
                RunLoop.main.perform(inModes: [.eventTracking, .default]) {
                    MainActor.assumeIsolated { tracked.cancelTracking() }
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        try await Task.sleep(for: .milliseconds(300))
        let button = NSPoint(x: host.bounds.maxX - PanelMetrics.margin - 4 - 13, y: PanelMetrics.margin + 13)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            send(type, atWindowPoint: button, window)
            try await Task.sleep(for: .milliseconds(50))
        }
        try await waitUntil { items != nil }
        window.close()
        return try XCTUnwrap(items, "the Options button didn't open its menu")
    }

    /// The General tab's switches, in order.
    private func settingsSwitches(updaterActive: Bool) async throws -> [NSControl] {
        let container = makeContainer()
        let updater = UpdaterController()
        updater.isActive = updaterActive
        container.popover.screen = .settingsPage
        let settings = SettingsScreen()
            .slopUsageEnvironment(container, updater: updater)
        let (window, host) = show(settings, size: CGSize(width: PanelMetrics.width, height: 500))
        defer { window.close() }
        func controls(in view: NSView) -> [NSControl] {
            [view as? NSControl].compactMap { $0 } + view.subviews.flatMap(controls)
        }
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return controls(in: host).contains { $0 is NSSwitch }
        }
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        return controls(in: host).filter { $0 is NSSwitch }
    }
}
