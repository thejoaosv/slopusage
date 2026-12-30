import Foundation
import Observation

/// Observable store powering the Stats tab: orchestrates local scanning, LiteLLM API pricing,
/// persisted SlopUsage API histories, and range/metric switching.
@MainActor
@Observable
final class StatsStore {
    static let localScanningEnabledKey = "statsLocalScanningEnabled"
    static let selectedRangeKey = "statsSelectedRange"
    static let scopeKey = "statsScope"

    private let defaults: UserDefaults
    private let scanner: StatsScannerActor
    private let pricingLoader: ModelPricingLoader
    let apiHistoryStore: PersistedProviderHistoryStore
    let sharing: MachineSharing
    private let now: () -> Date
    private let calendar: Calendar

    private(set) var snapshot: StatsSnapshot
    private(set) var isScanning = false
    private(set) var lastScannedAt: Date?

    /// Cached raw scan result so switching time ranges (`All Time` / `30d` / `7d` / `Today`) is instantaneous.
    @ObservationIgnored private var latestLocalRecords: [StatsRecord] = []
    /// `latestLocalRecords` in the form other machines share, so a chat that is on two machines counts once.
    @ObservationIgnored private var condensedLocalRecords: [StatsRecord]?
    @ObservationIgnored private var latestLocalSources: [StatsSourceReport] = []
    @ObservationIgnored private var latestAPIHistory: [PersistedAPIDay] = []
    /// What the user's Mac recorded, on an iPhone, and the iPhone's own accounts it covers.
    @ObservationIgnored private var macAPIHistory: (days: [PersistedAPIDay], covering: Set<String>) = ([], [])
    @ObservationIgnored private var latestRateTable: ModelRateTable = .bundled
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var isUsingSyntheticRecords = false

    private static let autoRefreshInterval: TimeInterval = 5 * 60

    var localScanningEnabled: Bool {
        didSet {
            defaults.set(localScanningEnabled, forKey: Self.localScanningEnabledKey)
            if localScanningEnabled {
                Task { await refresh(force: true) }
            } else {
                latestLocalRecords = []
                condensedLocalRecords = nil
                latestLocalSources = []
                recomputeSnapshot()
            }
        }
    }

    var selectedRange: StatsTimeRange {
        didSet {
            defaults.set(selectedRange.rawValue, forKey: Self.selectedRangeKey)
            recomputeSnapshot()
        }
    }

    /// All machines while the chosen one has nothing to show, as after it is removed.
    var scope: StatsScope {
        get {
            if case .machine(let id) = chosenScope, !otherMachines.contains(where: { $0.id == id }) { return .allMachines }
            return chosenScope
        }
        set {
            chosenScope = newValue
            defaults.set(newValue.rawValue, forKey: Self.scopeKey)
            recomputeSnapshot()
        }
    }
    private var chosenScope: StatsScope

    /// The machines with usage to show. Without any, there is no scope to choose.
    var otherMachines: [Machine] {
        sharing.machines.filter { $0.usage?.rows.isEmpty == false && !sharing.leftOut.contains($0.id) }
    }

    var metricFocus: StatsMetricFocus {
        didSet {
            defaults.set(metricFocus.rawValue, forKey: StatsMetricFocus.defaultsKey)
        }
    }

