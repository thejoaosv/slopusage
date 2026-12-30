import AppIntents
import SwiftUI
import WidgetKit

enum StatsWidgetRange: String, AppEnum {
    case today, days7, days30, allTime

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Time Range")
    static let caseDisplayRepresentations: [StatsWidgetRange: DisplayRepresentation] = [
        .today: "Today", .days7: "Last 7 Days", .days30: "Last 30 Days", .allTime: "All Time"
    ]

    var range: StatsTimeRange { StatsTimeRange(rawValue: rawValue) ?? .today }
}

enum StatsWidgetMetric: String, AppEnum {
    case tokens, spend

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Show")
    static let caseDisplayRepresentations: [StatsWidgetMetric: DisplayRepresentation] = [.tokens: "Tokens", .spend: "Spend"]
}

struct StatsIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Stats"
    static let description = IntentDescription("Shows your usage across all your computers.")

    @Parameter(title: "Time Range", default: .today) var range: StatsWidgetRange
    @Parameter(title: "Show", default: .tokens) var metric: StatsWidgetMetric
}

struct StatsEntry: TimelineEntry {
    let date: Date
    let stats: WidgetStats
    let range: StatsWidgetRange
    let metric: StatsWidgetMetric
}

struct StatsProviderTimeline: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> StatsEntry { Self.entry(for: StatsIntent(), at: Date()) }
    func snapshot(for intent: StatsIntent, in context: Context) async -> StatsEntry { Self.entry(for: intent, at: Date()) }

    /// The app leaves new numbers and asks for a new timeline. Alone, a widget only has to start the next day.
    func timeline(for intent: StatsIntent, in context: Context) async -> Timeline<StatsEntry> {
        let now = Date()
        let tomorrow = Calendar.current.startOfDay(for: now.addingTimeInterval(24 * 60 * 60))
        return Timeline(entries: [Self.entry(for: intent, at: now), Self.entry(for: intent, at: tomorrow)], policy: .atEnd)
    }

    private static func entry(for intent: StatsIntent, at date: Date) -> StatsEntry {
        StatsEntry(date: date, stats: WidgetStats.load() ?? WidgetStats(daily: []), range: intent.range, metric: intent.metric)
    }
}

struct StatsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "stats", intent: StatsIntent.self, provider: StatsProviderTimeline()) { entry in
            StatsWidgetView(entry: entry)
                .containerBackground(for: .widget) { Theme.appBackground }
                .widgetURL(URL(string: "slopusage://stats"))
        }
        .configurationDisplayName("Stats")
        .description("Your tokens, spend and streak across all your computers.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct StatsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StatsEntry

    var body: some View {
        switch family {
        case .systemMedium:
            HStack(spacing: 14) {
                summary.frame(width: 116)
                heatmap(weeks: 13)
            }
        case .systemLarge:
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    summary
                    otherRanges
                }
                heatmap(weeks: 16)
            }
        default: summary
        }
    }

    private var summary: some View {
        let total = entry.stats.total(entry.range.range, at: entry.date)
        let streak = entry.stats.streak(at: entry.date)
        let (tokens, spend) = (StatsFormat.tokens(total.tokens), StatsFormat.usd(total.costUsd))
        return VStack(alignment: .leading, spacing: 2) {
            Text(entry.range.range.label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(verbatim: entry.metric == .tokens ? tokens : spend)
                .font(.system(size: 28, weight: .semibold))
                .tracking(-0.6)
                .minimumScaleFactor(0.6)
            Group {
                if entry.metric == .tokens { Text("\(spend) API value") } else { Text("\(tokens) tokens") }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Label {
                Text("\(streak.current) day streak")
            } icon: {
                Image(systemName: "flame.fill")
                    .foregroundStyle(streak.current == 0 ? Color.secondary : Color.orange)
            }
            .font(.system(size: 12, weight: .medium))
        }
        .monospacedDigit()
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var otherRanges: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(StatsWidgetRange.allCases.filter { $0 != entry.range }, id: \.self) { range in
                let total = entry.stats.total(range.range, at: entry.date)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(range.range.label)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(verbatim: entry.metric == .tokens ? StatsFormat.tokens(total.tokens) : StatsFormat.usd(total.costUsd))
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
        }
        .lineLimit(1)
        .fixedSize()
    }

    /// As many weeks as fit, a column each, drawn as in the Stats tab.
    private func heatmap(weeks: Int) -> some View {
        let grid = StatsHeatmapGrid.build(
            daily: entry.stats.daily, metric: entry.metric == .tokens ? .tokens : .spend, weeksCount: weeks, referenceDate: entry.date
        )
        return HStack(spacing: 2.5) {
            ForEach(grid.weeks) { week in
                VStack(spacing: 2.5) {
                    ForEach(week.cells) { cell in
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(cell.day == nil ? .clear : StatsHeatmapCard.color(level: cell.intensity, metric: grid.metric))
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

@main
struct SlopUsageWidgets: WidgetBundle {
    var body: some Widget {
        LimitsWidget()
        StatsWidget()
    }
}
