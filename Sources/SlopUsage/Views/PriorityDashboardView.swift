import SwiftUI

struct PriorityDashboardView: View {
    @Environment(LayoutStore.self) private var layout
    @Environment(WidgetDataStore.self) private var dataStore
    @Environment(PopoverState.self) private var popover

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            PriorityBoardList(
                board: dataStore.priorityBoard(in: layout.displayGroups, now: context.date),
                now: context.date,
                onToggleMeterStyle: { withAnimation(Motion.spring) { dataStore.meterStyle.toggle() } },
                onToggleResetDisplay: { dataStore.resetDisplayMode.toggle() },
                onShowAllUsage: { popover.dashboardTab = .allUsage },
                onFixAccount: { popover.openAccounts($0) },
                onHide: { layout.setMetrics($0, shown: false) }
            )
        }
    }
}

struct PriorityBoardList: View {
    let board: PriorityBoard
    let now: Date
    /// Left out where nothing can be clicked, as in a picture.
    var onToggleMeterStyle: (() -> Void)?
    var onToggleResetDisplay: (() -> Void)?
    var onShowAllUsage: (() -> Void)?
    var onFixAccount: ((String) -> Void)?
    var onHide: (([String]) -> Void)?

    private static let green = Color(nsColor: .systemGreen)
    private static var gaugeSide: CGFloat { PanelMetrics.scaled(32) }
    #if os(macOS)
    private static let sectionGap = PanelMetrics.margin
    private static var shortRowHeight: CGFloat { PanelMetrics.scaled(28) }
    private static var rowHeight: CGFloat { PanelMetrics.scaled(46) }
    #else
    private static let sectionGap = PanelMetrics.sectionSpacing
    private static var shortRowHeight: CGFloat { PanelMetrics.scaled(38) }
    private static var rowHeight: CGFloat { PanelMetrics.scaled(50) }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: Self.sectionGap) {
            summary
            if !board.waiting.isEmpty { waitingSection }
            if !board.usedUp.isEmpty { section("Used Up", board.usedUp, row: usedUpRow).opacity(0.5) }
        }
    }

    @ViewBuilder
    private var summary: some View {
        switch board.summary {
        case .waitingForUsage:
            EmptyView()
        case .noReportedLimits:
            VStack(spacing: 4) {
                Text("No Reported Limits")
                    .font(.panel(size: 13, weight: .medium))
                allUsageButton
            }
            .frame(maxWidth: .infinity, minHeight: PanelMetrics.scaled(46))
        case .unavailable:
            accountNotices
        case .allClear, .listed:
            VStack(alignment: .leading, spacing: Self.sectionGap) {
                if !board.attention.isEmpty || board.showsClearRow {
                    section("Running Out", board.attention, showsClearRow: board.attention.isEmpty, row: limitRow)
                }
                if !board.useItOrLoseIt.isEmpty { section("Use It or Lose It", board.useItOrLoseIt, row: limitRow) }
                if !board.notices.isEmpty { accountNotices }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var allUsageButton: some View {
        if let onShowAllUsage {
            Button("View All Usage", action: onShowAllUsage)
                #if os(macOS)
                .buttonStyle(.link)
                #endif
                .font(.panel(size: 12))
        }
    }

    private var accountNotices: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if os(macOS)
            HStack(spacing: 2) {
                sectionLabel("Needs Attention")
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.panel(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.notice)
                    .padding(.bottom, 2)
                    .accessibilityHidden(true)
            }
            #else
            sectionLabel("Needs Attention")
            #endif
            PriorityRows(items: board.notices, row: noticeRow)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    #if os(iOS)
    /// The whole row opens the account, and says why.
    private func noticeRow(_ notice: PriorityBoard.AccountNotice) -> some View {
        Button { onFixAccount?(notice.provider.id) } label: {
            HStack(spacing: 12) {
                ProviderIcon(id: notice.provider.icon, side: 18, inset: 0.04)
                    .frame(width: Self.gaugeSide)
                VStack(alignment: .leading, spacing: 2) {
                    Text(notice.provider.accountName)
                        .font(.panel(size: 13, weight: .medium))
                        .lineLimit(1)
                        .accountNameStyle(of: notice.provider)
                    Text(notice.message)
                        .font(.panel(size: 11))
                        .foregroundStyle(Theme.notice)
                        .lineLimit(2)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if onFixAccount != nil {
                    Image(systemName: "chevron.right")
                        .font(.panel(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 12)
            .frame(minHeight: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(notice.provider.fullName)
        .accessibilityValue(notice.message)
    }
    #else
    private func noticeRow(_ notice: PriorityBoard.AccountNotice) -> some View {
        HStack(spacing: 8) {
            ProviderIcon(id: notice.provider.icon, side: 15, inset: 0.04)
                .frame(width: PanelMetrics.scaled(16))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(notice.provider.displayName)
                    .font(.panel(size: 13, weight: .semibold))
                if let account = notice.provider.labelBesideName {
                    Text(account)
                        .font(.panel(size: 11))
                        .foregroundStyle(.secondary)
                        .accountNameStyle(of: notice.provider)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if let onFixAccount {
                Button("Fix") { onFixAccount(notice.provider.id) }
                    .controlSize(.small)
            }
        }
        .frame(height: Self.shortRowHeight)
        .accessibilityValue(notice.message)
    }
    #endif

    /// A titled list of limits, each with its Hide menu.
    private func section(
        _ title: LocalizedStringKey, _ items: [PriorityItem], showsClearRow: Bool = false, row: @escaping (PriorityItem) -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionLabel(title)
            if showsClearRow { clearRow.priorityCard() }
            PriorityRows(items: items) { item in
                row(item)
                    .contentShape(Rectangle())
                    .contextMenu { metricMenu(item.line.metricIDs) }
            }
        }
    }

    @ViewBuilder
    private func metricMenu(_ metricIDs: [String]) -> some View {
        if let onHide {
            Button { onHide(metricIDs) } label: {
                Label("Hide", systemImage: "eye.slash")
            }
        }
    }

    private func sectionLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            #if os(macOS)
            .font(.panel(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.bottom, 2)
            #else
            .font(DashboardGrid.headerFont)
            .padding(.bottom, DashboardGrid.headerGap)
            #endif
            .padding(.horizontal, 4)
            .accessibilityAddTraits(.isHeader)
    }

    /// Flips a reading the way a click on it does in All Usage.
    @ViewBuilder
    private func toggling(_ action: (() -> Void)?, @ViewBuilder label: () -> some View) -> some View {
        if let action {
            Button(action: action, label: label)
                .buttonStyle(.plain)
        } else {
            label()
        }
    }

    private func callout(_ item: PriorityItem) -> (text: String, color: Color)? {
        if let text = item.runOutText(now: now) { return (text, Theme.severityTextColor(.warning)) }
        return item.resetsInText(now: now).map { ($0, Theme.severityTextColor(.normal)) }
    }

    /// Its callout takes the reset's place: when a limit listed only for burning fast runs out, or when one listed to
    /// use it or lose it resets.
    private func limitRow(_ item: PriorityItem) -> some View {
        let (provider, data) = (item.provider, item.data)
        return HStack(spacing: 10) {
            PriorityGauge(fraction: data.fraction, severity: item.reason.severity, icon: provider.icon, paceMark: data.paceMark(now: now))
            VStack(alignment: .leading, spacing: 1) {
                Text(data.title)
                    .font(.panel(size: 13, weight: .medium))
                accountSubtitle(provider)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 1) {
                toggling(data.hasMeterStyleToggle ? onToggleMeterStyle : nil) {
                    Text(data.amountText)
                        .font(.panel(size: 13, weight: .medium))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: data.fraction))
                        .animation(Motion.spring, value: data.amountText)
                }
                if let callout = callout(item) {
                    Text(callout.text)
                        .font(.panel(size: 11, weight: .medium))
                        .foregroundStyle(callout.color)
                        .monospacedDigit()
                } else if let reset = data.compactResetText(now: now) {
                    toggling(onToggleResetDisplay) {
                        Text(reset)
                            .font(.panel(size: 11))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            .lineLimit(1)
            .fixedSize()
        }
        .frame(height: Self.rowHeight)
    }

    private func accountSubtitle(_ provider: Provider) -> some View {
        Text(provider.accountName)
            .accessibilityLabel(provider.fullName)
            .font(.panel(size: 11))
            .foregroundStyle(.secondary)
            .accountNameStyle(of: provider)
    }

    private func usedUpRow(_ item: PriorityItem) -> some View {
        HStack(spacing: 8) {
            ProviderIcon(id: item.provider.icon, side: 15, inset: 0.04)
                .frame(width: PanelMetrics.scaled(16))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.data.title)
                    .font(.panel(size: 13))
                accountSubtitle(item.provider)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if let note = item.usedUpNote(now: now) {
                toggling(item.data.resetsAt == nil ? nil : onToggleResetDisplay) {
                    Text(note)
                        .font(.panel(size: 12))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .frame(height: Self.shortRowHeight)
    }

    private var clearRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark")
                .font(.panel(size: 13, weight: .semibold))
                .foregroundStyle(Self.green)
                .frame(width: Self.gaugeSide, height: Self.gaugeSide)
                .background(Self.green.opacity(0.16), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text("All Clear")
                    .font(.panel(size: 13, weight: .medium))
                Text("Nothing is running out.")
                    .font(.panel(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(height: Self.rowHeight)
        .accessibilityElement(children: .combine)
    }

    /// One row per account still waiting, shaped like the rows that replace it. The gauge is a plain disc,
    /// since nothing says yet which limit will show there.
    private var waitingSection: some View {
        PriorityRows(items: board.waiting) { provider in
            HStack(spacing: 10) {
                Circle()
                    .frame(width: Self.gaugeSide, height: Self.gaugeSide)
                VStack(alignment: .leading, spacing: 6) {
                    Capsule().frame(width: PanelMetrics.scaled(84), height: PanelMetrics.scaled(9))
                    Capsule().frame(width: PanelMetrics.scaled(56), height: PanelMetrics.scaled(7))
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 6) {
                    Capsule().frame(width: PanelMetrics.scaled(48), height: PanelMetrics.scaled(9))
                    Capsule().frame(width: PanelMetrics.scaled(32), height: PanelMetrics.scaled(7))
                }
            }
            .skeleton()
            .frame(height: Self.rowHeight)
            .accessibilityElement()
            .accessibilityLabel("Waiting for Usage")
            .accessibilityValue(provider.fullName)
        }
    }
}

/// The rows of a Priority section: bare in the Mac's panel, and a card of its own on an iPhone.
private struct PriorityRows<Item: Identifiable, Row: View>: View {
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(items) { item in
                    #if os(iOS)
                    if item.id != items.first?.id { Divider().padding(.leading, PanelMetrics.scaled(42)) }
                    #endif
                    row(item)
                }
            }
            .priorityCard()
        }
    }
}

private extension View {
    @ViewBuilder
    func priorityCard() -> some View {
        #if os(macOS)
        padding(.horizontal, 4)
        #else
        padding(.horizontal, DashboardGrid.cardPadding).cardSurface()
        #endif
    }
}

/// A limit's bar as a ring around its provider's mark, filling the same way under Used or Left, with a tick
/// where it would be at an even pace.
struct PriorityGauge: View {
    let fraction: Double
    let severity: WidgetData.MeterSeverity
    let icon: String
    let paceMark: Double?
    /// Its size in a list. A widget draws it larger.
    var side: CGFloat = 32

    private var lineWidth: CGFloat { side * 3 / 32 }

    var body: some View {
        ZStack {
            Circle()
                .inset(by: lineWidth / 2)
                .stroke(Theme.meterTrack, lineWidth: lineWidth)
            Circle()
                .inset(by: lineWidth / 2)
                .trim(from: 0, to: fraction)
                .stroke(Theme.severityColor(severity), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if let paceMark {
                PaceTick(mark: paceMark)
                    .stroke(style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .blendMode(.destinationOut)
                PaceTick(mark: paceMark)
                    .stroke(Theme.paceMark, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
            ProviderIcon(id: icon, side: side / 2, inset: 0.04)
        }
        .compositingGroup()
        .animation(Motion.spring, value: fraction)
        .animation(Motion.spring, value: paceMark)
        .frame(width: PanelMetrics.scaled(side), height: PanelMetrics.scaled(side))
        .accessibilityHidden(true)
    }
}

/// A short stroke across the ring's track, clockwise from 12 o'clock by `mark` of a turn.
private struct PaceTick: Shape {
    var mark: Double

    var animatableData: Double {
        get { mark }
        set { mark = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let angle = mark * 2 * .pi
        func point(_ radius: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + radius * sin(angle), y: rect.midY - radius * cos(angle))
        }
        var path = Path()
        path.move(to: point(rect.width / 2 - 4.25))
        path.addLine(to: point(rect.width / 2 + 0.75))
        return path
    }
}
