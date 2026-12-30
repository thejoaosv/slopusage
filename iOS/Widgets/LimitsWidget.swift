import AppIntents
import SwiftUI
import WidgetKit

struct AccountEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Account")
    static let defaultQuery = AccountQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct AccountQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [AccountEntity] {
        await Self.all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [AccountEntity] { await Self.all() }

    @MainActor
    private static func all() async -> [AccountEntity] {
        await WidgetLimits.load(asksMac: false).layout.orderedProviders().map { AccountEntity(id: $0.id, name: $0.fullName) }
    }
}

struct LimitsIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Limits"
    static let description = IntentDescription("Shows what is left of your limits.")

    /// Every account while it is empty.
    @Parameter(title: "Account") var account: AccountEntity?
}

struct LimitsEntry: TimelineEntry {
    let date: Date
    let limits: [WidgetLimit]
    var isMacAway = false
    var isSingleAccount = false
}

struct LimitsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> LimitsEntry { LimitsEntry(date: Date(), limits: Self.sample) }

    func snapshot(for intent: LimitsIntent, in context: Context) async -> LimitsEntry {
        let entry = await Self.entries(for: intent, asksMac: false)[0]
        return context.isPreview && entry.limits.isEmpty ? LimitsEntry(date: entry.date, limits: Self.sample) : entry
    }

    func timeline(for intent: LimitsIntent, in context: Context) async -> Timeline<LimitsEntry> {
        Timeline(entries: await Self.entries(for: intent, asksMac: true), policy: .after(Date(timeIntervalSinceNow: 30 * 60)))
    }

    /// One reading, drawn again every ten minutes so its countdowns and pace stay true.
    @MainActor
    private static func entries(for intent: LimitsIntent, asksMac: Bool) async -> [LimitsEntry] {
        let read = await WidgetLimits.load(asksMac: asksMac)
        let now = Date()
        return (0..<6).map { step in
            let date = now.addingTimeInterval(Double(step) * 10 * 60)
            return LimitsEntry(
                date: date,
                limits: read.limits(of: intent.account?.id, at: date),
                isMacAway: read.isMacAway,
                isSingleAccount: intent.account != nil
            )
        }
    }

    private static let sample: [WidgetLimit] = [
        (ProviderKind.claude, "Session", 58.0), (.codex, "Weekly", 24), (.claude, "Weekly", 71), (.cursor, "Total", 40)
    ].map { kind, title, used in
        WidgetLimit(
            id: kind.rawValue + title, provider: Provider(id: kind.rawValue, kind: kind),
            data: WidgetData(title: title, kind: .percent, used: used, limit: 100, resetsAt: Date(timeIntervalSinceNow: 7_500)), severity: .normal
        )
    }
}

struct LimitsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "limits", intent: LimitsIntent.self, provider: LimitsProvider()) { entry in
            LimitsWidgetView(entry: entry)
                .containerBackground(for: .widget) { Theme.appBackground }
        }
        .configurationDisplayName("Limits")
        .description("What is left of your limits, and when they reset.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct LimitsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: LimitsEntry

    var body: some View {
        if let first = entry.limits.first {
            switch family {
            case .systemSmall: small(first)
            case .systemMedium: list(3)
            case .systemLarge: list(7)
            case .accessoryCircular: circular(first)
            case .accessoryRectangular: rectangular(first)
            default: Text(verbatim: "\(first.provider.displayName) \(first.data.amountText)")
            }
        } else {
            empty
        }
    }

    @ViewBuilder
    private var empty: some View {
        switch family {
        case .accessoryCircular: Image(systemName: "gauge.with.dots.needle.0percent").font(.title2)
        case .accessoryInline, .accessoryRectangular: Text("No Limits Yet")
        default:
            VStack(spacing: 4) {
                Text("No Limits Yet").font(.system(size: 13, weight: .semibold))
                Text("Open SlopUsage to connect your Mac or add an account.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
        }
    }

    private func small(_ limit: WidgetLimit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                gauge(limit, side: 58)
                Spacer(minLength: 0)
                staleMark(on: [limit])
            }
            Spacer(minLength: 6)
            Text(limit.data.amountText)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(limit.severity == .normal ? AnyShapeStyle(.primary) : AnyShapeStyle(Theme.severityColor(limit.severity)))
                .monospacedDigit()
                .minimumScaleFactor(0.7)
            Text(verbatim: "\(limit.provider.displayName) \(limit.data.title)")
                .font(.system(size: 12, weight: .medium))
                .minimumScaleFactor(0.8)
            Text(limit.data.compactResetText(now: entry.date) ?? limit.provider.accountName)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func list(_ count: Int) -> some View {
        VStack(spacing: 0) {
            ForEach(entry.limits.prefix(count)) { limit in
                HStack(spacing: 10) {
                    gauge(limit, side: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(limit.data.title)
                            .font(.system(size: 13, weight: .medium))
                        Text(entry.isSingleAccount ? limit.provider.accountName : limit.provider.fullName)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(limit.data.amountText)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(limit.severity == .normal ? AnyShapeStyle(.primary) : AnyShapeStyle(Theme.severityColor(limit.severity)))
                        Text(limit.data.compactResetText(now: entry.date) ?? "")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .monospacedDigit()
                    .fixedSize()
                }
                .lineLimit(1)
                .frame(maxHeight: 46)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottomTrailing) { staleMark(on: entry.limits.prefix(count)) }
    }

    private func gauge(_ limit: WidgetLimit, side: CGFloat) -> some View {
        PriorityGauge(
            fraction: limit.data.fraction, severity: limit.severity, icon: limit.provider.icon, paceMark: limit.data.paceMark(now: entry.date), side: side
        )
    }

    /// The Mac or main machine didn't answer, so these are the limits it gave last.
    @ViewBuilder
    private func staleMark(on limits: some Sequence<WidgetLimit>) -> some View {
        if entry.isMacAway, limits.contains(where: { $0.provider.isFromMac || $0.provider.isRemoteAntigravity }) {
            Image(systemName: "clock")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.tertiary)
                .accessibilityLabel("Your Mac can’t be reached")
        }
    }

    private func circular(_ limit: WidgetLimit) -> some View {
        Gauge(value: min(max(limit.data.fraction, 0), 1)) {
            ProviderIcon(id: limit.provider.icon, side: 14, inset: 0.04)
        } currentValueLabel: {
            Text(limit.data.amountText.prefix { $0.isNumber || $0 == "%" || $0 == "$" })
        }
        .gaugeStyle(.accessoryCircular)
        .accessibilityLabel("\(limit.provider.displayName) \(limit.data.title)")
        .accessibilityValue(limit.data.amountText)
    }

    private func rectangular(_ limit: WidgetLimit) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                ProviderIcon(id: limit.provider.icon, side: 13, inset: 0.04)
                Text(limit.data.title).font(.headline)
                Spacer(minLength: 0)
                Text(limit.data.amountText).monospacedDigit()
            }
            Gauge(value: min(max(limit.data.fraction, 0), 1)) { EmptyView() }
                .gaugeStyle(.accessoryLinearCapacity)
            Text(limit.data.compactResetText(now: entry.date) ?? limit.provider.accountName)
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}
