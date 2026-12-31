import BackgroundTasks
import SwiftUI
import WidgetKit

@main
struct SlopUsageMobileApp: App {
    private static let refreshID = "com.thejoaosv.slopusage.mobile.refresh"

    private let session: PhoneSession
    @Environment(\.scenePhase) private var scenePhase

    init() {
        AppLog.bootstrap()
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
        session = .make()
        session.container.popover.dashboardTab = .preferred(in: PhoneStorage.defaults)
        AppNotifications.shared.registerAsDelegate { [popover = session.container.popover] in popover.showDashboard(on: .priority) }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session.link)
                .environment(session.container)
                .environment(session.container.layout)
                .environment(session.container.dataStore)
                .environment(session.container.stats)
                .environment(session.container.renaming)
                .environment(session.container.popover)
                .reduceAnimationsWhenRequested()
                .defaultAppStorage(PhoneStorage.defaults)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                session.container.popover.popoverShown = true
                // Clear any transient network/timeout errors from before suspension and refresh right away.
                session.container.mainLimits.clearUnreachableCache()
                session.link.clearThrottle()
                session.container.dataStore.clearTransientBackoffs()
                session.container.startRefreshing()
            case .background:
                session.container.popover.popoverShown = false
                // Stop the foreground loop before iOS freezes sockets so resuming later doesn't hit stale timeouts.
                session.link.cancelInFlight()
                session.container.stopRefreshing()
                session.updateWidgets()
                Self.scheduleRefresh()
            default: break
            }
        }
        .backgroundTask(.appRefresh(Self.refreshID)) {
            await Self.scheduleRefresh()
            await session.refreshInBackground()
        }
    }

    /// iOS decides when it runs. This is the soonest.
    private static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            AppLog.warn(.refresh, "could not schedule a background refresh: \(error.logDescription)")
        }
    }
}

extension PhoneSession {
    fileprivate static func make() -> PhoneSession {
        #if SLOPUSAGE_DEVELOPMENT
        return DemoMac.makeSession()
        #else
        let accounts = AccountStore(defaults: PhoneStorage.defaults)
        return PhoneSession(accounts: accounts, defaults: PhoneStorage.defaults)
        #endif
    }

    /// Reads limits, updates stats, evaluates alerts, and refreshes widgets quickly within iOS's background
    /// window so iOS keeps granting frequent background refreshes and never leaves stale timeout banners.
    func refreshInBackground() async {
        container.dataStore.clearTransientBackoffs()
        await withTaskCancellationHandler {
            let asking = Task { await container.askOthers(forced: false) }
            let stats = Task { await container.stats.refresh(force: false) }
            await container.dataStore.refreshAll()
            guard !Task.isCancelled else {
                asking.cancel()
                stats.cancel()
                updateWidgets()
                return
            }
            await container.sendAlerts()
            updateWidgets()

            // Give peer discovery and stats a short bounded window to finish without burning iOS's budget.
            let budget = ContinuousClock.now + .seconds(12)
            let waitPeers = Task {
                await asking.value
                await stats.value
                while !Task.isCancelled, container.stats.sharing.isRefreshing, ContinuousClock.now < budget {
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            let deadline = Task {
                try? await Task.sleep(until: budget, clock: .continuous)
                waitPeers.cancel()
            }
            await waitPeers.value
            deadline.cancel()
            asking.cancel()
            stats.cancel()
            updateWidgets()
        } onCancel: {
            Task { @MainActor in
                self.container.dataStore.cancelInFlight()
                self.updateWidgets()
            }
        }
    }

    func updateWidgets() {
        WidgetStats(daily: container.stats.fullSnapshot().allTimeDaily).save()
        WidgetCenter.shared.reloadAllTimelines()
    }
}
