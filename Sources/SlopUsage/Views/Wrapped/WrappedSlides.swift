import SwiftUI

/// One slide: a sentence, and a chart that shows it.
struct WrappedSlideView: View {
    let slide: WrappedSlide
    let report: WrappedReport

    @Environment(\.wrappedCanvas) private var canvas
    @Environment(\.reduceAnimations) private var reduceAnimations
    /// Turned on as the slide appears, which plays its animations.
    @State private var isShown = false

    private var look: WrappedLook { slide.look }
    private var stats: StatsSnapshot { report.stats }

    var body: some View {
        content
            .foregroundStyle(look.ink)
            .frame(width: canvas.size.width, height: canvas.size.height)
            .background(look.background)
            // Without it, each part would chase the moving slide with its own animation.
            .geometryGroup()
            .onAppear { isShown = true }
    }

    @ViewBuilder
    private var content: some View {
        switch slide {
        case .cover:
            cover
        case .tokens:
            page(detail: stats.totalSessions > 1
                ? Text("In \(stats.totalSessions) chats on \(stats.streak.activeDays) days.")
                : Text("On \(stats.streak.activeDays) days.")) {
                CountUp(value: isShown ? Double(stats.tokens.total) : 0) { value in
                    Text("You used \(accent(WrappedFormat.big(Int(value)))) tokens.")
                }
                .animation(reduceAnimations ? nil : .easeOut(duration: 1.6), value: isShown)
            } chart: {
                TokenBars(report: report, look: look, isShown: isShown)
            }
        case .providers:
            page(detail: providersDetail) { providersHeadline } chart: {
                VStack(alignment: .leading, spacing: 14) {
                    ProviderLegend(report: report, limit: canvas.isPortrait ? 4 : 5)
                    ProviderBars(report: report, isShown: isShown, showsShares: true)
                }
            }
        case .models:
            if let model = report.mainModel {
                page(detail: Text("The days each model did the most work.")) {
                    Text("\(accent(model.name)) was your main model for \(model.days.count) days.")
                } chart: {
                    ModelStrips(report: report, look: look, isShown: isShown)
                }
            }
        case .spend:
            page(detail: stats.cacheSavingsUsd >= 1 ? Text("Caching saved you \(StatsFormat.usd(stats.cacheSavingsUsd)) more.") : nil) {
                CountUp(value: isShown ? stats.totalCostUsd : 0) { value in
                    // Some models have no public price.
                    stats.unpricedTokens > 0
                        ? Text("At API prices, that’s at least \(accent(StatsFormat.usd(value))).")
                        : Text("At API prices, that’s \(accent(StatsFormat.usd(value))).")
                }
                .animation(reduceAnimations ? nil : .easeOut(duration: 1.6), value: isShown)
            } chart: {
                RankedBars(rows: costRows, look: look, isShown: isShown)
            }
        case .machines:
            if let top = report.machines.first {
                page(detail: Text("You worked on \(report.machines.count) machines.")) {
                    Text("\(accent(top.name)) did \(StatsFormat.percent(top.share)) of the work.")
                } chart: {
                    RankedBars(rows: report.machines.prefix(6).map {
                        RankedBars.Row(name: $0.name, value: $0.share, label: StatsFormat.percent($0.share), provider: nil)
                    }, look: look, isShown: isShown)
                }
            }
        case .hours:
            hours
        case .streak:
            page(detail: WrappedFormat.range(stats.streak.longestStartDay, stats.streak.longestEndDay).map { Text("Your longest streak, \($0).") }) {
                Text("You didn’t stop for \(accent(String(localized: "\(stats.streak.longest) days"))).")
            } chart: {
                YearGrid(report: report, look: look, isShown: isShown)
            }
        case .peak:
            if let peak = stats.peakTokenDay {
                page(detail: Text("\(StatsFormat.tokens(peak.tokens)) tokens, \(StatsFormat.percent(WrappedReport.peakShare(stats))) of your year.")) {
                    Text("\(accent(WrappedFormat.day(peak.day))) was your biggest day.")
                } chart: {
                    DayBars(report: report, peak: peak, look: look, isShown: isShown)
                }
            }
        case .title:
            title
        case .card:
            WrappedFinale(report: report)
        }
    }

