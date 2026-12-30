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
                session.container.startRefreshing()
                Task { await session.container.askOthers(forced: false) }
            case .background:
                session.container.popover.popoverShown = false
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

    /// Reads the limits, alerts about them, and brings the widgets up to date.
    func refreshInBackground() async {
        let stats = Task { await container.stats.refresh(force: true) }
        // iOS gives this half a minute, and a machine that is off takes ten seconds of it.
        let asking = Task { await container.askOthers(forced: true) }
        await container.dataStore.refreshAll()
        await container.sendAlerts()
        updateWidgets()
        await asking.value
        await stats.value
        for _ in 0..<20 where container.stats.sharing.isRefreshing { try? await Task.sleep(for: .milliseconds(500)) }
        updateWidgets()
    }

    func updateWidgets() {
        WidgetStats(daily: container.stats.fullSnapshot().allTimeDaily).save()
        WidgetCenter.shared.reloadAllTimelines()
    }
}
