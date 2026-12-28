import SwiftUI

/// Interactive 16-week daily activity heatmap supporting daily tokens and daily API spend,
/// month labels, hover/tap day inspection with provider breakdown, daily averages, and legend.
struct StatsHeatmapCard: View {
    let daily: [StatsDailyPoint]
    let referenceDate: Date
    let interactive: Bool
    var forcedMetric: StatsHeatmapMetric?

    @AppStorage(StatsHeatmapMetric.defaultsKey) private var storedMetric = StatsHeatmapMetric.tokens
    @State private var hoveredCell: StatsHeatmapCell?
    @State private var pinnedDay: String?

    private var activeMetric: StatsHeatmapMetric {
        forcedMetric ?? storedMetric
    }

    var body: some View {
        let grid = StatsHeatmapGrid.build(
            daily: daily,
            metric: activeMetric,
            referenceDate: referenceDate
        )
        let inspectedCell = resolveInspectedCell(in: grid)

        VStack(alignment: .leading, spacing: 8) {
            headerRow
            monthLabelsRow(weeks: grid.weeks)
            calendarGrid(weeks: grid.weeks, inspectedDay: inspectedCell?.day)
            summaryOrInspectorRow(grid: grid, inspected: inspectedCell)
            footerLegendRow(grid: grid)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Text("Daily Heatmap")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if interactive, forcedMetric == nil {
                CapsuleSegments(
                    options: StatsHeatmapMetric.allCases.map { ($0, $0.label) },
                    selection: $storedMetric,
                    height: 20,
                    fontSize: 10.5,
                    segmentWidth: 46
                )
                .fixedSize()
            } else {
                Text(verbatim: activeMetric.label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func monthLabelsRow(weeks: [StatsHeatmapWeek]) -> some View {
        HStack(spacing: 3) {
            Color.clear
                .frame(width: 11, height: 10)
            ForEach(weeks) { week in
                Text(verbatim: week.monthLabel ?? "")
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(height: 10)
        .accessibilityHidden(true)
    }

    private func calendarGrid(weeks: [StatsHeatmapWeek], inspectedDay: String?) -> some View {
        HStack(alignment: .top, spacing: 3) {
            VStack(spacing: 2.5) {
                ForEach(0..<7, id: \.self) { row in
                    Text(verbatim: weekdayLabel(row))
                        .font(.system(size: 8.5))
                        .foregroundStyle(.tertiary)
                        .frame(width: 11, height: 11.5, alignment: .leading)
                }
            }

            HStack(spacing: 2.5) {
                ForEach(weeks) { week in
                    VStack(spacing: 2.5) {
                        ForEach(week.cells) { cell in
                            if let day = cell.day {
                                let isHighlighted = interactive && inspectedDay == day
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(cellColor(level: cell.intensity))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 11.5)
                                    .overlay {
                                        if isHighlighted {
                                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                                .strokeBorder(Color.primary.opacity(0.75), lineWidth: 1)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        guard interactive else { return }
                                        pinnedDay = pinnedDay == day ? nil : day
                                    }
                                    .onHover { hovering in
                                        guard interactive else { return }
                                        if hovering {
                                            hoveredCell = cell
                                        } else if hoveredCell?.day == day {
                                            hoveredCell = nil
                                        }
                                    }
                            } else {
                                Color.clear
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 11.5)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func summaryOrInspectorRow(grid: StatsHeatmapGrid, inspected: StatsHeatmapCell?) -> some View {
        if let cell = inspected, let day = cell.day {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(verbatim: StatsCalendar.compactDateLabel(day, includeYear: false))
                        .font(.system(size: 10.5, weight: .semibold))
                    if cell.hasActivity {
                        Text(verbatim: "·")
                            .foregroundStyle(.tertiary)
                        Text(verbatim: "\(StatsFormat.tokens(cell.tokens)) \(String(localized: "tokens"))")
                            .font(.system(size: 10.5, weight: .medium))
                            .monospacedDigit()
                        if cell.costUsd > 0 {
                            Text(verbatim: "·")
                                .foregroundStyle(.tertiary)
                            Text(verbatim: StatsFormat.usd(cell.costUsd))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    } else {
                        Text(verbatim: "·")
                            .foregroundStyle(.tertiary)
                        Text("No usage")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .lineLimit(1)

                if !cell.providers.isEmpty {
                    let breakdown = cell.providers.prefix(3).map { item -> String in
                        let figure = activeMetric == .tokens
                            ? StatsFormat.tokens(item.tokens)
                            : StatsFormat.usd(item.costUsd)
                        return "\(item.provider.displayName) \(figure)"
                    }.joined(separator: " · ")
                    Text(verbatim: breakdown)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        } else {
            HStack(spacing: 6) {
                Text("\(grid.activeDays)/\(grid.totalDays)d active")
                    .monospacedDigit()
                if grid.activeDays > 0 {
                    Text(verbatim: "·")
                        .foregroundStyle(.tertiary)
                    let avgText = activeMetric == .tokens
                        ? "\(StatsFormat.tokens(grid.averageTokensPerActiveDay))/d"
                        : "\(StatsFormat.usd(grid.averageCostPerActiveDay))/d"
                    Text("Avg \(avgText)")
                        .monospacedDigit()
                }
                if let peak = grid.peakDay {
                    Text(verbatim: "·")
                        .foregroundStyle(.tertiary)
                    let peakText = activeMetric == .tokens
                        ? StatsFormat.tokens(peak.tokens)
                        : StatsFormat.usd(peak.costUsd)
                    Text("Max \(peakText)")
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }

    private func footerLegendRow(grid: StatsHeatmapGrid) -> some View {
        HStack(spacing: 4) {
            Text("Last 16 Weeks")
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
            Text("Less")
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
            ForEach(0...4, id: \.self) { level in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(cellColor(level: level))
                    .frame(width: 9, height: 9)
            }
            Text("More")
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .ignore)
    }

    private func resolveInspectedCell(in grid: StatsHeatmapGrid) -> StatsHeatmapCell? {
        if let hoveredCell { return hoveredCell }
        guard let pinnedDay else { return nil }
        for week in grid.weeks {
            if let match = week.cells.first(where: { $0.day == pinnedDay }) {
                return match
            }
        }
        return nil
    }

    private func weekdayLabel(_ row: Int) -> String {
        switch row {
        case 0: "M"
        case 2: "W"
        case 4: "F"
        default: ""
        }
    }

    private var baseTint: Color {
        switch activeMetric {
        case .tokens: Color(nsColor: .systemGreen)
        case .spend: Theme.severityColor(.normal)
        }
    }

    private func cellColor(level: Int) -> Color {
        switch level {
        case 0: Theme.meterTrack
        case 1: baseTint.opacity(0.28)
        case 2: baseTint.opacity(0.50)
        case 3: baseTint.opacity(0.76)
        default: baseTint
        }
    }
}
