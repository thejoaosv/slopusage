import SwiftUI

enum WrappedFormat {
    /// "7.6 billion" in English, "76亿" in Chinese, which has no word for a billion.
    static func big(_ count: Int) -> String {
        let short = count.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)))
        guard let words = ["K": " thousand", "M": " million", "B": " billion", "T": " trillion"][short.suffix(1)] else { return short }
        return short.dropLast() + words
    }

    static func hour(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
        // "4 PM" reads better than "4:00 PM" at this size.
        return TimeFormatSetting.current.shortTime(date).replacing(#/:00(?=\s\D)/#, with: "")
    }

    static func day(_ day: String) -> String {
        guard let date = StatsCalendar.parseDay(day) else { return day }
        return date.formatted(Date.FormatStyle(timeZone: .gmt).month(.wide).day())
    }

    static func range(_ start: String?, _ end: String?) -> String? {
        guard let start = start.flatMap(StatsCalendar.parseDay), let end = end.flatMap(StatsCalendar.parseDay), start < end else { return nil }
        return (start..<end).formatted(Date.IntervalFormatStyle(timeZone: .gmt).month(.wide).day())
    }

    static func bar(_ bar: WrappedReport.Bar, unit: WrappedReport.Unit) -> String {
        guard unit == .month, let date = StatsCalendar.parseDay(bar.start) else { return StatsCalendar.compactDateLabel(bar.start) }
        return date.formatted(Date.FormatStyle(timeZone: .gmt).month(.abbreviated))
    }
}

extension WrappedReport.Title {
    var name: String {
        switch self {
        case .nightShift: String(localized: "Night Shift")
        case .earlyBird: String(localized: "Early Bird")
        case .weekendWarrior: String(localized: "Weekend Warrior")
        case .streakKeeper: String(localized: "Streak Keeper")
        case .sprinter: String(localized: "Sprinter")
        case .freeAgent: String(localized: "Free Agent")
        case .regular: String(localized: "Regular")
        }
    }
}

extension StatsProvider {
    /// Chosen to tell the providers apart on Wrapped's dark slide.
    var wrappedColor: Color {
        switch self {
        case .claude: Color(rgb: 0xE9855B)
        case .codex: Color(rgb: 0xF4F1E8)
        case .cursor: Color(rgb: 0xFFD166)
        case .copilot: Color(rgb: 0xB58CFF)
        case .opencode: Color(rgb: 0x7BD88F)
        case .antigravity: Color(rgb: 0x6EA1FF)
        case .pi: Color(rgb: 0xFF9FCF)
        case .muse: Color(rgb: 0x4DD0C8)
        case .grok: Color(rgb: 0x9A9FB0)
        case .openrouter: Color(rgb: 0x8E7CFF)
        case .capy: Color(rgb: 0xD4A373)
        case .ollama: Color(rgb: 0xC7CBD4)
        }
    }
}

private extension View {
    /// Springs in as its slide appears, a little after the part before it.
    func plays(_ isShown: Bool, delay: Double) -> some View { modifier(Plays(isShown: isShown, delay: delay)) }
}

private struct Plays: ViewModifier {
    let isShown: Bool
    let delay: Double
    @Environment(\.reduceAnimations) private var reduceAnimations

    func body(content: Content) -> some View {
        content.animation(reduceAnimations ? nil : .spring(response: 0.7, dampingFraction: 0.84).delay(delay), value: isShown)
    }
}

/// A provider's mark in the colour of the text beside it.
private struct WrappedMark: View {
    let provider: StatsProvider
    let side: CGFloat

    var body: some View {
        if let id = provider.bundledIconID {
            Image(nsImage: ProviderMarks.image(for: id, side: side, inset: 0.04)).renderingMode(.template)
        }
    }
}

struct TokenBars: View {
    let report: WrappedReport
    let look: WrappedLook
    let isShown: Bool

