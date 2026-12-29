import AppKit
import SwiftUI
import XCTest
@testable import SlopUsage

@MainActor
final class DashboardLiveLayoutTests: QuietWindowTestCase {
    private func hostList(
        _ container: AppContainer, customizing: Bool = false, pasteboard: NSPasteboard = .withUniqueName()
    ) -> (window: NSWindow, host: NSView, frames: ReorderFrames) {
        addTeardownBlock { pasteboard.releaseGlobally() }
        let frames = ReorderFrames()
        let view = WidgetGroupedListView(reorderLift: .constant(nil), customizing: customizing, sharePasteboard: pasteboard)
            .frame(width: PanelMetrics.width - 2 * PanelMetrics.margin)
            .padding(.horizontal, PanelMetrics.margin)
            .coordinateSpace(name: ReorderSpace.name)
            .onPreferenceChange(ReorderFramePreferenceKey.self) { frames.byID = $0 }
            .slopUsageEnvironment(container, updater: UpdaterController())
            .environment(\.colorScheme, .light)
        let (window, host) = customizing ? show(view.animationReduction(true), in: .titled) : show(view)
        return (window, host, frames)
    }

    /// Finds a row's popover: the first visible window that was not showing when this was called.
    private func windowOpenedFromNowOn() -> @MainActor () -> NSWindow? {
        let shown = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        return { NSApp.windows.first { $0.isVisible && !shown.contains(ObjectIdentifier($0)) } }
    }

    func testCachedHistoryFigureOpensAndUpdatesItsPopoverWhenDetailsArrive() async throws {
        let defaults = isolatedDefaults()
        let accounts = AccountStore(defaults: defaults, vault: InMemoryCredentialVault())
        let account = try accounts.add(kind: .codex, label: "Personal", credential: .apiKey("unused"))
        let snapshot = ProviderSnapshot(
            providerID: account.cardID, displayName: "ChatGPT",
            lines: [.values(label: "Yesterday", values: [MetricValue(number: 766_600_000, kind: .count, label: "tokens")])]
        )
        ProviderSnapshotCache(userDefaults: defaults).save([account.cardID: snapshot])
        let now = snapshot.refreshedAt
        let calendar = Calendar.utc
        let yesterday = try XCTUnwrap(UsageHistory.dayStarts([1], now: now, calendar: calendar).first)
        let day = UsageDay(
            totals: UsageTotals(values: [.tokens: 766_600_000, .inputTokens: 700_000_000, .outputTokens: 66_600_000, .turns: 100]),
            byModel: ["gpt-6-astra": UsageTotals(values: [.turns: 60]), "gpt-6.1-sol": UsageTotals(values: [.turns: 40])]
        )
        var refreshed = snapshot
        let history = UsageHistory(calendar: calendar, asOf: now, days: [yesterday: day])
        refreshed.usageBreakdowns = ["yesterday": try XCTUnwrap(UsageBreakdown(.yesterday, in: history))]

        let container = AppContainer.forTesting(accounts: accounts, defaults: defaults)
        let outcome = await container.dataStore.refresh(providerID: account.cardID)
        XCTAssertEqual(outcome, .cacheHit)
        let (window, host, frames) = hostList(container)
        defer { HoverPopoverState.dismissAll() }
        let rowID = "\(account.cardID).yesterday"
        try await waitUntil { frames.byID[rowID] != nil }
        let row = try XCTUnwrap(frames.byID[rowID])
        let detail = windowOpenedFromNowOn()

        try await hover(CGPoint(x: row.maxX - 12, y: row.midY), window, host) { detail() != nil }
        let opened = try XCTUnwrap(detail())
        let savedHeight = opened.frame.height
        container.dataStore.snapshots[account.cardID] = refreshed
        // The new token mix and model list must appear in the open window without moving the pointer.
        try await waitUntil { opened.frame.height > savedHeight + 10 }
        XCTAssertTrue(opened.isVisible)
    }

