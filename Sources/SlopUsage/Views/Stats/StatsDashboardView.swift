import SwiftUI

/// The Stats tab: displays all-time and windowed coding usage statistics across local agent logs
/// and persisted provider API histories.
struct StatsDashboardView: View {
    @Environment(AppContainer.self) private var container

    private var stats: StatsStore { container.stats }

    var body: some View {
        @Bindable var stats = container.stats
        VStack(alignment: .leading, spacing: PanelMetrics.sectionSpacing) {
            #if os(iOS)
            Picker("Time Range", selection: $stats.selectedRange) {
                ForEach(StatsTimeRange.allCases, id: \.self) { Text(verbatim: $0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .controlSize(.large)
            #else
            CapsuleSegments(
                options: StatsTimeRange.allCases.map { ($0, $0.label) },
                selection: $stats.selectedRange,
                height: 24,
                fontSize: 11,
                selectsOnPress: true
            )

            if !stats.otherMachines.isEmpty {
                StatsMachinePicker(machines: stats.otherMachines, scope: $stats.scope)
            }
            #endif

            if stats.snapshot.isEmpty {
                emptyState
            } else {
                StatsContentCards(
                    snapshot: stats.snapshot,
                    focus: stats.metricFocus,
                    interactive: true,
                    isScanning: stats.isScanning,
                    onPickFocus: { stats.metricFocus = $0 },
                    onRescan: rescan
                )
            }
        }
        .onAppear {
            stats.refreshIfNeeded()
        }
    }

    /// An iPhone pulls down to refresh instead.
    private var rescan: (() -> Void)? {
        #if os(iOS)
        nil
        #else
        { Task { await stats.refresh(force: true, ignoreCache: false, refreshPricing: false) } }
        #endif
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            if stats.isScanning {
                MotionAwareProgressView(controlSize: .small)
                #if os(macOS)
                Text("Scanning Local Usage…")
                    .font(.panel(size: 13, weight: .semibold))
                Text("Reading local session logs and provider histories.")
                    .font(.panel(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                #endif
            } else {
                Image(systemName: "chart.bar.xaxis")
                    .font(.panel(size: 24))
                    .foregroundStyle(.secondary)
                Text("No Usage Data Yet")
                    .font(.panel(size: 13, weight: .semibold))
                Text(emptyMessage)
                    .font(.panel(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                #if os(macOS)
                Button("Scan Now") {
                    Task { await stats.refresh(force: true, ignoreCache: true, refreshPricing: false) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 2)
                #endif
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
        .cardSurface()
    }

    private var emptyMessage: String {
        #if os(macOS)
        stats.localScanningEnabled
            ? String(localized: "Use Claude Code, Codex, Copilot, OpenCode, or add a provider account to see stats.")
            : String(localized: "Local log scanning is turned off in Settings → Privacy.")
        #else
        stats.sharing.isEnabled
            ? String(localized: "Usage appears here once your computers have some to share.")
            : String(localized: "Connect your Mac in Settings → Machines to see the usage of your computers.")
        #endif
    }
}

/// Picks all machines or one of them. A menu, because names are long and there can be many.
struct StatsMachinePicker: View {
    let machines: [Machine]
    @Binding var scope: StatsScope
    @Environment(PopoverState.self) private var popover

    var body: some View {
        Menu {
            Picker("Machine", selection: $scope) {
                Label("All Machines", systemImage: "square.stack.3d.up").tag(StatsScope.allMachines)
                #if os(macOS)
                Label("This Mac", systemImage: "laptopcomputer").tag(StatsScope.thisMac)
                #endif
                Divider()
                ForEach(machines) { machine in
                    Label { Text(verbatim: machine.name) } icon: { Image(systemName: machine.symbol) }
                        .tag(StatsScope.machine(machine.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Manage Machines…") { popover.toggle(.machines) }
        } label: {
            #if os(iOS)
            Label(name, systemImage: symbol)
            #else
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
                Text(verbatim: name)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.panel(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.panel(size: 11, weight: .medium))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: PanelMetrics.scaled(24))
            .background(Theme.controlFill, in: Capsule())
            .contentShape(Capsule())
            #endif
        }
        #if os(macOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        #endif
        .accessibilityLabel("Machine")
        .accessibilityValue(name)
    }

    private var machine: Machine? {
        guard case .machine(let id) = scope else { return nil }
        return machines.first { $0.id == id }
    }

    var name: String {
        machine?.name ?? (scope == .thisMac ? String(localized: "This Mac") : String(localized: "All Machines"))
    }

    private var symbol: String {
        machine?.symbol ?? (scope == .thisMac ? "laptopcomputer" : "square.stack.3d.up")
    }
}

extension Machine {
    var symbol: String {
        switch os {
        case "linux": "server.rack"
        case "windows": "pc"
        default: "desktopcomputer"
        }
    }
}

/// Shared card stack used by both the live Stats tab and `StatsShareCard`.
struct StatsContentCards: View {
    let snapshot: StatsSnapshot
    let focus: StatsMetricFocus
    let interactive: Bool
    var isScanning = false
    var onPickFocus: ((StatsMetricFocus) -> Void)?
    var onRescan: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StatsHeroCard(snapshot: snapshot, isScanning: isScanning)
            StatsRecordsGrid(snapshot: snapshot)
            if !snapshot.allTimeDaily.isEmpty {
                StatsHeatmapCard(
                    daily: snapshot.allTimeDaily,
                    referenceDate: snapshot.computedAt,
                    interactive: interactive,
                    forcedMetric: interactive ? nil : .tokens
                )
            }
            if !snapshot.providers(for: focus).isEmpty {
                StatsProvidersCard(
                    providers: snapshot.providers(for: focus),
                    focus: focus,
                    onPickFocus: interactive ? onPickFocus : nil
                )
            }
            if !snapshot.models(for: focus).isEmpty {
                StatsModelsCard(
                    models: snapshot.models(for: focus),
                    focus: focus,
                    onPickFocus: interactive ? onPickFocus : nil
                )
            }
            if interactive, !snapshot.sources.isEmpty {
                StatsSourcesFooter(sources: snapshot.sources, isScanning: isScanning, onRescan: onRescan)
            }
        }
    }
}

/// Headline API-equivalent spend, total tokens, cache savings, and token mix bar.
private struct StatsHeroCard: View {
    let snapshot: StatsSnapshot
    let isScanning: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(headerTitle)
                    .font(.panel(size: 11, weight: .semibold))
                    .smoothTextChange(headerTitle)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if isScanning {
                    MotionAwareProgressView(controlSize: .mini)
                } else if let rate = snapshot.costPerMillionTokens {
                    Text(verbatim: "\(StatsFormat.usd(rate))/1M")
                        .font(.panel(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .smoothTextChange(rate)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: StatsFormat.usd(snapshot.totalCostUsd))
                    .font(.panel(size: 28, weight: .semibold))
                    .tracking(-0.6)
                    .monospacedDigit()
                    .smoothTextChange(snapshot.totalCostUsd)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    Text(verbatim: StatsFormat.tokens(snapshot.tokens.total))
                        .font(.panel(size: 12, weight: .medium))
                        .monospacedDigit()
                        .smoothTextChange(snapshot.tokens.total)
                    Text("tokens")
                        .font(.panel(size: 12))
                        .foregroundStyle(.secondary)
                    if snapshot.activeDaysInRange > 0 {
                        Text(verbatim: "·")
                            .foregroundStyle(.tertiary)
                        Text(verbatim: "\(snapshot.activeDaysInRange)d")
                            .font(.panel(size: 12))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .smoothTextChange(snapshot.activeDaysInRange)
                    }
                    if snapshot.totalSessions > 0 {
                        Text(verbatim: "·")
                            .foregroundStyle(.tertiary)
                        Text("\(snapshot.totalSessions) sessions")
                            .font(.panel(size: 12))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .smoothTextChange(snapshot.totalSessions)
                    }
                }
                .lineLimit(1)
            }

            if snapshot.cacheSavingsUsd >= 0.01 || snapshot.tokens.cacheHitRate != nil {
                HStack(spacing: 8) {
                    if snapshot.cacheSavingsUsd >= 0.01 {
                        Label {
                            Text("\(StatsFormat.usd(snapshot.cacheSavingsUsd)) saved")
                                .monospacedDigit()
                                .smoothTextChange(snapshot.cacheSavingsUsd)
                        } icon: {
                            Image(systemName: "bolt.fill")
                                .foregroundStyle(Theme.severityColor(.normal))
                        }
                        .font(.panel(size: 11))
                        .foregroundStyle(.secondary)
                    }
                    if let hitRate = snapshot.tokens.cacheHitRate, hitRate > 0 {
                        Label {
                            Text("\(StatsFormat.percent(hitRate)) cached")
                                .monospacedDigit()
                                .smoothTextChange(hitRate)
                        } icon: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .foregroundStyle(.secondary)
                        }
                        .font(.panel(size: 11))
                        .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
            }

            if snapshot.tokens.total > 0 {
                StatsTokenMixBar(tokens: snapshot.tokens)
            }
        }
        .padding(PanelMetrics.margin)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private var headerTitle: String {
        switch snapshot.range {
        case .allTime: String(localized: "All-Time API Spend")
        case .days30: String(localized: "Last 30 Days API Spend")
        case .days7: String(localized: "Last 7 Days API Spend")
        case .today: String(localized: "Today API Spend")
        }
    }
}

/// 2x2 grid of Streak, Longest Streak, Peak Day Spend, and Peak Day Tokens.
private struct StatsRecordsGrid: View {
    let snapshot: StatsSnapshot

    private let columns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8)
    ]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            recordTile(
                title: String(localized: "Current Streak"),
                icon: "flame.fill",
                iconColor: snapshot.streak.current > 0
                    ? (snapshot.streak.currentActiveToday ? Color(nsColor: .systemOrange) : Color(nsColor: .systemYellow))
                    : .secondary,
                value: "\(snapshot.streak.current)d",
                subtitle: currentStreakSubtitle
            )

            recordTile(
                title: String(localized: "Longest Streak"),
                icon: "trophy.fill",
                iconColor: Theme.severityColor(.normal),
                value: "\(snapshot.streak.longest)d",
                subtitle: longestStreakSubtitle
            )

            recordTile(
                title: String(localized: "Peak Day Spend"),
                icon: "dollarsign.circle.fill",
                iconColor: Color(nsColor: .systemGreen),
                value: snapshot.peakSpendDay.map { StatsFormat.usd($0.costUsd) } ?? "—",
                subtitle: snapshot.peakSpendDay.map { StatsCalendar.compactDateLabel($0.day) } ?? String(localized: "No priced usage")
            )

            recordTile(
                title: String(localized: "Peak Day Tokens"),
                icon: "sparkles",
                iconColor: Color(nsColor: .systemPurple),
                value: snapshot.peakTokenDay.map { StatsFormat.tokens($0.tokens) } ?? "—",
                subtitle: snapshot.peakTokenDay.map { StatsCalendar.compactDateLabel($0.day) } ?? String(localized: "No token usage")
            )
        }
    }

    private var currentStreakSubtitle: String {
        if snapshot.streak.current == 0 {
            return String(localized: "Start today")
        }
        return snapshot.streak.currentActiveToday
            ? String(localized: "Active today")
            : String(localized: "Use today to keep")
    }

    private var longestStreakSubtitle: String {
        guard let start = snapshot.streak.longestStartDay,
              let end = snapshot.streak.longestEndDay
        else { return String(localized: "No activity yet") }
        if start == end {
            return StatsCalendar.compactDateLabel(start)
        }
        return "\(StatsCalendar.compactDateLabel(start)) – \(StatsCalendar.compactDateLabel(end))"
    }

    private func recordTile(
        title: String,
        icon: String,
        iconColor: Color,
        value: String,
        subtitle: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.panel(size: 10, weight: .semibold))
                    .foregroundStyle(iconColor)
                Text(verbatim: title)
                    .font(.panel(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(verbatim: value)
                .font(.panel(size: 18, weight: .semibold))
                .tracking(-0.3)
                .monospacedDigit()
                .smoothTextChange(value)
                .lineLimit(1)
            Text(verbatim: subtitle)
                .font(.panel(size: 10.5))
                .smoothTextChange(subtitle)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }
}

/// Stacked proportional token-mix bar + compact legend (Input, Cache Read, Cache Write, Output, Reasoning).
private struct StatsTokenMixBar: View {
    let tokens: TokenCounts

    private struct Part: Identifiable {
        let id: String
        let title: String
        let count: Int
        let shade: Double
    }

    private var parts: [Part] {
        var list: [Part] = []
        if tokens.cachedInput > 0 {
            list.append(Part(id: "cacheRead", title: String(localized: "Cache Read"), count: tokens.cachedInput, shade: 1.0))
        }
        if tokens.uncachedInput > 0 {
            list.append(Part(id: "input", title: String(localized: "Input"), count: tokens.uncachedInput, shade: 0.65))
        }
        if tokens.cacheCreation > 0 {
            list.append(Part(id: "cacheWrite", title: String(localized: "Cache Write"), count: tokens.cacheCreation, shade: 0.42))
        }
        if tokens.nonReasoningOutput > 0 {
            list.append(Part(id: "output", title: String(localized: "Output"), count: tokens.nonReasoningOutput, shade: 0.26))
        }
        if tokens.reasoning > 0 {
            list.append(Part(id: "reasoning", title: String(localized: "Reasoning"), count: tokens.reasoning, shade: 0.14))
        }
        return list.sorted { $0.count > $1.count }
    }

    var body: some View {
        let shown = parts
        let sum = Double(max(1, shown.reduce(0) { $0 + $1.count }))
        VStack(alignment: .leading, spacing: 7) {
            GeometryReader { proxy in
                let gap = CGFloat(max(0, shown.count - 1))
                let room = max(0, proxy.size.width - gap)
                HStack(spacing: 1) {
                    ForEach(shown) { part in
                        Theme.severityColor(.normal)
                            .opacity(part.shade)
                            .frame(width: max(2, room * Double(part.count) / sum))
                    }
                }
            }
            .frame(height: PanelMetrics.scaled(6))
            .clipShape(Capsule())
            .accessibilityHidden(true)

            let split = (shown.count + 1) / 2
            HStack(alignment: .top, spacing: 10) {
                legendColumn(Array(shown.prefix(split)))
                Spacer(minLength: 0)
                legendColumn(Array(shown.dropFirst(split)))
            }
        }
    }

    private func legendColumn(_ items: [Part]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(items) { part in
                HStack(spacing: 5) {
                    Circle()
                        .fill(Theme.severityColor(.normal).opacity(part.shade))
                        .frame(width: PanelMetrics.scaled(6), height: PanelMetrics.scaled(6))
                    Text(verbatim: part.title)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text(verbatim: StatsFormat.tokens(part.count))
                        .monospacedDigit()
                        .smoothTextChange(part.count)
                }
                .font(.panel(size: 10.5))
                .lineLimit(1)
            }
        }
    }
}
