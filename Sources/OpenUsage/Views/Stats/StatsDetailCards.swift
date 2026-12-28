import SwiftUI

/// 12-week GitHub-style activity heatmap showing daily intensity across all tracked providers.
struct StatsActivityHeatmapCard: View {
    let daily: [StatsDailyPoint]
    let focus: StatsMetricFocus
    let referenceDate: Date
    let interactive: Bool

    @State private var hoveredDay: StatsDailyPoint?
    @State private var hoveredEmptyDay: String?

    private static let weeksCount = 12

    private var dailyByDay: [String: StatsDailyPoint] {
        Dictionary(daily.map { ($0.day, $0) }, uniquingKeysWith: { _, latest in latest })
    }

    private var gridColumns: [[String?]] {
        let today = StatsCalendar.dayString(from: referenceDate)
        let todayWeekday = StatsCalendar.mondayBasedWeekday(for: today) ?? 6
        let totalCells = Self.weeksCount * 7
        // Align the rightmost column's rows so Monday is row 0 and Sunday is row 6.
        let trailingBlank = 6 - todayWeekday
        let activeSlots = totalCells - trailingBlank

        var flatDays: [String?] = []
        flatDays.reserveCapacity(totalCells)
        for index in 0..<activeSlots {
            let offset = -(activeSlots - 1 - index)
            flatDays.append(StatsCalendar.addDays(offset, to: today))
        }
        for _ in 0..<trailingBlank { flatDays.append(nil) }

        var cols: [[String?]] = []
        for week in 0..<Self.weeksCount {
            let start = week * 7
            cols.append(Array(flatDays[start..<(start + 7)]))
        }
        return cols
    }

    private func metricValue(for point: StatsDailyPoint) -> Double {
        switch focus {
        case .spend: point.costUsd > 0 ? point.costUsd : Double(point.tokens) / 1_000_000.0
        case .tokens: Double(point.tokens)
        }
    }