    var body: some View {
        let most = max(1, report.bars.map(\.total).max() ?? 1)
        GeometryReader { space in
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(Array(report.bars.enumerated()), id: \.element.id) { index, bar in
                    let isPeak = bar.total == most
                    VStack(spacing: 8) {
                        Text(verbatim: bar.total > 0 ? StatsFormat.tokens(bar.total) : "")
                            .font(.system(size: isPeak ? 18 : 12, weight: .bold))
                            .foregroundStyle(isPeak ? look.accent : look.dim)
                            .lineLimit(1)
                            .fixedSize()
                            .opacity(isShown ? 1 : 0)
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isPeak ? look.accent : look.accent.opacity(0.42))
                            .frame(height: isShown ? max(4, (space.size.height - 60) * CGFloat(bar.total) / CGFloat(most)) : 0)
                        BarLabel(report: report, index: index, color: look.dim)
                    }
                    .frame(maxWidth: .infinity)
                    .plays(isShown, delay: 0.15 + Double(index) * 0.05)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}

/// A bar's month or date, on as many bars as there is room for.
private struct BarLabel: View {
    let report: WrappedReport
    let index: Int
    let color: Color

    var body: some View {
        let step = report.unit == .month ? 1 : (report.bars.count + 6) / 7
        Text(verbatim: index.isMultiple(of: step) ? WrappedFormat.bar(report.bars[index], unit: report.unit) : "")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
            .frame(width: 1, height: 15)
    }
}

struct ProviderLegend: View {
    let report: WrappedReport
    var limit = 5

    var body: some View {
        HStack(spacing: 14) {
            ForEach(report.stats.providersByTokens.filter { $0.tokenShare >= 0.01 }.prefix(limit)) { item in
                HStack(spacing: 5) {
                    WrappedMark(provider: item.provider, side: 13)
                    Text(verbatim: item.provider.displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(item.provider.wrappedColor)
            }
        }
    }
}

/// Each period split between the providers.
struct ProviderBars: View {
    let report: WrappedReport
    let isShown: Bool
    let showsShares: Bool

    var body: some View {
        let order = report.stats.providersByTokens.map(\.provider)
        HStack(alignment: .bottom, spacing: showsShares ? 8 : 4) {
            ForEach(Array(report.bars.enumerated()), id: \.element.id) { index, bar in
                VStack(spacing: 8) {
                    GeometryReader { space in
                        let parts = order.reversed().filter { bar.tokens[$0, default: 0] * 100 >= bar.total && bar.total > 0 }
                        let shown = CGFloat(max(1, parts.reduce(0) { $0 + bar.tokens[$1, default: 0] }))
                        let room = space.size.height - 3 * CGFloat(max(0, parts.count - 1))
                        VStack(spacing: 3) {
                            ForEach(parts, id: \.self) { provider in
                                let share = CGFloat(bar.tokens[provider, default: 0]) / shown
                                RoundedRectangle(cornerRadius: showsShares ? 6 : 4, style: .continuous)
                                    .fill(provider.wrappedColor)
                                    .frame(height: room * share)
                                    .overlay {
                                        if showsShares, share >= 0.12, share < 1, report.bars.count <= 14 {
                                            Text(verbatim: StatsFormat.percent(Double(share)))
                                                .font(.system(size: 12, weight: .bold))
                                                .foregroundStyle(.black.opacity(0.72))
                                        }
                                    }
                            }
                        }
                        .scaleEffect(y: isShown ? 1 : 0, anchor: .bottom)
                    }
                    BarLabel(report: report, index: index, color: .white.opacity(0.7))
                }
                .plays(isShown, delay: 0.15 + Double(index) * 0.05)
            }
        }
    }
}

/// The days each of the top models led, along the year.
struct ModelStrips: View {
    let report: WrappedReport
    let look: WrappedLook
    let isShown: Bool
    @Environment(\.wrappedCanvas) private var canvas
    private var nameWidth: CGFloat { canvas.isPortrait ? 128 : 160 }

    var body: some View {
        let length = (StatsCalendar.daysBetween(report.firstDay, and: report.lastDay) ?? 0) + 1
        let days = (0..<length).map { StatsCalendar.addDays($0, to: report.firstDay) ?? "" }
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(report.models.prefix(6).enumerated()), id: \.element.id) { index, model in
                HStack(spacing: 14) {
                    HStack(spacing: 7) {
                        WrappedMark(provider: model.provider, side: 16)
                        Text(verbatim: model.name)
                            .font(.system(size: 15, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(width: nameWidth, alignment: .leading)
                    Text(verbatim: model.days.count.formatted())
                        .font(.system(size: 15, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(index == 0 ? look.accent : look.dim)
                        .frame(width: 34, alignment: .trailing)
                    Canvas { context, size in
                        let width = size.width / CGFloat(length)
                        for (position, day) in days.enumerated() where model.days.contains(day) {
                            // Overlaps the next day a little, so a run of days is one block.
                            context.fill(
                                Path(CGRect(x: CGFloat(position) * width, y: 0, width: width + 0.4, height: size.height)),
                                with: .color(index == 0 ? look.accent : look.ink)
                            )
                        }
                    }
                    .mask(alignment: .leading) {
                        GeometryReader { Rectangle().frame(width: isShown ? $0.size.width : 0) }
                    }
                    .background(look.ink.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .animation(isShown ? .easeInOut(duration: 1.8).delay(0.2) : nil, value: isShown)
                }
                .frame(maxHeight: 52)
            }
            HStack {
                Text(verbatim: WrappedFormat.day(report.firstDay))
                Spacer()
                Text(verbatim: WrappedFormat.day(report.lastDay))
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(look.dim)
            .padding(.leading, nameWidth + 62)
        }
    }
}

struct RankedBars: View {
    struct Row: Identifiable {
        let name: String
        let value: Double
        let label: String
        let provider: StatsProvider?
        var id: String { name }
    }

    let rows: [Row]
    let look: WrappedLook
    let isShown: Bool
    @Environment(\.wrappedCanvas) private var canvas

    var body: some View {
        let most = max(rows.map(\.value).max() ?? 1, .leastNonzeroMagnitude)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                HStack(spacing: 14) {
                    HStack(spacing: 7) {
                        if let provider = row.provider { WrappedMark(provider: provider, side: 16) }
                        Text(verbatim: row.name)
                            .font(.system(size: 15, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(width: canvas.isPortrait ? 140 : 180, alignment: .leading)
                    GeometryReader { space in
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(index == 0 ? look.accent : look.ink.opacity(0.85))
                                .frame(width: isShown ? max(6, (space.size.width - 90) * row.value / most) : 0)
                            Text(verbatim: row.label)
                                .font(.system(size: 17, weight: .bold))
                                .monospacedDigit()
                                .fixedSize()
                                .opacity(isShown ? 1 : 0)
                        }
                    }
                }
                .frame(maxHeight: 72)
                .plays(isShown, delay: 0.15 + Double(index) * 0.07)
            }
        }
    }
}

/// The day as a clock with 24 hours, midnight on top.
struct HourDial: View {
    let hours: [Double]
    let look: WrappedLook
    let isShown: Bool

    var body: some View {
        let most = max(hours.max() ?? 1, .leastNonzeroMagnitude)
        ZStack {
            ForEach(hours.indices, id: \.self) { hour in
                Wedge(hour: hour, length: isShown ? hours[hour] / most : 0)
                    .fill(hours[hour] == most ? look.accent : look.ink.opacity(0.28 + 0.5 * hours[hour] / most))
                    .plays(isShown, delay: 0.15 + Double(hour) * 0.025)
            }
            ForEach([0, 6, 12, 18], id: \.self) { hour in
                Text(verbatim: WrappedFormat.hour(hour))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(look.dim)
                    .offset(x: hour == 6 ? 48 : hour == 18 ? -48 : 0, y: hour == 0 ? -54 : hour == 12 ? 54 : 0)
            }
        }
        .accessibilityHidden(true)
    }

    private struct Wedge: Shape {
        let hour: Int
        var length: Double

        var animatableData: Double {
            get { length }
            set { length = newValue }
        }

        func path(in rect: CGRect) -> Path {
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let inner: CGFloat = 78
            let outer = inner + 4 + (min(rect.width, rect.height) / 2 - inner - 4) * length
            let start = Angle.degrees(Double(hour) * 15 - 90 + 0.9), end = Angle.degrees(Double(hour + 1) * 15 - 90 - 0.9)
            var path = Path()
            path.addArc(center: center, radius: outer, startAngle: start, endAngle: end, clockwise: false)
            path.addArc(center: center, radius: inner, startAngle: end, endAngle: start, clockwise: true)
            path.closeSubpath()
            return path
        }
    }
}

/// Every day of the year, a week per column, with the longest streak lit. Upright, the year takes two halves.
struct YearGrid: View {
    let report: WrappedReport
    let look: WrappedLook
    let isShown: Bool
    @Environment(\.wrappedCanvas) private var canvas

    var body: some View {
        let first = "\(report.year)-01-01"
        let length = (StatsCalendar.daysBetween(first, and: "\(report.year)-12-31") ?? 364) + 1
        let lead = StatsCalendar.mondayBasedWeekday(for: first) ?? 0
        let active = Set(report.stats.allTimeDaily.filter { $0.tokens > 0 }.map(\.day))
        let streak = (report.stats.streak.longestStartDay ?? "")...(report.stats.streak.longestEndDay ?? "")
        let halves = canvas.isPortrait ? 2 : 1
        let columns = ((lead + length + 6) / 7 + halves - 1) / halves
        let halfHeight = 9.4
        VStack(alignment: .leading, spacing: 8) {
            Canvas { context, size in
                let step = size.width / CGFloat(columns)
                for offset in 0..<length {
                    guard let day = StatsCalendar.addDays(offset, to: first) else { continue }
                    let slot = lead + offset
                    let isStreak = streak.contains(day)
                    let y = CGFloat(slot / 7 / columns) * halfHeight * step
                    let square = CGRect(x: CGFloat(slot / 7 % columns) * step, y: y + CGFloat(slot % 7) * step, width: step - 3, height: step - 3)
                    context.fill(
                        Path(roundedRect: square, cornerRadius: 4),
                        with: .color(isStreak ? look.accent : look.ink.opacity(active.contains(day) ? 0.5 : 0.13))
                    )
                    // A month that starts mid-week is named over its first whole one, which can fall off the row's end.
                    if day.hasSuffix("-01"), (slot + 6) / 7 / columns == slot / 7 / columns {
                        let month = StatsCalendar.parseDay(day)?.formatted(Date.FormatStyle(timeZone: .gmt).month(.abbreviated)) ?? ""
                        context.draw(
                            Text(verbatim: month).font(.system(size: 12, weight: .semibold)).foregroundStyle(look.dim),
                            at: CGPoint(x: CGFloat((slot + 6) / 7 % columns) * step, y: y + 7 * step + 6), anchor: .topLeading
                        )
                    }
                }
            }
            .aspectRatio(CGFloat(columns) / (8.4 + halfHeight * CGFloat(halves - 1)), contentMode: .fit)
            .mask(alignment: .leading) {
                GeometryReader { Rectangle().frame(width: isShown ? $0.size.width : 0) }
            }
            .animation(isShown ? .easeInOut(duration: 1.6).delay(0.2) : nil, value: isShown)
        }
        .frame(maxHeight: .infinity, alignment: .center)
    }
}

struct DayBars: View {
    let report: WrappedReport
    let peak: StatsPeakDay
    let look: WrappedLook
    let isShown: Bool

    var body: some View {
        let length = (StatsCalendar.daysBetween(report.firstDay, and: report.lastDay) ?? 0) + 1
        let tokens = Dictionary(uniqueKeysWithValues: report.stats.allTimeDaily.map { ($0.day, $0.tokens) })
        let values = (0..<length).map { StatsCalendar.addDays($0, to: report.firstDay).flatMap { tokens[$0] } ?? 0 }
        let peakIndex = StatsCalendar.daysBetween(report.firstDay, and: peak.day) ?? 0
        VStack(spacing: 8) {
            GeometryReader { space in
                let step = space.size.width / CGFloat(length)
                let width = max(1, step - min(3, step * 0.25))
                ZStack(alignment: .bottomLeading) {
                    ForEach(values.indices, id: \.self) { index in
                        let isPeak = index == peakIndex
                        RoundedRectangle(cornerRadius: min(4, width / 3), style: .continuous)
                            .fill(isPeak ? look.accent : look.ink.opacity(0.5))
                            // The peak stays wide enough to see among a whole year of days.
                            .frame(width: isPeak ? max(6, width) : width,
                                   height: isShown ? max(2, space.size.height * CGFloat(values[index]) / CGFloat(max(1, peak.tokens))) : 0)
                            .offset(x: CGFloat(index) * step)
                            .zIndex(isPeak ? 1 : 0)
                            .plays(isShown, delay: isPeak ? 0.7 : 0.1 + 0.5 * Double(index) / Double(length))
                    }
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
            HStack {
                Text(verbatim: WrappedFormat.day(report.firstDay))
                Spacer()
                Text(verbatim: WrappedFormat.day(report.lastDay))
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(look.dim)
        }
    }
}
