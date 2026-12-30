import SwiftUI

/// Interactive 16-week daily activity heatmap supporting daily tokens and daily API spend,
/// month labels, hover/tap day inspection with provider breakdown, daily averages, and legend.
struct StatsHeatmapCard: View {
    let daily: [StatsDailyPoint]
    let referenceDate: Date
    let interactive: Bool
    var forcedMetric: StatsHeatmapMetric?

    @AppStorage(StatsHeatmapMetric.defaultsKey) private var storedMetric = StatsHeatmapMetric.tokens
    @State private var hoveredDay: String?
    @State private var gridWidth: CGFloat = 0
    @State private var pinnedDay: String?
    @State private var cachedGrid: CachedGrid?

    private struct CachedGrid {
        let daily: [StatsDailyPoint]
        let metric: StatsHeatmapMetric
        let referenceDay: String
        let grid: StatsHeatmapGrid
        let cellsByDay: [String: StatsHeatmapCell]
    }

    private var activeMetric: StatsHeatmapMetric {
        forcedMetric ?? storedMetric
    }

    private var referenceDay: String {
        StatsCalendar.dayString(from: referenceDate)
    }

    private var currentGrid: (grid: StatsHeatmapGrid, cellsByDay: [String: StatsHeatmapCell]) {
        if let cached = cachedGrid,
           cached.metric == activeMetric,
           cached.referenceDay == referenceDay,
           cached.daily == daily {
            return (cached.grid, cached.cellsByDay)
        }
        let built = StatsHeatmapGrid.build(daily: daily, metric: activeMetric, referenceDate: referenceDate)
        var index: [String: StatsHeatmapCell] = [:]
        index.reserveCapacity(112)
        for week in built.weeks {
            for cell in week.cells {
                if let day = cell.day { index[day] = cell }
            }
        }
        return (built, index)
    }

    private func refreshCachedGrid() {
        let refDay = referenceDay
        if let cached = cachedGrid,
           cached.metric == activeMetric,
           cached.referenceDay == refDay,
           cached.daily == daily {
            return
        }
        let built = StatsHeatmapGrid.build(daily: daily, metric: activeMetric, referenceDate: referenceDate)
        var index: [String: StatsHeatmapCell] = [:]
        index.reserveCapacity(112)
        for week in built.weeks {
            for cell in week.cells {
                if let day = cell.day { index[day] = cell }
            }
        }
        cachedGrid = CachedGrid(daily: daily, metric: activeMetric, referenceDay: refDay, grid: built, cellsByDay: index)
    }