    func testDefaultNamedSiblingAccountsCanBeReorderedByTheirCaptions() async throws {
        let defaults = isolatedDefaults()
        let accounts = AccountStore(defaults: defaults, vault: InMemoryCredentialVault())
        let personal = try accounts.add(kind: .claude, label: "Claude", credential: .apiKey("first"))
        let work = try accounts.add(kind: .claude, label: "Work", credential: .apiKey("second"))
        let container = AppContainer.forTesting(accounts: accounts, defaults: defaults)
        for account in [personal, work] {
            container.dataStore.snapshots[account.cardID] = ProviderSnapshot(
                providerID: account.cardID, displayName: "Claude", lines: [.percent("Weekly", 30)]
            )
        }
        let (window, host, frames) = hostList(container)
        let firstRowID = "\(personal.cardID).weekly"
        try await waitUntil { frames.byID[firstRowID] != nil && frames.byID[work.cardID] != nil }
        let first = try XCTUnwrap(frames.byID[personal.cardID])
        let row = try XCTUnwrap(frames.byID[firstRowID])
        let target = try XCTUnwrap(frames.byID[work.cardID])
        XCTAssertGreaterThan(row.minY, first.minY, "There is no caption to drag")
        let start = CGPoint(x: first.minX + 10, y: (first.minY + row.minY) / 2)
        let end = CGPoint(x: target.minX + 10, y: target.midY)
        send(.leftMouseDown, at: start, window, host)
        send(.leftMouseDragged, at: CGPoint(x: start.x + 6, y: start.y), window, host)
        send(.leftMouseDragged, at: end, window, host)
        send(.leftMouseUp, at: end, window, host)
        try await waitUntil { container.layout.orderedProviderIDs() == [work.cardID, personal.cardID] }
        XCTAssertNil(container.renaming.edit)
    }

    func testTheProviderHeaderCopiesTheDashboardCardAsPNG() async throws {
        let defaults = isolatedDefaults()
        let accounts = AccountStore(defaults: defaults, vault: InMemoryCredentialVault())
        let account = try accounts.add(kind: .claude, label: "Personal", credential: .apiKey("unused"))
        let container = AppContainer.forTesting(accounts: accounts, defaults: defaults)
        container.dataStore.snapshots[account.cardID] = ProviderSnapshot(
            providerID: account.cardID, displayName: "Claude", lines: [.percent("Weekly", 30)]
        )
        // Saving and restoring the system clipboard would overwrite anything copied during the test.
        let pasteboard = NSPasteboard.withUniqueName()
        let (window, host, frames) = hostList(container, pasteboard: pasteboard)
        let rowID = "\(account.cardID).weekly"
        try await waitUntil { frames.byID[rowID] != nil }
        let row = try XCTUnwrap(frames.byID[rowID])
        let button = CGPoint(x: row.maxX - 1.5 * DashboardGrid.iconSize - 6,
                             y: DashboardGrid.headerHeight / 2)
        container.popover.popoverShown = true
        let original = try pixels(of: host)
        try await hover(CGPoint(x: row.minX + 20, y: row.midY), window, host) {
            guard let image = try? self.pixels(of: host) else { return false }
            return image != original
        }

        click(button, window, host)
        try await waitUntil { container.popover.shareNotice.id != nil }
        let data = try XCTUnwrap(pasteboard.data(forType: .png))
        let image = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertGreaterThan(image.pixelsWide, 0)
        XCTAssertEqual(image.pixelsWide % Int(ShareCardView.width), 0)

        container.popover.popoverShown = false
        try await waitUntil(timeout: .seconds(4)) { (try? self.pixels(of: host)) == original }
    }

    func testTheResetsPopoverStaysOpenWhenARefreshChangesTheExpiries() async throws {
        let provider = Provider(id: "claude", kind: .claude)
        var data = WidgetData(title: "Limit Resets", kind: .count, used: 2, limit: nil)
        data.showsResetExpiries = true
        data.values = [MetricValue(number: 2, kind: .count, label: "available")]
        data.expiriesAt = [Date().addingTimeInterval(86_400), Date().addingTimeInterval(7 * 86_400)]
        let descriptor = WidgetDescriptor(provider: provider, key: "resets", metricLabel: data.title, sample: data)
        let live = LiveLine(DashboardLine(descriptor: descriptor, data: data))
        let view = ResetRow(live: live).frame(width: PanelMetrics.width - 2 * PanelMetrics.margin).animationReduction(true)
        let (window, host) = show(view)
        let detail = windowOpenedFromNowOn()
        defer {
            HoverPopoverState.dismissAll()
            ReducedMotionPopoverController.dismissAll()
        }

        try await hover(CGPoint(x: host.bounds.maxX - 12, y: host.bounds.midY), window, host) { detail() != nil }
        let opened = try XCTUnwrap(detail())
        let oldHeight = opened.frame.height
        data.expiriesAt.removeFirst()
        data.values = [MetricValue(number: 1, kind: .count, label: "available")]
        live.line = DashboardLine(descriptor: descriptor, data: data)
        try await waitUntil { opened.frame.height < oldHeight }
        XCTAssertTrue(opened.isVisible, "A refresh after a claim dismissed the reset list")
    }

