import Observation
import SwiftUI

enum PopoverScreen: Hashable, Sendable {
    case dashboard
    case accounts
    case machines
    /// The list of settings pages, with Accounts and Machines on top.
    case settings
    case settingsPage

    var slideRank: Int {
        switch self {
        case .dashboard: 0
        case .settings: 1
        case .accounts, .machines, .settingsPage: 2
        }
    }
}

/// The page Accounts shows: its list, or an account's or a hub's page.
enum AccountsPage: Hashable, Sendable {
    case list
    case account(String)
    case hub(UUID)
}

enum SettingsPage: Hashable, Sendable, CaseIterable {
    case general, display, menuBar, alerts, privacy, advanced

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .display: String(localized: "Display")
        case .menuBar: String(localized: "Menu Bar")
        case .alerts: String(localized: "Alerts")
        case .privacy: String(localized: "Privacy")
        case .advanced: String(localized: "Advanced")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .display: "paintbrush"
        case .menuBar: "menubar.rectangle"
        case .alerts: "bell"
        case .privacy: "hand.raised"
        case .advanced: "terminal"
        }
    }
}

@MainActor
@Observable
final class PopoverState {
    var screen = PopoverScreen.dashboard {
        didSet {
            guard screen != oldValue else { return }
            // Recorded synchronously with the change — not via SwiftUI's `onChange`, which fires a
            // frame later and would let the popover paint the destination before the slide begins.
            // DashboardView reads these on its very next render to slide in from the screen being left.
            screenSlideFrom = oldValue
            screenSlideID += 1
            isCustomizing = false
            isInsideSettings = screen == .settings || (screen != .dashboard && isInsideSettings)
            if screen != .accounts {
                customizeProviderID = nil
                customizeHubID = nil
                isAddingAccount = false
            }
        }
    }
    /// Whether the screen was opened from Settings, so Back returns there and not to the dashboard.
    private(set) var isInsideSettings = false
    private(set) var screenSlideFrom = PopoverScreen.dashboard
    private(set) var screenSlideID = 0
    var customizeProviderID: String?
    /// The CLIProxyAPI hub whose page Accounts shows. An account opened from it goes back to it.
    var customizeHubID: UUID?
    var isAddingAccount = false
    var accountsPage: AccountsPage {
        if let customizeProviderID { return .account(customizeProviderID) }
        if let customizeHubID { return .hub(customizeHubID) }
        return .list
    }
    /// The account the Add Account sheet signs in again, in place of adding a new one.
    var signingInAgainProviderID: String?
    /// A specific remote Antigravity machine/account being re-authenticated.
    var signingInAgainRemoteTarget: (host: String, name: String, accountID: String)?
    /// Pre-selected machine when opening Antigravity sign-in directly from an account or machine row.
    var antigravitySignInTarget: AntigravityTarget?
    /// Existing Google email shown as a hint when adding a fallback Antigravity sign-in on another machine.
    var antigravityExpectedEmail: String?
    var dashboardTab = DashboardTab.priority {
        didSet {
            if dashboardTab != .allUsage { isCustomizing = false }
        }
    }
    var isCustomizing = false

    var settingsPage = SettingsPage.general
    /// Whether the popover is on-screen. `StatusItemController` flips it at its show/hide chokepoints,
    /// synchronously with `makeKeyAndOrderFront`/`orderOut`, and `DashboardView` re-seeds the panel
    /// height on reopen from it. Deliberately not derived from occlusion or window key state: a
    /// `.canJoinAllSpaces` panel is briefly fully occluded mid Space-switch while still following the
    /// user on-screen. Never persisted.
    var popoverShown = false

    /// The year whose Wrapped fills an iPhone's screen. The Mac has a window for it.
    var wrappedYear: Int?
    /// Whether the iPhone shows the page that links it to a Mac.
    var isConnecting = false
    /// The link in a code the iPhone scanned, to confirm before anything connects.
    var scannedLink: String?

    let shareNotice = TransientNotice(timeout: .seconds(2.5))

    @discardableResult
    func back() -> Bool {
        if isCustomizing {
            isCustomizing = false
            return true
        }
        if customizeProviderID != nil {
            customizeProviderID = nil
            return true
        }
        if customizeHubID != nil {
            customizeHubID = nil
            return true
        }
        guard screen != .dashboard else { return false }
        withAnimation(Motion.modeSwitch) { screen = isInsideSettings && screen != .settings ? .settings : .dashboard }
        return true
    }

    func toggle(_ target: PopoverScreen) {
        let isOpen = screen == target || (target == .settings && (isInsideSettings || screen == .settingsPage))
        withAnimation(Motion.modeSwitch) { screen = isOpen ? .dashboard : target }
    }

    func openSettings(_ page: SettingsPage) {
        settingsPage = page
        withAnimation(Motion.modeSwitch) { screen = .settingsPage }
    }

    func openAccounts(_ providerID: String?) {
        withAnimation(Motion.modeSwitch) {
            customizeProviderID = providerID
            customizeHubID = nil
            screen = .accounts
        }
    }

    func showDashboard(on tab: DashboardTab) {
        isCustomizing = false
        dashboardTab = tab
        withAnimation(Motion.modeSwitch) { screen = .dashboard }
    }

    func show(dashboardTab: DashboardTab) {
        self.dashboardTab = dashboardTab
        popoverShown = true
    }

    func beginAntigravitySignIn(on target: AntigravityTarget, expectedEmail: String? = nil) {
        signingInAgainProviderID = nil
        signingInAgainRemoteTarget = nil
        antigravitySignInTarget = target
        antigravityExpectedEmail = expectedEmail
        isAddingAccount = true
    }

    func beginRemoteAntigravityReauth(host: String, name: String, accountID: String, expectedEmail: String? = nil) {
        signingInAgainProviderID = nil
        antigravitySignInTarget = nil
        signingInAgainRemoteTarget = (host, name, accountID)
        antigravityExpectedEmail = expectedEmail
        isAddingAccount = true
    }

    func clearAddAccountContext() {
        signingInAgainProviderID = nil
        signingInAgainRemoteTarget = nil
        antigravitySignInTarget = nil
        antigravityExpectedEmail = nil
    }

    func reset() {
        isCustomizing = false
        if screen != .dashboard { screen = .dashboard }
        shareNotice.clear()
    }
}