    var body: some View {
        let (grid, cellsByDay) = currentGrid
        let inspectedCell = (hoveredDay ?? pinnedDay).flatMap { cellsByDay[$0] }

        VStack(alignment: .leading, spacing: 8) {
            headerRow
            monthLabelsRow(weeks: grid.weeks)
            calendarGrid(weeks: grid.weeks, inspectedDay: inspectedCell?.day)
            StatsHeatmapDetail(grid: grid, inspected: inspectedCell)
            footerLegendRow(grid: grid)
        }
        .padding(PanelMetrics.margin)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
        .onAppear { refreshCachedGrid() }
        .onChange(of: daily) { refreshCachedGrid() }
        .onChange(of: activeMetric) { refreshCachedGrid() }
        .onChange(of: referenceDay) { refreshCachedGrid() }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Text("Daily Heatmap")
                .font(.panel(size: 11, weight: .semibold))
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
                    .font(.panel(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func monthLabelsRow(weeks: [StatsHeatmapWeek]) -> some View {
        HStack(spacing: 3) {
            Color.clear
                .frame(width: PanelMetrics.scaled(11), height: PanelMetrics.scaled(10))
            ForEach(weeks) { week in
                Text(verbatim: week.monthLabel ?? "")
                    .font(.panel(size: 8.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(height: PanelMetrics.scaled(10))
        .accessibilityHidden(true)
    }

    private func calendarGrid(weeks: [StatsHeatmapWeek], inspectedDay: String?) -> some View {
        HStack(alignment: .top, spacing: 3) {
            VStack(spacing: Self.cellSpacing) {
                ForEach(0..<7, id: \.self) { row in
                    Text(verbatim: weekdayLabel(row))
                        .font(.panel(size: 8.5))
                        .foregroundStyle(.tertiary)
                        .frame(width: PanelMetrics.scaled(11), height: Self.cellHeight, alignment: .leading)
                }
            }

            HStack(spacing: Self.cellSpacing) {
                ForEach(weeks) { week in
                    VStack(spacing: Self.cellSpacing) {
                        ForEach(week.cells) { cell in
                            if let day = cell.day {
                                let isHighlighted = interactive && inspectedDay == day
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(cellColor(level: cell.intensity))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: Self.cellHeight)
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
                            } else {
                                Color.clear
                                    .frame(maxWidth: .infinity)
                                    .frame(height: Self.cellHeight)
                            }
                        }
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
            // One hover area for the whole grid, so crossing the gap between two days keeps a day shown.
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard interactive else { return }
                switch phase {
                case .active(let point): hoveredDay = Self.day(at: point, width: gridWidth, weeks: weeks)
                case .ended: hoveredDay = nil
                }
            }
        }
    }

    private static var cellHeight: CGFloat { PanelMetrics.scaled(11.5) }
    private static let cellSpacing: CGFloat = 2.5

    /// The day whose cell is at `point` in the grid, or nearest to it when `point` is in a gap.
    static func day(at point: CGPoint, width: CGFloat, weeks: [StatsHeatmapWeek]) -> String? {
        guard width > 0, !weeks.isEmpty else { return nil }
        let column = Int((point.x + cellSpacing / 2) / ((width + cellSpacing) / CGFloat(weeks.count)))
        let row = Int((point.y + cellSpacing / 2) / (cellHeight + cellSpacing))
        guard weeks.indices.contains(column), weeks[column].cells.indices.contains(row) else { return nil }
        return weeks[column].cells[row].day
    }

    private func footerLegendRow(grid: StatsHeatmapGrid) -> some View {
        HStack(spacing: 4) {
            Text("Last 16 Weeks")
                .font(.panel(size: 9.5))
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
            Text("Less")
                .font(.panel(size: 9.5))
                .foregroundStyle(.tertiary)
            ForEach(0...4, id: \.self) { level in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(cellColor(level: level))
                    .frame(width: PanelMetrics.scaled(9), height: PanelMetrics.scaled(9))
            }
            Text("More")
                .font(.panel(size: 9.5))
                .foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .ignore)
    }

    private func weekdayLabel(_ row: Int) -> String {
        switch row {
        case 0: "M"
        case 2: "W"
        case 4: "F"
        default: ""
        }
    }

    private func cellColor(level: Int) -> Color { Self.color(level: level, metric: activeMetric) }

    static func color(level: Int, metric: StatsHeatmapMetric) -> Color {
        let baseTint = switch metric {
        case .tokens: Color(nsColor: .systemGreen)
        case .spend: Theme.severityColor(.normal)
        }
        return switch level {
        case 0: Theme.meterTrack
        case 1: baseTint.opacity(0.28)
        case 2: baseTint.opacity(0.50)
        case 3: baseTint.opacity(0.76)
        default: baseTint
        }
    }
}

/// The two lines under the heatmap: the 16-week summary, or the inspected day. Both lines keep a fixed
/// height whatever they show, so hovering across days never moves the cards below.
struct StatsHeatmapDetail: View {
    let grid: StatsHeatmapGrid
    let inspected: StatsHeatmapCell?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(headline)
                .font(.panel(size: 10.5))
                .smoothTextChange(headline)
                .frame(height: PanelMetrics.scaled(13))
            Text(verbatim: detail)
                .font(.panel(size: 9.5))
                .foregroundStyle(.secondary)
                .truncationMode(.tail)
                .smoothTextChange(detail)
                .frame(height: PanelMetrics.scaled(12))
        }
        .monospacedDigit()
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One text for every state, so its characters roll from one day to the next.
    private var headline: AttributedString {
        func part(_ text: String, weight: Font.Weight = .regular, color: Color = .primary) -> AttributedString {
            var part = AttributedString(text)
            part.font = .panel(size: 10.5, weight: weight)
            part.foregroundColor = color
            return part
        }
        guard let inspected, let day = inspected.day else {
            return part(String(localized: "\(grid.activeDays)/\(grid.totalDays)d active"), weight: .semibold)
        }
        let separator = part(" · ", color: Color(nsColor: .tertiaryLabelColor))
        var line = part(StatsCalendar.compactDateLabel(day, includeYear: false), weight: .semibold)
        guard inspected.hasActivity else { return line }
        line += separator + part("\(StatsFormat.tokens(inspected.tokens)) \(String(localized: "tokens"))", weight: .medium)
        if inspected.costUsd > 0 {
            line += separator + part(StatsFormat.usd(inspected.costUsd), color: .secondary)
        }
        return line
    }

    private var detail: String {
        if let inspected {
            guard inspected.hasActivity else { return String(localized: "No usage") }
            return inspected.providers.prefix(3)
                .map { "\($0.provider.displayName) \(figure(tokens: $0.tokens, costUsd: $0.costUsd))" }
                .joined(separator: " · ")
        }
        var parts: [String] = []
        if grid.activeDays > 0 {
            let average = figure(tokens: grid.averageTokensPerActiveDay, costUsd: grid.averageCostPerActiveDay) + "/d"
            parts.append(String(localized: "Avg \(average)"))
        }
        if let peak = grid.peakDay {
            parts.append(String(localized: "Max \(figure(tokens: peak.tokens, costUsd: peak.costUsd))"))
        }
        return parts.joined(separator: " · ")
    }

    private func figure(tokens: Int, costUsd: Double) -> String {
        grid.metric == .tokens ? StatsFormat.tokens(tokens) : StatsFormat.usd(costUsd)
    }
}
