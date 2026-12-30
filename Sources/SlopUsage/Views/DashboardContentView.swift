import SwiftUI

struct DashboardContentView: View {
    @Environment(LayoutStore.self) private var layout
    @Environment(PopoverState.self) private var popover
    @Binding var reorderLift: ReorderLift?
    @Binding var scrollPosition: ScrollPosition
    @State private var scrollOffset: CGFloat = 0

    /// Half the space on each side of the content: it and the bar beside it each hold this much.
    static let barGap: CGFloat = 7

    private struct BannerLayout: Equatable {
        let height: CGFloat
        let customizing: Bool
    }

    var body: some View {
        let customizing = popover.dashboardTab == .allUsage && popover.isCustomizing
        PopoverScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 0) {
                    if !customizing { WrappedBanner() }
                }
                .onGeometryChange(for: BannerLayout.self) {
                    BannerLayout(height: $0.size.height, customizing: customizing)
                } action: { old, new in
                    guard old.customizing != new.customizing, popover.dashboardTab == .allUsage, scrollOffset > 0 else { return }
                    scrollPosition.scrollTo(y: max(0, scrollOffset + new.height - old.height))
                }
                widgetContent
            }
            .padding(.horizontal, PanelMetrics.margin)
            .padding(.vertical, Self.barGap)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollPosition($scrollPosition)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top
        } action: { _, offset in
            scrollOffset = offset
        }
        .onChange(of: popover.dashboardTab) { scrollPosition.scrollTo(edge: .top) }
    }

    @ViewBuilder
    private var widgetContent: some View {
        if popover.dashboardTab == .stats {
            StatsDashboardView()
        } else if layout.registry.providers.isEmpty {
            #if os(macOS)
            EmptyDashboardView { popover.isAddingAccount = true }
            #else
            EmptyDashboardView(defaults: PhoneStorage.defaults, addAccount: { popover.isAddingAccount = true }, connect: { popover.isConnecting = true })
            #endif
        } else if !layout.registry.providers.contains(where: \.isEnabled) {
            DashboardMessage(text: "All accounts are disabled. Turn one back on in Accounts.")
        } else if layout.displayGroups.isEmpty, !popover.isCustomizing {
            DashboardMessage.everythingHidden
        } else {
            switch popover.dashboardTab {
            case .priority:
                PriorityDashboardView()
            case .allUsage:
                WidgetGroupedListView(reorderLift: $reorderLift, customizing: popover.isCustomizing)
            case .stats:
                StatsDashboardView()
            }
        }
    }
}

/// What the dashboard says when it has nothing to list.
struct DashboardMessage: View {
    let text: LocalizedStringKey

    static var everythingHidden: DashboardMessage { DashboardMessage(text: "Everything is hidden. Choose Customize in All Usage to choose what shows.") }

    var body: some View {
        Text(text)
            .font(.panel(size: 12))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 22)
    }
}