    var body: some View {
        let lookup = dailyByDay
        let cols = gridColumns
        let visibleValues = cols.flatMap { $0 }.compactMap { $0.flatMap { lookup[$0] } }.map(metricValue)
        let maxValue = max(visibleValues.max() ?? 0, 0.0001)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Activity")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(verbatim: subtitleText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }

            HStack(alignment: .top, spacing: 4) {
                VStack(spacing: 3) {
                    ForEach(0..<7, id: \.self) { row in
                        Text(verbatim: weekdayLabel(row))
                            .font(.system(size: 8.5))
                            .foregroundStyle(.tertiary)
                            .frame(width: 10, height: 11, alignment: .leading)
                    }
                }

                HStack(spacing: 3) {
                    ForEach(0..<cols.count, id: \.self) { colIndex in
                        VStack(spacing: 3) {
                            ForEach(0..<7, id: \.self) { rowIndex in
                                if let day = cols[colIndex][rowIndex] {
                                    let point = lookup[day]
                                    let level = intensityLevel(point: point, maxValue: maxValue)
                                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                        .fill(cellColor(level: level))
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 11)
                                        .overlay {
                                            if interactive && (hoveredDay?.day == day || hoveredEmptyDay == day) {
                                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                                    .strokeBorder(Color.primary.opacity(0.6), lineWidth: 1)
                                            }
                                        }
                                        .onHover { hovering in
                                            guard interactive else { return }
                                            if hovering {
                                                hoveredDay = point
                                                hoveredEmptyDay = point == nil ? day : nil
                                            } else if hoveredDay?.day == day || hoveredEmptyDay == day {
                                                hoveredDay = nil
                                                hoveredEmptyDay = nil
                                            }
                                        }
                                } else {
                                    Color.clear
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 11)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private var subtitleText: String {
        if let hoveredDay {
            let date = StatsCalendar.compactDateLabel(hoveredDay.day)
            return "\(date) · \(StatsFormat.usd(hoveredDay.costUsd)) · \(StatsFormat.tokens(hoveredDay.tokens))"
        }
        if let hoveredEmptyDay {
            return "\(StatsCalendar.compactDateLabel(hoveredEmptyDay)) · \(String(localized: "No usage"))"
        }
        return String(localized: "Last 12 Weeks")
    }

    private func weekdayLabel(_ row: Int) -> String {
        switch row {
        case 0: "M"
        case 2: "W"
        case 4: "F"
        default: ""
        }
    }

    private func intensityLevel(point: StatsDailyPoint?, maxValue: Double) -> Int {
        guard let point else { return 0 }
        let value = metricValue(for: point)
        guard value > 0 else { return 0 }
        let ratio = value / maxValue
        if ratio >= 0.75 { return 4 }
        if ratio >= 0.45 { return 3 }
        if ratio >= 0.18 { return 2 }
        return 1
    }

    private func cellColor(level: Int) -> Color {
        switch level {
        case 0: Theme.meterTrack
        case 1: Theme.severityColor(.normal).opacity(0.28)
        case 2: Theme.severityColor(.normal).opacity(0.50)
        case 3: Theme.severityColor(.normal).opacity(0.76)
        default: Theme.severityColor(.normal)
        }
    }
}

/// Top Providers card highlighting the most used provider and proportional share bar.
struct StatsProvidersCard: View {
    let providers: [StatsProviderSummary]
    let focus: StatsMetricFocus
    var onPickFocus: ((StatsMetricFocus) -> Void)?

    private static let shades: [Double] = [1.0, 0.72, 0.50, 0.34, 0.22, 0.14]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Top Providers")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let onPickFocus {
                    CapsuleSegments(
                        options: StatsMetricFocus.allCases.map { ($0, $0.label) },
                        selection: Binding(get: { focus }, set: { onPickFocus($0) }),
                        height: 20,
                        fontSize: 10.5,
                        segmentWidth: 46
                    )
                    .fixedSize()
                }
            }

            if providers.count > 1 {
                shareBar
            }

            VStack(spacing: 5) {
                ForEach(Array(providers.prefix(6).enumerated()), id: \.element.id) { index, item in
                    HStack(spacing: 7) {
                        StatsProviderMark(provider: item.provider, side: 14)
                        Text(verbatim: item.provider.displayName)
                            .font(.system(size: 12, weight: index == 0 ? .semibold : .regular))
                            .lineLimit(1)
                        if index == 0 {
                            Text("Top")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Theme.severityColor(.normal))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Theme.severityColor(.normal).opacity(0.14), in: Capsule())
                        }
                        Spacer(minLength: 4)
                        Text(verbatim: primaryValue(for: item))
                            .font(.system(size: 12, weight: index == 0 ? .semibold : .regular))
                            .monospacedDigit()
                            .lineLimit(1)
                        Text(verbatim: StatsFormat.percent(share(for: item)))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(width: 32, alignment: .trailing)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private var shareBar: some View {
        GeometryReader { proxy in
            let shown = Array(providers.prefix(6))
            let gap = CGFloat(max(0, shown.count - 1))
            let room = max(0, proxy.size.width - gap)
            let totalShare = max(0.0001, shown.reduce(0.0) { $0 + share(for: $1) })
            HStack(spacing: 1) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                    let weight = share(for: item) / totalShare
                    Theme.severityColor(.normal)
                        .opacity(Self.shades[min(index, Self.shades.count - 1)])
                        .frame(width: max(2, room * weight))
                }
            }
        }
        .frame(height: 5)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }

    private func share(for item: StatsProviderSummary) -> Double {
        focus == .spend ? item.costShare : item.tokenShare
    }

    private func primaryValue(for item: StatsProviderSummary) -> String {
        focus == .spend ? StatsFormat.usd(item.costUsd) : StatsFormat.tokens(item.tokens.total)
    }
}

/// Top Models card highlighting the most used model and ranked list (top 6 + Other).
struct StatsModelsCard: View {
    let models: [StatsModelSummary]
    let focus: StatsMetricFocus
    var onPickFocus: ((StatsMetricFocus) -> Void)?

    private static let maxRows = 6

    var body: some View {
        let shown = Array(models.prefix(Self.maxRows))
        let rest = Array(models.dropFirst(Self.maxRows))
        let topValue = max(shown.first.map(rawValue) ?? 0, 0.0001)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Top Models")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let top = shown.first {
                    Text(verbatim: StatsFormat.shortModelName(top.model))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.severityColor(.normal))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            VStack(spacing: 6) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            StatsProviderMark(provider: item.provider, side: 12)
                            Text(verbatim: StatsFormat.shortModelName(item.model))
                                .font(.system(size: 11.5, weight: index == 0 ? .semibold : .regular))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 4)
                            Text(verbatim: formattedValue(for: item))
                                .font(.system(size: 11.5, weight: index == 0 ? .semibold : .regular))
                                .monospacedDigit()
                                .lineLimit(1)
                            Text(verbatim: StatsFormat.percent(share(for: item)))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .frame(width: 30, alignment: .trailing)
                        }
                        GeometryReader { proxy in
                            let ratio = min(1, max(0.02, rawValue(for: item) / topValue))
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.meterTrack)
                                Capsule()
                                    .fill(Theme.severityColor(.normal).opacity(index == 0 ? 0.9 : 0.45))
                                    .frame(width: max(3, proxy.size.width * ratio))
                            }
                        }
                        .frame(height: 3.5)
                        .accessibilityHidden(true)
                    }
                }

                if !rest.isEmpty {
                    let otherCost = rest.reduce(0.0) { $0 + $1.costUsd }
                    let otherTokens = rest.reduce(0) { $0 + $1.tokens.total }
                    let otherShare = rest.reduce(0.0) { $0 + share(for: $1) }
                    HStack(spacing: 6) {
                        Text("Other (\(rest.count))")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Text(verbatim: focus == .spend ? StatsFormat.usd(otherCost) : StatsFormat.tokens(otherTokens))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text(verbatim: StatsFormat.percent(otherShare))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(width: 30, alignment: .trailing)
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private func rawValue(for item: StatsModelSummary) -> Double {
        focus == .spend ? item.costUsd : Double(item.tokens.total)
    }

    private func share(for item: StatsModelSummary) -> Double {
        focus == .spend ? item.costShare : item.tokenShare
    }

    private func formattedValue(for item: StatsModelSummary) -> String {
        if focus == .spend {
            return item.isCostUnknown ? "—" : StatsFormat.usd(item.costUsd)
        }
        return StatsFormat.tokens(item.tokens.total)
    }
}

/// Compact footer showing which local & API sources fed the Stats tab plus a quick rescan button.
struct StatsSourcesFooter: View {
    let sources: [StatsSourceReport]
    let isScanning: Bool
    var onRescan: (() -> Void)?

    var body: some View {
        let names = Array(NSOrderedSet(array: sources.map(\.provider.displayName))) as? [String] ?? []
        HStack(spacing: 6) {
            Text(verbatim: names.joined(separator: " · "))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if let onRescan {
                Button {
                    onRescan()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(isScanning)
                .accessibilityLabel("Rescan Usage Stats")
            }
        }
        .padding(.horizontal, 4)
    }
}

/// Safely renders either a bundled provider SVG icon or an SF Symbol fallback (e.g. for Pi).
struct StatsProviderMark: View {
    let provider: StatsProvider
    let side: CGFloat

    var body: some View {
        if let iconID = provider.bundledIconID {
            ProviderIcon(id: iconID, side: side, inset: 0.04)
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "terminal")
                .font(.system(size: side * 0.78, weight: .semibold))
                .foregroundStyle(Theme.iconGray)
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        }
    }
}

/// Concise numeric & model-name formatters tailored for dense macOS menu-bar stats cards.
enum StatsFormat {
    private static let usLocale = Locale(identifier: "en_US")

    static func usd(_ amount: Double) -> String {
        guard amount.isFinite else { return "$0" }
        let absVal = abs(amount)
        if absVal >= 10_000 {
            return "$" + amount.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(usLocale))
        }
        if absVal >= 100 {
            return amount.formatted(.currency(code: "USD").precision(.fractionLength(0)).locale(usLocale))
        }
        if absVal == 0 {
            return "$0"
        }
        return amount.formatted(.currency(code: "USD").precision(.fractionLength(2)).locale(usLocale))
    }

    static func tokens(_ count: Int) -> String {
        let value = Double(max(0, count))
        if value >= 1_000_000_000 {
            return String(format: "%.2fB", value / 1_000_000_000)
        }
        if value >= 1_000_000 {
            return String(format: value >= 100_000_000 ? "%.0fM" : "%.1fM", value / 1_000_000)
        }
        if value >= 1_000 {
            return String(format: value >= 100_000 ? "%.0fK" : "%.1fK", value / 1_000)
        }
        return "\(max(0, count))"
    }

    static func percent(_ fraction: Double) -> String {
        guard fraction.isFinite, fraction > 0 else { return "0%" }
        let pct = fraction * 100.0
        if pct < 1 { return "<1%" }
        return "\(Int(pct.rounded()))%"
    }

    /// Trims noisy vendor prefixes and snapshot date suffixes for readable model rows.
    static func shortModelName(_ raw: String) -> String {
        let bare = raw.split(separator: "/").last.map(String.init) ?? raw
        return bare.replacingOccurrences(
            of: #"-20\d{6}$"#,
            with: "",
            options: .regularExpression
        )
    }
}