    init(
        defaults: UserDefaults = .standard,
        http: any HTTPClient = URLSessionHTTPClient(),
        scanner: StatsScannerActor = StatsScannerActor(),
        apiHistoryStore: PersistedProviderHistoryStore = PersistedProviderHistoryStore(),
        sharing: MachineSharing? = nil,
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = .current
    ) {
        self.defaults = defaults
        self.scanner = scanner
        self.pricingLoader = ModelPricingLoader(fetch: { url in
            guard let response = try? await http.get(url, timeout: 15), response.isSuccess else { return nil }
            return response.body
        })
        self.apiHistoryStore = apiHistoryStore
        self.now = now
        self.calendar = calendar
        let initialRange = defaults.enumValue(forKey: Self.selectedRangeKey, default: StatsTimeRange.allTime)
        self.selectedRange = initialRange
        self.metricFocus = defaults.enumValue(forKey: StatsMetricFocus.defaultsKey, default: StatsMetricFocus.tokens)
        self.chosenScope = defaults.enumValue(forKey: Self.scopeKey, default: StatsScope.allMachines)
        self.localScanningEnabled = defaults.bool(forKey: Self.localScanningEnabledKey, default: true)
        self.snapshot = .empty(range: initialRange, at: now())
        // UserDefaults is safe to read from any thread; it just isn't marked so.
        nonisolated(unsafe) let settings = defaults
        self.sharing = sharing ?? MachineSharing(defaults: defaults, directory: MachineDirectory()) { sharing in
            // The setting is read for each count, so turning log scanning off also stops sharing the logs.
            MachineServer(source: SharedUsageSource { source in
                Task { @MainActor in
                    let scans = settings.bool(forKey: Self.localScanningEnabledKey, default: true)
                    source.publish(scans ? await scanner.scanAll().records : [])
                }
            }, version: AppInfo.version, limits: { [weak sharing] refreshing, body in
                // The server answers on its own thread.
                DispatchQueue.main.sync { MainActor.assumeIsolated { sharing?.limits(refreshing, body) } }
            }, shelf: sharing.shelf, join: { [weak sharing] body, machine in
                DispatchQueue.main.sync { MainActor.assumeIsolated { sharing?.join(body, machine) } }
            }, antigravity: { [weak sharing] body in
                DispatchQueue.main.sync { MainActor.assumeIsolated { sharing?.antigravity(body) } }
            }, phone: { [weak sharing] name, isLeaving in
                DispatchQueue.main.sync { MainActor.assumeIsolated { sharing?.heard(from: name, isLeaving: isLeaving) } }
            }) { [weak sharing] in
                DispatchQueue.main.sync { MainActor.assumeIsolated { sharing?.installUpdate() ?? false } }
            }
        }
        self.sharing.didChange = { [weak self] in self?.recomputeSnapshot() }
        self.sharing.start()
    }

    /// Feeds a freshly fetched provider `UsageHistory` into persistent storage and updates stats.
    func recordProviderHistory(providerKind: ProviderKind, accountID: String, history: UsageHistory) {
        guard !isUsingSyntheticRecords else { return }
        Task {
            await apiHistoryStore.record(providerKind: providerKind, accountID: accountID, history: history)
            latestAPIHistory = await apiHistoryStore.allEntries()
            recomputeSnapshot()
        }
    }

    /// The same, as the main machine recorded it.
    func recordProviderHistory(_ days: [PersistedAPIDay]) {
        guard !isUsingSyntheticRecords, !days.isEmpty else { return }
        Task {
            await apiHistoryStore.record(days)
            let entries = await apiHistoryStore.allEntries()
            guard Set(entries) != Set(latestAPIHistory) else { return }
            latestAPIHistory = entries
            recomputeSnapshot()
        }
    }

    /// The daily usage the providers reported, wherever it was recorded.
    var apiHistory: [PersistedAPIDay] {
        macAPIHistory.days + latestAPIHistory.filter { !macAPIHistory.covering.contains($0.accountID) }
    }

    func setMacAPIHistory(_ days: [PersistedAPIDay], covering accountIDs: Set<String>) {
        guard !isUsingSyntheticRecords, days != macAPIHistory.days || accountIDs != macAPIHistory.covering else { return }
        macAPIHistory = (days, accountIDs)
        recomputeSnapshot()
    }

    /// Triggers a scan if stale or forced. Safe to call when the Stats tab appears or on ⌘R.
    func refreshIfNeeded() {
        guard !isUsingSyntheticRecords else { return }
        if let lastScannedAt, now().timeIntervalSince(lastScannedAt) < Self.autoRefreshInterval {
            return
        }
        Task { await refresh(force: false) }
    }