    /// The reset popover covers the amounts, so a click meant for it used to flip Show Usage As (#1829).
    func testAClickMeantForAResetPopoverDoesNotFlipTheAmountUnderIt() async throws {
        let defaults = isolatedDefaults()
        let accounts = AccountStore(defaults: defaults, vault: InMemoryCredentialVault())
        let account = try accounts.add(kind: .claude, label: "Personal", credential: .apiKey("unused"))
        let container = AppContainer.forTesting(accounts: accounts, defaults: defaults)
        container.dataStore.snapshots[account.cardID] = ProviderSnapshot(
            providerID: account.cardID, displayName: "Claude", lines: [.percent("Weekly", 30)]
        )
        let (window, host, frames) = hostList(container)
        let rowID = "\(account.cardID).weekly"
        try await waitUntil { frames.byID[rowID] != nil }
        let row = try XCTUnwrap(frames.byID[rowID])
        let amount = CGPoint(x: row.maxX - DashboardGrid.resetWidth - DashboardGrid.columnGap - 10, y: row.midY)
        let overAmount = window.convertPoint(toScreen: NSPoint(x: amount.x, y: host.bounds.height - amount.y))
        func claimedPopover(resetAt press: NSPoint) -> HoverPopoverState {
            let popover = HoverPopoverState()
            popover.openDetails()
            popover.setPinned(true)
            popover.resetPressed(at: press)
            popover.setPinned(false)
            return popover
        }

        let open = claimedPopover(resetAt: overAmount)
        click(amount, window, host)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(open.isPresented, "The click didn't dismiss the popover")
        XCTAssertEqual(container.dataStore.meterStyle, .remaining, "The click that dismissed the popover went through it")

        // Spending the last reset removes its row, which closes the popover under the pointer.
        claimedPopover(resetAt: overAmount).dismiss()
        try await Task.sleep(for: .milliseconds(600))
        click(amount, window, host)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(container.dataStore.meterStyle, .remaining, "The click landed where the popover had just been")

        // Moving to an amount and clicking it still flips it.
        claimedPopover(resetAt: NSPoint(x: overAmount.x, y: overAmount.y + 40)).dismiss()
        try await Task.sleep(for: .milliseconds(600))
        click(amount, window, host)
        try await waitUntil { container.dataStore.meterStyle == .used }
    }

    /// A row's detail blurs account names in Privacy Mode like the row does, also with Reduce Motion on, where
    /// AppKit hosts the detail.
    func testARowsDetailKeepsPrivacyModeWithAndWithoutReduceMotion() async throws {
        for reduceMotion in [false, true] {
            let hover = HoverPopoverState()
            let probe = PrivacyProbe()
            let row = Color.clear.frame(width: 40, height: 20)
                .hoverDetail(hover) { ProbedDetail(probe: probe) }
                .environment(\.concealsAccountNames, true)
                .animationReduction(reduceMotion)
            let window = show(row).window
            hover.openDetails()
            try await waitUntil { probe.concealsAccountNames != nil }
            XCTAssertEqual(probe.concealsAccountNames, true, "Reduce Motion \(reduceMotion ? "on" : "off")")
            hover.dismiss()
            ReducedMotionPopoverController.dismissAll()
            window.close()
        }
    }
}

extension DashboardLiveLayoutTests {
    private func menuBarFixture() throws -> (AppContainer, personal: String, work: String, other: String) {
        NSApplication.shared.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        addTeardownBlock { @MainActor in NSApp.setValue(false, forKey: "accessibilityEnhancedUserInterface") }
        let defaults = isolatedDefaults()
        let accounts = AccountStore(defaults: defaults, vault: InMemoryCredentialVault())
        let personal = try accounts.add(kind: .claude, label: "Personal", credential: .apiKey("first"))
        let work = try accounts.add(kind: .claude, label: "Work", credential: .apiKey("second"))
        let other = try accounts.add(kind: .cursor, label: "Balance", credential: .apiKey("third"))
        let app = AppContainer.forTesting(accounts: accounts, defaults: defaults)
        app.popover.dashboardTab = .allUsage
        for account in [personal, work] {
            app.dataStore.snapshots[account.cardID] = ProviderSnapshot(
                providerID: account.cardID, displayName: account.label,
                lines: [.percent("Session", 91), .percent("Weekly", 30)]
            )
        }
        app.dataStore.snapshots[other.cardID] = ProviderSnapshot(providerID: other.cardID, displayName: other.label, lines: [
            .values(label: "Credits", values: [MetricValue(number: 18.40, kind: .dollars)])
        ])
        return (app, personal.cardID, work.cardID, other.cardID)
    }

