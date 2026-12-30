import SwiftUI

/// It sets its own width, opaque tray background (an `ImageRenderer` has no window backdrop) and forced
/// appearance.
struct ShareCardView: View {
    let family: DashboardFamily
    var plans: [String: String] = [:]
    let appearance: ColorScheme
    /// Privacy Mode is on: every account name blurs. Off, emails are left out.
    var blursAccountNames = false

    static var width: CGFloat { PanelMetrics.scaled(360) }
    static let inset: CGFloat = 16

    var body: some View {
        ShareCardFrame(appearance: appearance, blursAccountNames: blursAccountNames) {
            DashboardProviderSection(family: blursAccountNames ? family : family.hidingEmails) { account in
                DashboardAccountRows(account: account, plan: plans[account.id], hasSiblingAccounts: family.accounts.count > 1)
            }
        }
    }
}

/// A window's usage as a picture: the provider above the same detail its row shows on hover.
struct UsageBreakdownShareCard: View {
    let provider: Provider
    let breakdown: UsageBreakdown
    var figure = ModelFigure.cost
    let appearance: ColorScheme

    var body: some View {
        ShareCardFrame(appearance: appearance) {
            VStack(alignment: .leading, spacing: DashboardGrid.headerGap) {
                DashboardProviderHeader(provider: provider)
                UsageBreakdownContent(breakdown: breakdown, provider: provider, figure: figure)
                    .padding(DashboardGrid.cardPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .cardSurface()
            }
        }
    }
}

/// The Priority tab as a picture, with the panel's title in place of its tabs.
struct PriorityShareCard: View {
    let board: PriorityBoard
    let now: Date
    let appearance: ColorScheme
    var blursAccountNames = false

    var body: some View {
        ShareCardFrame(appearance: appearance, blursAccountNames: blursAccountNames) {
            PriorityBoardList(board: board, now: now)
        }
    }
}

/// The Stats tab as a picture: headline API spend/tokens, streaks, peak day, heatmap, and top providers/models.
struct StatsShareCard: View {
    let snapshot: StatsSnapshot
    var focus: StatsMetricFocus = .spend
    let appearance: ColorScheme

    var body: some View {
        ShareCardFrame(appearance: appearance) {
            StatsContentCards(snapshot: snapshot, focus: focus, interactive: false)
        }
    }
}

private struct ShareCardFrame<Content: View>: View {
    let appearance: ColorScheme
    var blursAccountNames = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
                .padding(ShareCardView.inset)
            watermarkFooter
        }
        .frame(width: ShareCardView.width, alignment: .topLeading)
        .background(Theme.panelBody)
        .environment(\.drawsLevelsAsShapes, true)
        .environment(\.concealsAccountNames, blursAccountNames)
        .environment(\.colorScheme, appearance)
    }

    private var watermarkFooter: some View {
        HStack(spacing: 6) {
            Image(nsImage: ProviderMarks.image(for: "slopusage", side: 16, inset: 0))
                .renderingMode(.template)
            Text("SlopUsage")
                .font(.panel(size: 13, weight: .semibold))
            Spacer(minLength: 8)
            Text("Your AI Limits at a Glance")
                .font(.panel(size: 11))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, ShareCardView.inset)
        .frame(maxWidth: .infinity, minHeight: PanelMetrics.scaled(40))
        .background(Theme.cardFill)
        .overlay(alignment: .top) { Rectangle().fill(.separator).frame(height: 0.5) }
    }
}