    // MARK: Slides without a chart below

    private var cover: some View {
        ZStack(alignment: .topLeading) {
            // Tight tracking on the last digit would cut its edge off.
            (Text(verbatim: "\(report.year / 10)").tracking(canvas.isPortrait ? -13 : -26) + Text(verbatim: "\(report.year % 10)"))
                .font(.system(size: canvas.isPortrait ? 192 : 400, weight: .heavy))
                .foregroundStyle(look.ink)
                .fixedSize()
                .offset(x: canvas.isPortrait ? 14 : 26, y: isShown ? canvas.size.height - (canvas.isPortrait ? 440 : 490) : canvas.size.height)
                .animation(reduceAnimations ? nil : .spring(response: 0.9, dampingFraction: 0.82), value: isShown)
            HStack(alignment: .top) {
                headline(Text("Your year in AI."))
                Spacer()
                Image(nsImage: ProviderMarks.image(for: "slopusage", side: 64, inset: 0))
                    .renderingMode(.template)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, margin)
            .padding(.top, top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var hours: some View {
        sideBySide(spacing: 20) {
            VStack(alignment: .leading, spacing: 12) {
                headline(Text("You’re busiest at \(accent(WrappedFormat.hour(report.busiestHour ?? 0)))."))
                if let quiet = report.quietHours {
                    detail(Text("Hardly anything happens from \(WrappedFormat.hour(quiet.start)) to \(WrappedFormat.hour(quiet.end))."))
                }
            }
            .frame(width: canvas.isPortrait ? nil : 420, alignment: .leading)
            HourDial(hours: report.hours, look: look, isShown: isShown)
                .frame(maxWidth: .infinity)
                .frame(height: canvas.isPortrait ? canvas.size.width - 2 * margin : 490)
        }
        .padding(.horizontal, margin)
        .padding(.top, top)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var title: some View {
        sideBySide(spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
                headline(Text("You’re the \(accent(report.title.name))."))
                detail(titleReason)
            }
            .frame(width: canvas.isPortrait ? nil : 430, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(WrappedReport.Title.allCases.enumerated()), id: \.element) { index, title in
                    let isYours = title == report.title
                    Text(verbatim: title.name)
                        .font(.system(size: 52, weight: .bold))
                        .tracking(-2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(isYours ? AnyShapeStyle(look.accent) : AnyShapeStyle(look.ink.opacity(0.16)))
                        .offset(x: isShown ? 0 : 60)
                        .opacity(isShown ? 1 : 0)
                        .animation(reduceAnimations ? nil : .spring(response: 0.6, dampingFraction: 0.85).delay(0.15 + Double(index) * 0.06), value: isShown)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, margin)
        .padding(.top, top)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var titleReason: Text {
        switch report.title {
        case .nightShift: Text("\(StatsFormat.percent(WrappedReport.nightShare(report.hours))) of your work happens between \(WrappedFormat.hour(22)) and \(WrappedFormat.hour(4)).")
        case .earlyBird: Text("\(StatsFormat.percent(report.hours[5..<9].reduce(0, +))) of your work happens before \(WrappedFormat.hour(9)).")
        case .weekendWarrior: Text("\(StatsFormat.percent(WrappedReport.weekendShare(stats))) of your tokens went on weekends.")
        case .streakKeeper: Text("You kept going for \(stats.streak.longest) days in a row.")
        case .sprinter: Text("You did \(StatsFormat.percent(WrappedReport.peakShare(stats))) of your year in a single day.")
        case .freeAgent: Text("You never settled on one provider.")
        case .regular: Text("Steady work, on \(stats.streak.activeDays) days of the year.")
        }
    }

    // MARK: Words

    private var providersHeadline: Text {
        let leaders = report.bars.compactMap { bar in bar.tokens.max { $0.value < $1.value }?.key }
        let top = stats.providersByTokens[0]
        if let first = leaders.first, let last = leaders.last, first != last {
            return Text("You started with \(colored(first)) and ended with \(colored(last)).")
        }
        return Text("\(colored(top.provider)) did \(StatsFormat.percent(top.tokenShare)) of the work.")
    }

    private var providersDetail: Text? {
        let runners = stats.providersByTokens.prefix(2)
        guard runners.count == 2 else { return nil }
        return Text("\(runners[0].provider.displayName) used \(StatsFormat.percent(runners[0].tokenShare)) of the tokens, \(runners[1].provider.displayName) \(StatsFormat.percent(runners[1].tokenShare)).")
    }

    private var costRows: [RankedBars.Row] {
        var byName: [String: (cost: Double, provider: StatsProvider)] = [:]
        for model in stats.modelsByCost where model.costUsd > 0 {
            let name = WrappedReport.modelName(model.model)
            byName[name] = ((byName[name]?.cost ?? 0) + model.costUsd, byName[name]?.provider ?? model.provider)
        }
        let sorted = byName.sorted { ($0.value.cost, $1.key) > ($1.value.cost, $0.key) }
        var rows = sorted.prefix(5).map {
            RankedBars.Row(name: $0.key, value: $0.value.cost, label: StatsFormat.usd($0.value.cost), provider: $0.value.provider)
        }
        let rest = sorted.dropFirst(5).reduce(0) { $0 + $1.value.cost }
        if rest >= 1 { rows.append(RankedBars.Row(name: String(localized: "Everything Else"), value: rest, label: StatsFormat.usd(rest), provider: nil)) }
        return rows
    }

    private func accent(_ text: String) -> Text { Text(verbatim: text).foregroundStyle(look.accent) }
    private func colored(_ provider: StatsProvider) -> Text { Text(verbatim: provider.displayName).foregroundStyle(provider.wrappedColor) }

    // MARK: Layout

    private var margin: CGFloat { canvas.isPortrait ? 32 : 44 }
    /// Below the close button on an iPhone.
    private var top: CGFloat { canvas.isPortrait ? canvas.top + 76 : 46 }

    /// Words beside a picture, or above it where there is no room beside it.
    private func sideBySide(spacing: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        let layout = canvas.isPortrait
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 40))
            : AnyLayout(HStackLayout(alignment: .top, spacing: spacing))
        return layout { content() }
    }

    private func page(detail text: Text?, @ViewBuilder headline: () -> some View, @ViewBuilder chart: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            self.headline(headline())
            if let text {
                detail(text).padding(.top, 10)
            }
            chart()
                .accessibilityHidden(true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.top, 24)
        }
        .padding(.horizontal, margin)
        .padding(.top, top)
        .padding(.bottom, canvas.isPortrait ? canvas.bottom + 110 : 76)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func headline(_ text: some View) -> some View {
        text
            .font(.system(size: 52, weight: .bold))
            .tracking(-2.2)
            .lineSpacing(-4)
            .lineLimit(3)
            .minimumScaleFactor(0.7)
            .fixedSize(horizontal: false, vertical: true)
            .offset(y: isShown ? 0 : 24)
            .opacity(isShown ? 1 : 0)
            .animation(reduceAnimations ? nil : .spring(response: 0.6, dampingFraction: 0.9), value: isShown)
            .accessibilityAddTraits(.isHeader)
    }

    private func detail(_ text: Text) -> some View {
        text
            .font(.system(size: 20, weight: .semibold))
            .tracking(-0.3)
            .foregroundStyle(look.dim)
            .fixedSize(horizontal: false, vertical: true)
            .opacity(isShown ? 1 : 0)
            .animation(reduceAnimations ? nil : .easeOut(duration: 0.5).delay(0.25), value: isShown)
    }
}

/// Text that runs up to a number.
private struct CountUp<Content: View>: View, @preconcurrency Animatable {
    var value: Double
    @ViewBuilder let content: (Double) -> Content

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View { content(value) }
}
