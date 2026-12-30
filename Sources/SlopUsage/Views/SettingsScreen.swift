import AppKit
import KeyboardShortcuts
import SwiftUI

/// One page of Settings, which `SettingsList` opens.
struct SettingsScreen: View {
    var openURL: (URL) -> Void = { _ = NSWorkspace.shared.open($0) }
    var notifications = AppNotifications.shared

    @Environment(AppContainer.self) private var container
    @Environment(PopoverState.self) private var popover
    @Environment(UpdaterController.self) private var updater
    @Environment(LayoutStore.self) private var layout
    @AppStorage(DashboardTab.defaultKey) private var defaultTab = DashboardTab.priority
    @AppStorage(LogLevelSetting.key) private var logLevel = LogLevelSetting.info
    @State private var launchAtLogin = LaunchAtLoginSetting()
    @State private var commandLineTool = CommandLineToolInstaller()
    @State private var scrollPosition = ScrollPosition(edge: .top)

    /// How far a grouped `Form` already sets its cards in from every edge.
    private static let formRowInset: CGFloat = 20

    var body: some View {
        Form {
            switch popover.settingsPage {
            case .general: generalPage
            case .display: DisplaySettings()
            case .menuBar: menuBarPage
            case .alerts: AlertSettings(notifications: notifications) { notificationSettingsButton }
            case .privacy: privacyPage
            case .advanced: advancedPage
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.never)
        .contentMargins(.horizontal, PanelMetrics.margin - Self.formRowInset, for: .scrollContent)
        .contentMargins(.top, DashboardContentView.barGap - Self.formRowInset, for: .scrollContent)
        .contentMargins(.bottom, PanelMetrics.margin - Self.formRowInset, for: .scrollContent)
        .scrollPosition($scrollPosition)
        .onChange(of: popover.settingsPage) { scrollPosition.scrollTo(edge: .top) }
        .onChange(of: popover.screen, initial: true) { _, screen in
            if screen == .settingsPage {
                scrollPosition.scrollTo(edge: .top)
                launchAtLogin.refreshStatus()
                commandLineTool.refreshStatus()
            }
        }
    }

    @ViewBuilder
    private var generalPage: some View {
        Section {
            Toggle("Launch at Login", isOn: Binding(
                get: { launchAtLogin.isEnabled },
                set: { launchAtLogin.update(to: $0) }
            ))
            SettingsPicker("Default Tab", selection: $defaultTab, options: DashboardTab.allCases.map { ($0, $0.label) })
            LabeledContent("Global Shortcut") {
                KeyboardShortcuts.Recorder(for: .togglePopover)
                    .disabled(popover.screen != .settingsPage)
            }
        } footer: {
            if let errorMessage = launchAtLogin.errorMessage {
                SettingsNote(errorMessage)
            }
        }
        .onChange(of: defaultTab) { _, newValue in popover.dashboardTab = newValue }
        updatesSection
    }

    @ViewBuilder
    private var updatesSection: some View {
        @Bindable var updater = updater
        Section("Updates") {
            Toggle("Check Automatically", isOn: $updater.automaticallyChecksForUpdates)
                .disabled(!updater.isActive)
            Toggle("Beta Updates", isOn: $updater.betaChannelEnabled)
                .disabled(!updater.isActive)
            HStack {
                Spacer(minLength: 0)
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
            }
        }
    }

    @ViewBuilder
    private var menuBarPage: some View {
        @Bindable var layout = layout
        Section {
            SettingsPicker("Max Accounts Shown", selection: $layout.menuBarLimit, options: MenuBarLimit.allCases.map { ($0, $0.label) })
            Toggle(isOn: $layout.menuBarPriorityOnly) {
                SettingsRowTitle("Show Priority Only", info: "Show only limits that need attention\nbased on your set thresholds.")
            }
        }
    }

    var notificationSettingsButton: some View {
        Button {
            openURL(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier!)")!)
            (NSApp.keyWindow as? MenuBarPanel)?.onDismiss?()
        } label: {
            Text("Notifications are off for SlopUsage in \(Text("System Settings").foregroundColor(.accentColor)).")
                .font(.system(size: 11))
                .foregroundStyle(Theme.notice)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var privacyPage: some View {
        @Bindable var hideFromScreenShare = container.hideFromScreenShare
        @Bindable var stats = container.stats
        Section {
            Toggle(isOn: $hideFromScreenShare.isEnabled) {
                SettingsRowTitle("Privacy Mode", info: "Hide usage and account names from screen recordings")
            }
        }
        Section("Local Logs") {
            Toggle(isOn: $stats.localScanningEnabled) {
                SettingsRowTitle("Local Log Scanning", info: "Scan local Claude Code, Codex, Copilot, OpenCode, Antigravity, Pi, and Muse logs for the Stats tab.")
            }
            HStack {
                Text("Usage Stats")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Rescan Now") {
                    Task { await stats.refresh(force: true, ignoreCache: true, refreshPricing: true) }
                }
                .disabled(stats.isScanning)
            }
        }
    }

    @ViewBuilder
    private var advancedPage: some View {
        #if SLOPUSAGE_DEVELOPMENT
        DevelopmentDataSettings()
        #endif
        Section {
            LabeledContent {
                switch commandLineTool.status {
                case .installed:
                    Button("Uninstall") { commandLineTool.uninstall() }
                case .notInstalled, .linkedToAnotherCopy:
                    Button("Install…") { commandLineTool.install() }
                case .conflict:
                    Text("Unavailable")
                        .foregroundStyle(.secondary)
                }
            } label: {
                SettingsRowTitle("Terminal Helper", info: "Adds a global slopusage command that prints the usage the app last fetched.")
            }
        } header: {
            Text("Command Line")
        } footer: {
            if commandLineTool.status == .conflict {
                SettingsNote(String(localized: "\(commandLineTool.destinationPath) already exists and wasn't installed by SlopUsage."))
            } else if let errorMessage = commandLineTool.errorMessage {
                SettingsNote(errorMessage)
            } else if case .linkedToAnotherCopy = commandLineTool.status {
                SettingsNote(String(localized: "\(commandLineTool.destinationPath) points at another copy of SlopUsage. Install points it at this one."))
            }
        }
        Section {
            Picker(selection: $logLevel) {
                ForEach(LogLevelSetting.allCases, id: \.self) { Text($0.label).tag($0) }
            } label: {
                SettingsRowTitle("Log Level", info: "How much detail SlopUsage writes to the macOS log. Choose Debug while you reproduce a problem.")
            }
        } header: {
            Text("Debug")
        }
    }
}