    private func nodes(in node: NSObject) -> [NSObject] {
        [node] + (node.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).flatMap(nodes)
    }

    private func control(_ name: String, in host: NSView, role: NSAccessibility.Role? = nil) -> NSObject? {
        nodes(in: host).first { node in
            if let role, node.value(forKey: "accessibilityRole") as? String != role.rawValue { return false }
            let text = node.value(forKey: "accessibilityLabel") as? String ?? node.value(forKey: "accessibilityValue") as? String
            if text == name { return true }
            // AppKit exposes the options menu through its attributed title.
            guard name == "Options", node.responds(to: NSSelectorFromString("accessibilityTitle")) else { return false }
            let title = node.value(forKey: "accessibilityTitle")
            return ((title as? NSAttributedString)?.string ?? title as? String) == name
        }
    }

    private func press(_ name: String, in host: NSView, role: NSAccessibility.Role = .checkBox) throws {
        let target = try XCTUnwrap(control(name, in: host, role: role), name)
        XCTAssertEqual((target as AnyObject).accessibilityPerformPress?(), true, name)
    }

    func testCustomizeOnlyAppearsOnAllUsageAndDoneKeepsItsPlace() async throws {
        let (app, _, _, _) = try menuBarFixture()
        let popover = app.popover
        let footer = PopoverFooter(screen: .dashboard)
            .frame(width: PanelMetrics.width)
            .environment(app).environment(app.layout).environment(popover).environment(app.dataStore)
            .environment(UpdaterController()).animationReduction(true)
        let (_, host) = show(footer)
        func frame(_ name: String) throws -> NSRect {
            try XCTUnwrap(control(name, in: host)?.value(forKey: "accessibilityFrame") as? NSValue, name).rectValue
        }
        try await waitUntil { self.control("Customize", in: host, role: .button) != nil }
        XCTAssertNil(control("Show Priority Only", in: host))
        let customize = try frame("Customize")
        let gear = try frame("Options")
        XCTAssertLessThan(customize.maxX, gear.minX)
        XCTAssertEqual(customize.midY, gear.midY, accuracy: 1)
        try press("Customize", in: host, role: .button)
        try await waitUntil { self.control("Done", in: host, role: .button) != nil }
        XCTAssertTrue(popover.isCustomizing)
        XCTAssertEqual(popover.screen, .dashboard)
        XCTAssertEqual(try frame("Done"), customize)
        XCTAssertEqual(try frame("Options"), gear)
        try press("Done", in: host, role: .button)
        try await waitUntil { !popover.isCustomizing && self.control("Customize", in: host) != nil }
        XCTAssertEqual(try frame("Customize"), customize)
        XCTAssertEqual(popover.dashboardTab, .allUsage)

        popover.dashboardTab = .priority
        try await waitUntil { self.control("Copy Priority Screenshot", in: host) != nil }
        XCTAssertNil(control("Customize", in: host))
        XCTAssertNil(control("Done", in: host))
        XCTAssertLessThan(try frame("Copy Priority Screenshot").maxX, gear.minX)
        popover.dashboardTab = .allUsage
        try await waitUntil { self.control("Customize", in: host) != nil }
        try press("Customize", in: host, role: .button)
        try await waitUntil { popover.isCustomizing }
        XCTAssertTrue(popover.back())
        XCTAssertFalse(popover.isCustomizing)
        XCTAssertEqual(popover.dashboardTab, .allUsage)
        app.layout.setMetrics(app.layout.visibleDescriptors.map(\.id), shown: false)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNotNil(control("Customize", in: host), "It is where hidden rows are shown again.")
    }

    func testCustomizeHidesAPendingUpdateUntilDone() async throws {
        let (app, _, _, _) = try menuBarFixture()
        let updater = UpdaterController()
        updater.availableUpdateVersion = "0.8.1"
        let dashboard = DashboardView()
            .defaultAppStorage(isolatedDefaults())
            .slopUsageEnvironment(app, updater: updater)
            .animationReduction(true)
        let (_, host) = show(dashboard, in: .titled, size: CGSize(width: PanelMetrics.width, height: 600))
        try await waitUntil { self.control("Install Update", in: host, role: .button) != nil }
        try press("Customize", in: host, role: .button)
        try await waitUntil { self.control("Install Update", in: host) == nil && self.control("Weekly", in: host, role: .checkBox) != nil }
        XCTAssertEqual(updater.availableUpdateVersion, "0.8.1")
        try press("Done", in: host, role: .button)
        try await waitUntil { self.control("Install Update", in: host, role: .button) != nil }
    }