    func refresh(force: Bool = false, ignoreCache: Bool = false, refreshPricing: Bool = false) async {
        guard !isUsingSyntheticRecords else { return }
        sharing.refresh()
        if let running = scanTask {
            guard force else { return }
            await running.value
        }

        let work = Task {
            isScanning = true
            defer {
                isScanning = false
                scanTask = nil
            }

            async let ratesTask = pricingLoader.load(forceRefresh: refreshPricing)
            async let historyTask = apiHistoryStore.allEntries()

            let scanOutput: StatsScannerActor.ScanOutput
            if localScanningEnabled {
                scanOutput = await scanner.scanAll(ignoreCache: ignoreCache)
            } else {
                scanOutput = StatsScannerActor.ScanOutput(records: [], sources: [])
            }

            let rates = await ratesTask
            let history = await historyTask

            latestLocalRecords = scanOutput.records
            condensedLocalRecords = nil
            latestLocalSources = scanOutput.sources
            latestAPIHistory = history
            latestRateTable = rates
            lastScannedAt = now()
            recomputeSnapshot()
        }
        scanTask = work
        await work.value
    }

    /// Loads synthetic records directly (used in Development Demo Mode and tests without touching disk).
    func loadSynthetic(
        records: [StatsRecord],
        sources: [StatsSourceReport] = [],
        apiHistory: [PersistedAPIDay] = [],
        rates: ModelRateTable = .bundled
    ) {
        isUsingSyntheticRecords = true
        latestLocalRecords = records
        condensedLocalRecords = nil
        latestLocalSources = sources
        latestAPIHistory = apiHistory
        latestRateTable = rates
        lastScannedAt = now()
        recomputeSnapshot()
    }

    /// The year over all machines, whichever scope the Stats tab shows. Nil when it has nothing to tell.
    func wrapped(year: Int) async -> WrappedReport? {
        let (local, condensed, history, rates) = (latestLocalRecords, condensedLocalRecords, apiHistory, latestRateTable)
        let others = otherMachines
        let (now, calendar) = (now(), calendar)
        let thisMac = String(localized: "This Mac")
        return await Task.detached(priority: .userInitiated) {
            // Condensed like the other machines' usage, so a chat that is on two of them counts once.
            let mine = condensed ?? MachineUsage(records: local).statsRecords
            // An iPhone runs no agents, so it isn't one of the machines.
            let usage = mine.isEmpty ? [] : [WrappedReport.Usage(name: thisMac, os: "macOS", records: mine)]
            return WrappedReport.make(
                year: year,
                usages: usage + others.map { WrappedReport.Usage(name: $0.name, os: $0.os, records: $0.usage?.statsRecords ?? []) },
                apiHistory: history, rates: rates, now: now, calendar: calendar
            )
        }.value
    }

    private func recomputeSnapshot() { snapshot = makeSnapshot(of: scope, range: selectedRange) }

    /// Everything there is, whichever machine and range the Stats tab shows.
    func fullSnapshot() -> StatsSnapshot { makeSnapshot(of: .allMachines, range: .allTime) }

    private func makeSnapshot(of scope: StatsScope, range: StatsTimeRange) -> StatsSnapshot {
        var records = latestLocalRecords
        var sources = latestLocalSources
        var apiHistory = apiHistory
        let shown = switch scope {
        case .allMachines: otherMachines
        case .thisMac: [Machine]()
        case .machine(let id): otherMachines.filter { $0.id == id }
        }
        if !shown.isEmpty {
            let others = shown.flatMap { $0.usage?.statsRecords ?? [] }
            let otherSources = Dictionary(grouping: others, by: \.provider).map {
                StatsSourceReport(provider: $0.key, origin: .localLogs, scannedFiles: 0, records: $0.value.count)
            }
            if scope == .allMachines {
                let condensed = condensedLocalRecords ?? MachineUsage(records: latestLocalRecords).statsRecords
                condensedLocalRecords = condensed
                records = condensed + others
                sources += otherSources
            } else {
                records = others
                sources = otherSources
                // It belongs to the accounts, not to one machine.
                apiHistory = []
            }
        }
        return StatsAggregator.aggregate(
            localRecords: records,
            apiHistory: apiHistory,
            sources: sources,
            rates: latestRateTable,
            range: range,
            now: now(),
            calendar: calendar
        )
    }
}
