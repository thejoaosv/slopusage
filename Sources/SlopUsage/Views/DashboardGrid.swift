#if canImport(AppKit)
import AppKit
#endif
import SwiftUI

enum DashboardGrid {
    static let cardPadding = PanelMetrics.margin
    static let sectionSpacing = PanelMetrics.sectionSpacing
    #if os(macOS)
    static let cardTopPadding: CGFloat = 8
    static let cardBottomPadding: CGFloat = 10
    static let headerGap: CGFloat = 4
    static let accountSpacing: CGFloat = 8
    static let captionGap: CGFloat = 4
    #else
    static let cardTopPadding: CGFloat = 14
    static let cardBottomPadding: CGFloat = 14
    static let headerGap: CGFloat = 8
    static let accountSpacing: CGFloat = 16
    static let captionGap: CGFloat = 8
    /// An iPhone's limit stands on its bar instead of beside it.
    static let stackedGap: CGFloat = 7
    static let stackedPadding: CGFloat = 7
    #endif
    static let columnGap: CGFloat = 8
    static var rowHeight: CGFloat { PanelMetrics.scaled(22) }
    #if os(macOS)
    static var levelHeight: CGFloat { PanelMetrics.scaled(9) }
    static var customizeRowHeight: CGFloat { rowHeight }
    #else
    static var levelHeight: CGFloat { PanelMetrics.scaled(6) }
    /// Tall enough for a finger.
    static var customizeRowHeight: CGFloat { PanelMetrics.scaled(30) }
    #endif
    static var labelWidth: CGFloat { PanelMetrics.scaled(90) }
    static var valueWidth: CGFloat { PanelMetrics.scaled(52) }
    /// Fits the widest countdown in the app's language: 56pt in English, wider for longer translations.
    static var resetWidth: CGFloat { PanelMetrics.scaled(unscaledResetWidth) }
    private static let unscaledResetWidth: CGFloat = {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let countdowns: [String] = [
            String(localized: "\(11)mo") + " " + String(localized: "\(29)d"),
            String(localized: "\(29)d") + " " + String(localized: "\(23)h"),
            String(localized: "\(23)h") + " " + String(localized: "\(59)m")
        ]
        let widths: [CGFloat] = countdowns.map { ($0 as NSString).size(withAttributes: [.font: font]).width }
        return max(56, (widths.max() ?? 0).rounded(.up))
    }()
    static var clockResetWidth: CGFloat { PanelMetrics.scaled(80) }

    static var headerFont: Font { .panel(size: 15, weight: .semibold) }
    static var planFont: Font { .panel(size: 10, weight: .medium) }
    static var planNSFont: NSFont { .systemFont(ofSize: 11) }
    static let planPadding: CGFloat = 5
    static var captionFont: Font { .panel(size: 11, weight: .semibold) }

    static var headerHeight: CGFloat { PanelMetrics.scaled(24) }
    static var captionHeight: CGFloat { PanelMetrics.scaled(unscaledCaptionHeight) }
    #if os(macOS)
    private static let unscaledCaptionHeight = NSLayoutManager().defaultLineHeight(for: planNSFont).rounded(.up)
    #else
    private static let unscaledCaptionHeight = planNSFont.lineHeight.rounded(.up)
    #endif
    static let iconSize: CGFloat = 16
}

/// An account's rows, one under the next, or a skeleton row per metric until its first reading.
struct DashboardLineStack<Row: View>: View {
    let account: DashboardAccount
    @ViewBuilder let row: (DashboardLine) -> Row

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(account.lines) { row($0) }
            if !account.waitingMetricIDs.isEmpty {
                VStack(spacing: 0) {
                    ForEach(account.waitingMetricIDs, id: \.self) { _ in SkeletonMetricRow() }
                }
                .accessibilityElement()
                .accessibilityLabel("Waiting for Usage")
            }
        }
    }
}

/// A metric row's bar, figure, and reset as grey bars in their own columns.
private struct SkeletonMetricRow: View {
    var body: some View {
        #if os(macOS)
        row
            .skeleton()
            .frame(height: DashboardGrid.rowHeight)
        #else
        VStack(spacing: DashboardGrid.stackedGap) {
            HStack {
                Capsule().frame(width: PanelMetrics.scaled(54), height: PanelMetrics.scaled(9))
                Spacer()
                Capsule().frame(width: PanelMetrics.scaled(30), height: PanelMetrics.scaled(9))
            }
            .frame(height: PanelMetrics.scaled(15))
            Capsule().frame(height: DashboardGrid.levelHeight)
        }
        .skeleton()
        .padding(.vertical, DashboardGrid.stackedPadding)
        #endif
    }

    #if os(macOS)
    private var row: some View {
        HStack(spacing: DashboardGrid.columnGap) {
            Capsule().frame(width: PanelMetrics.scaled(54), height: PanelMetrics.scaled(8))
                .frame(width: DashboardGrid.labelWidth, alignment: .leading)
            Capsule().frame(height: DashboardGrid.levelHeight)
            Capsule().frame(width: PanelMetrics.scaled(30), height: PanelMetrics.scaled(8))
                .frame(width: DashboardGrid.valueWidth, alignment: .trailing)
            Capsule().frame(width: PanelMetrics.scaled(30), height: PanelMetrics.scaled(7))
                .frame(width: DashboardGrid.resetWidth, alignment: .trailing)
        }
    }
    #endif
}