    func testTheFooterUpdatesOtherMachinesWhileThisMacIsUpToDate() async throws {
        NSApplication.shared.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        addTeardownBlock { @MainActor in NSApp.setValue(false, forKey: "accessibilityEnhancedUserInterface") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("slopusage-tests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let peer = Tailscale.Peer(id: "a", name: "server", host: "a", os: "linux", isOnline: true)
        let status = Tailscale.Status(address: "100.64.0.1", userID: 7, isTagged: false, peers: [peer])
        let directory = MachineDirectory(fileURL: folder.appendingPathComponent("machines.json"), network: { status }, fetch: {
            .init(status: $0.httpMethod == "POST" ? 501 : 503, version: "1.0.0")
        })
        let defaults = isolatedDefaults()
        let app = AppContainer(
            accounts: AccountStore(defaults: defaults, vault: InMemoryCredentialVault()), defaults: defaults,
            http: RoutingHTTPClient { _ in HTTPResponse(statusCode: 200, headers: [:], body: Data("2.0.0".utf8)) },
            sharing: MachineSharing(defaults: defaults, directory: directory, makeServer: { _ in nil })
        )
        app.stats.sharing.setEnabled(true)
        let updater = UpdaterController()
        let footer = PopoverFooter(screen: .dashboard)
            .frame(width: PanelMetrics.width)
            .slopUsageEnvironment(app, updater: updater)
            .animationReduction(true)
        let (_, host) = show(footer)
        app.popover.popoverShown = true
        try await waitUntil { self.control("Update All Machines", in: host, role: .button) != nil }

        updater.availableUpdateVersion = "2.0.0"
        try await waitUntil { self.control("Update All Machines", in: host) == nil }
        updater.availableUpdateVersion = nil
        try await waitUntil { self.control("Update All Machines", in: host) != nil }

        try press("Update All Machines", in: host, role: .button)
        XCTAssertEqual(app.popover.screen, .machines)
        try await waitUntil { if case .failed = app.machineUpdates.phases["a"] { true } else { false } }
    }

    func testCustomizeShowsAndHidesRowsAndKeepsHiddenOnesListed() async throws {
        let (app, personal, _, _) = try menuBarFixture()
        let layout = app.layout
        let (_, host, _) = hostList(app, customizing: true)
        func shown() -> [String]? { app.dataStore.accounts(in: layout.displayGroups).first { $0.id == personal }?.lines.map(\.id) }
        func checked(_ name: String) -> Bool? {
            control(name, in: host, role: .checkBox)?.value(forKey: "accessibilityValue") as? Bool
        }
        let session = personal + ".session", weekly = personal + ".weekly"
        try await waitUntil { checked("Weekly") == true }
        XCTAssertFalse(nodes(in: host).contains {
            let value = $0.value(forKey: "accessibilityValue") as? String ?? ""
            return value.contains("%") || value.contains("18.40")
                || $0.value(forKey: "accessibilityRole") as? String == NSAccessibility.Role.popUpButton.rawValue
        }, "Customize only shows, hides and orders rows.")
        let selections = layout.state.menuBarSelections
        try press("Weekly", in: host)
        try await waitUntil { checked("Weekly") == false && shown() == [session] }
        try press("Weekly", in: host)
        try await waitUntil { checked("Weekly") == true && shown() == [session, weekly] }
        XCTAssertEqual(layout.state.menuBarSelections, selections)
        layout.setMetrics([session, weekly], shown: false)
        XCTAssertEqual(shown(), [])
        let (_, _, listed) = hostList(app)
        try await waitUntil { !listed.byID.isEmpty }
        XCTAssertNil(listed.byID[personal], "An account with every row unchecked leaves All Usage.")
        try await waitUntil { checked("Weekly") == false }
        try press("Weekly", in: host)
        try await waitUntil { shown() == [weekly] }
    }

    func testDraggingARowInCustomizeOrdersAllUsageAndAClickHidesIt() async throws {
        let (app, personal, _, _) = try menuBarFixture()
        app.popover.isCustomizing = true
        let dashboard = DashboardView()
            .defaultAppStorage(isolatedDefaults())
            .slopUsageEnvironment(app, updater: UpdaterController())
            .animationReduction(false)
        let frames = ReorderFrames()
        let (window, host) = show(
            dashboard.onPreferenceChange(ReorderFramePreferenceKey.self) { frames.byID = $0 },
            in: .titled, size: CGSize(width: PanelMetrics.width, height: 600)
        )
        let session = personal + ".session", weekly = personal + ".weekly"
        try await waitUntil { frames.byID[session] != nil && frames.byID[weekly] != nil }
        try await Task.sleep(for: .milliseconds(80))
        func shown() -> [String]? { app.dataStore.accounts(in: app.layout.displayGroups).first?.lines.map(\.id) }
        func drag(_ id: String, onto target: String, from x: (CGRect) -> CGFloat) async throws {
            let from = try XCTUnwrap(frames.byID[id]), to = try XCTUnwrap(frames.byID[target])
            let start = CGPoint(x: x(from), y: from.midY)
            send(.leftMouseDown, at: start, window, host)
            for step in 1...8 {
                send(.leftMouseDragged, at: CGPoint(x: start.x, y: start.y + (to.midY - start.y) * CGFloat(step) / 8), window, host)
                try await Task.sleep(for: .milliseconds(40))
            }
            send(.leftMouseUp, at: CGPoint(x: start.x, y: to.midY), window, host)
            try await Task.sleep(for: .milliseconds(400))
        }
        try await drag(weekly, onto: session) { $0.maxX - 8 }
        XCTAssertEqual(shown(), [weekly, session], "by its grip")
        try await drag(session, onto: weekly) { $0.minX + 40 }
        XCTAssertEqual(shown(), [session, weekly], "by its name")
        XCTAssertTrue(app.layout.state.hiddenMetricIDs.isEmpty, "Dragging never hides a row.")

        let row = try XCTUnwrap(frames.byID[weekly])
        click(CGPoint(x: row.minX + 40, y: row.midY), window, host)
        try await waitUntil { shown() == [session] }
        XCTAssertNotNil(frames.byID[weekly], "A hidden row stays in Customize.")
        click(CGPoint(x: row.minX + 40, y: row.midY), window, host)
        try await waitUntil { shown() == [session, weekly] }
    }

    func testCustomizeMovesReadingsAccountsAndProvidersWithoutTogglingAnything() async throws {
        let (app, personal, work, other) = try menuBarFixture()
        let layout = app.layout
        let data = app.dataStore
        let session = personal + ".session"
        let weekly = personal + ".weekly"
        layout.setMenuBar([work + ".weekly"], shown: false, in: data.accounts(in: layout.displayGroups))
        let choices = layout.state.menuBarSelections
        let (_, host, _) = hostList(app, customizing: true)
        try await waitUntil { self.control("Weekly", in: host, role: .checkBox) != nil }
        func move(_ name: String, _ direction: String) throws {
            let row = try XCTUnwrap(control(name, in: host), name)
            guard row.responds(to: NSSelectorFromString("accessibilityCustomActions")) else {
                return XCTFail("Missing reorder actions on \(name)")
            }
            let actions = try XCTUnwrap(row.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction])
            let action = try XCTUnwrap(actions.first { $0.name == direction }, name)
            XCTAssertEqual(action.handler?(), true)
        }
        try move("Weekly", "Move Up")
        try await waitUntil { layout.metricOrder(for: personal).first == weekly }
        try move("Personal", "Move Down")
        try await waitUntil { layout.orderedProviderIDs().first == work }
        try move("Claude", "Move Down")
        try await waitUntil { layout.orderedProviderIDs().first == other }
        XCTAssertEqual(layout.state.menuBarSelections, choices)
        XCTAssertEqual(data.menuBarItems(using: layout).map(\.id), [other + ".credits", work + ".session", weekly, session])
        XCTAssertEqual(data.accounts(in: layout.displayGroups).last?.lines.map(\.id), [weekly, session])
    }
}

@MainActor private final class PrivacyProbe {
    var concealsAccountNames: Bool?
}

private struct ProbedDetail: View {
    let probe: PrivacyProbe
    @Environment(\.concealsAccountNames) private var concealsAccountNames

    var body: some View {
        let _ = probe.concealsAccountNames = concealsAccountNames
        Color.clear.frame(width: 20, height: 20)
    }
}

@MainActor @Observable private final class LiveLine {
    var line: DashboardLine
    init(_ line: DashboardLine) { self.line = line }
}

private struct ResetRow: View {
    let live: LiveLine
    var body: some View { DashboardLiveRow(line: live.line) }
}
