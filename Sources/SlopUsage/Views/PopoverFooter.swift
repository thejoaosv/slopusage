#if canImport(AppKit)
import AppKit
#endif
import SwiftUI

struct PopoverFooter: View {
    @Environment(AppContainer.self) private var container
    @Environment(PopoverState.self) private var popover
    @Environment(WidgetDataStore.self) private var dataStore
    @Environment(LayoutStore.self) private var layout
    #if os(macOS)
    @Environment(UpdaterController.self) private var updater
    #endif
    @Environment(\.colorScheme) private var colorScheme
    let screen: PopoverScreen

    @ViewBuilder
    var body: some View {
        Group {
            if screen == .dashboard {
                HStack(alignment: .center, spacing: 8) {
                    footerIdentity
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .trailing) {
                            HStack(spacing: 8) {
                                if offersUpdate { updateButton.transition(.opacity) }
                                if hasTabAction { tabButton.transition(.opacity) }
                            }
                            .animation(Motion.navigation, value: popover.dashboardTab)
                            .animation(Motion.navigation, value: offersUpdate)
                        }
                        // The button animates its width alone, while the footer jumps with the panel's height.
                        .geometryGroup()
                    optionsMenu
                }
                .padding(.horizontal, 4)
                .task(id: popover.popoverShown) {
                    guard popover.popoverShown else { return }
                    container.stats.sharing.refresh()
                    await container.machineUpdates.check()
                }
            } else if screen == .accounts, popover.accountsPage == .list {
                addAccountButton
                    .transition(.asymmetric(insertion: .opacity.animation(Motion.navigation), removal: .identity))
            } else {
                EmptyView()
            }
        }
        .frame(minHeight: PanelMetrics.scaled(26))
        .padding(.horizontal, PanelMetrics.margin)
        .padding(.top, DashboardContentView.barGap)
        .padding(.bottom, PanelMetrics.margin)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) {
            if screen == .dashboard, let id = popover.shareNotice.id {
                shareCopiedPill
                    .id(id)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                    .offset(y: -34)
            }
        }
        .animation(Motion.spring, value: popover.shareNotice.id)
    }

    private var addAccountButton: some View {
        Button { popover.isAddingAccount = true } label: {
            Text("Add New Account")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }

    private var liveBoard: PriorityBoard {
        dataStore.priorityBoard(in: layout.displayGroups, now: Date(), hidingEmails: !container.hideFromScreenShare.isEnabled)
    }

    private var offersUpdate: Bool {
        container.machineUpdates.isUpdating || container.machineUpdates.hasUpdates
    }

    private var updateButton: some View {
        let updating = container.machineUpdates.isUpdating
        return Button { container.updateAllMachines() } label: {
            Group {
                if updating {
                    MotionAwareProgressView(controlSize: .mini)
                } else {
                    Image(systemName: "arrow.down")
                        .font(.panel(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: PanelMetrics.scaled(26), height: PanelMetrics.scaled(26))
            .glassControl(in: Circle(), tint: updating ? nil : .accentColor)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(updating ? "Updating SlopUsage…" : container.machineUpdates.outdated.isEmpty ? "Update" : "Update All Machines")
    }

    private var hasTabAction: Bool {
        switch popover.dashboardTab {
        case .allUsage: !layout.customizableGroups.isEmpty
        case .stats: !container.stats.snapshot.isEmpty
        case .priority: liveBoard.hasRows
        }
    }

    /// Customize on All Usage, and a copy of the tab as a picture on the others. It is one button, so its
    /// glass stretches from tab to tab. A new one per tab flashes as its glass appears.
    private var tabButton: some View {
        let customizes = popover.dashboardTab == .allUsage
        let editing = popover.isCustomizing
        return Button(action: performTabAction) {
            // Both titles size the capsule so Done stays under the pointer in every language.
            ZStack {
                Label("Customize", systemImage: "switch.2")
                    .labelStyle(.titleAndIcon)
                    .opacity(editing ? 0 : 1)
                Text("Done")
                    .foregroundStyle(.white)
                    .opacity(editing ? 1 : 0)
            }
            .font(.panel(size: 12, weight: .medium))
            .fixedSize()
            .padding(.horizontal, 10)
            .opacity(customizes ? 1 : 0)
            .frame(width: customizes ? nil : PanelMetrics.scaled(26), height: PanelMetrics.scaled(26))
            .overlay {
                Image(systemName: Clipboard.pictureSymbol)
                    .font(.panel(size: 12, weight: .semibold))
                    .opacity(customizes ? 0 : 1)
            }
            .clipShape(Capsule())
            .glassControl(in: Capsule(), tint: editing ? .accentColor : nil)
            .contentShape(Capsule())
            .animation(Motion.modeSwitch, value: editing)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tabActionLabel)
    }

    private var tabActionLabel: Text {
        switch popover.dashboardTab {
        case .allUsage: popover.isCustomizing ? Text("Done") : Text("Customize")
        #if os(macOS)
        case .stats: Text("Copy Stats Screenshot")
        case .priority: Text("Copy Priority Screenshot")
        #else
        case .stats, .priority: Text("Share Screenshot")
        #endif
        }
    }

    /// The pictures are drawn from what is live when clicked.
    private func performTabAction() {
        let copied: Bool
        switch popover.dashboardTab {
        case .allUsage:
            return popover.isCustomizing.toggle()
        case .stats:
            copied = ShareCardRenderer.copy(StatsShareCard(
                snapshot: container.stats.snapshot, focus: container.stats.metricFocus, appearance: colorScheme
            ), named: "stats")
        case .priority:
            copied = ShareCardRenderer.copy(PriorityShareCard(
                board: liveBoard, now: Date(), appearance: colorScheme, blursAccountNames: container.hideFromScreenShare.isEnabled
            ), named: "priority")
        }
        if copied { popover.shareNotice.present() }
    }

    /// The Options pull-down behind a round button. Check for Updates… stays listed on every build and
    /// disables itself while Sparkle can't check: a dev build with no feed, or a check already running.
    /// Accounts and Settings carry their key equivalents
    /// only as labels: while the menu is closed `PopoverKeyReader` handles (and consumes) them first, so
    /// they can't double-fire. ⌘Q is unowned elsewhere, so it rides its menu item directly.
    private var optionsMenu: some View {
        Menu {
            Button { popover.toggle(.accounts) } label: {
                Label("Accounts", systemImage: "person.crop.circle")
            }
            .keyboardShortcut(.return, modifiers: [])

            Button { popover.toggle(.settings) } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .keyboardShortcut(",")

            #if os(macOS)
            Divider()

            Button { updater.checkForUpdates() } label: {
                Label("Check for Updates…", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(!updater.canCheckForUpdates)
            #endif

            Divider()

            Link(destination: URL(string: "https://github.com/thejoaosv/slopusage/issues/new/choose")!) {
                Label("Report an Issue…", systemImage: "ladybug")
            }

            #if os(macOS)
            Button { AboutPanel.present() } label: {
                Label("About SlopUsage", systemImage: "info.circle")
            }
            Button(role: .destructive) { NSApplication.shared.terminate(nil) } label: {
                Label("Quit SlopUsage", systemImage: "power")
            }
            .keyboardShortcut("q")
            #endif
        } label: {
            Image(systemName: "gearshape")
                .font(.panel(size: 13, weight: .semibold))
                .frame(width: PanelMetrics.scaled(26), height: PanelMetrics.scaled(26))
                .glassControl(in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Options")
    }

    private var shareCopiedPill: some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill")
                .font(.panel(size: 11, weight: .semibold))
            Text(String(localized: "Copied to clipboard"))
                .font(.panel(size: 12, weight: .semibold))
        }
        .foregroundStyle(Theme.positive)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }

    /// The version over the refresh countdown, as 0.7 showed them.
    private var footerIdentity: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if os(macOS)
            Text("SlopUsage \(AppInfo.version)")
            #else
            PhoneLinkStatus()
            #endif
            if !layout.displayGroups.isEmpty { nextUpdateButton }
            #if SLOPUSAGE_DEVELOPMENT && os(macOS)
            DemoDataLabel()
            #endif
        }
        .lineLimit(1)
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    private var nextUpdateButton: some View {
        Button {
            refreshNow()
        } label: {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 5) {
                    Text(updateStatusText(now: context.date))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    if isUpdating {
                        MotionAwareProgressView(controlSize: .mini)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("r", modifiers: .command)
        .hoverTooltip(String(localized: "Refresh now (⌘R)"))
        .disabled(isUpdating)
    }

    private var isUpdating: Bool {
        container.isRefreshingNow || !dataStore.refreshingProviderIDs.isEmpty
    }

    private func refreshNow() {
        guard !isUpdating else { return }
        Task { await container.refreshNow() }
    }

    private func updateStatusText(now: Date) -> String {
        if isUpdating { return String(localized: "Updating…") }
        let base = dataStore.lastRefreshAt ?? now
        let remaining = max(0, base.addingTimeInterval(RefreshSetting.interval).timeIntervalSince(now))
        let totalSeconds = Int(remaining.rounded(.up))
        if totalSeconds >= 60 {
            let minutes = Int((Double(totalSeconds) / 60).rounded(.up))
            return String(localized: "Next update in \(minutes)m")
        }
        return String(localized: "Next update in \(totalSeconds)s")
    }
}
