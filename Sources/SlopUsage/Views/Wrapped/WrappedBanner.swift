import SwiftUI

/// Opens Wrapped, in December and January only. It tops every tab until the user opens that year's Wrapped,
/// then only Stats.
struct WrappedBanner: View {
    @Environment(AppContainer.self) private var container
    @Environment(PopoverState.self) private var popover
    @AppStorage("wrappedOpenedYear") private var openedYear = 0
    @State private var isHovered = false

    var body: some View {
        if let year = WrappedReport.year(at: Date()), Self.shows(year, on: popover.dashboardTab, openedYear: openedYear), WrappedReport.hasEnough(container.stats.snapshot.allTimeDaily, in: year) {
            Button {
                openedYear = year
                #if os(macOS)
                WrappedWindow.present(year: year, stats: container.stats)
                #else
                popover.wrappedYear = year
                #endif
            } label: {
                HStack(spacing: 10) {
                    Image(nsImage: ProviderMarks.image(for: "slopusage", side: 22, inset: 0))
                        .renderingMode(.template)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Your \(String(year)) Wrapped")
                            .font(.panel(size: 13, weight: .bold))
                        Text("Look back on your year with AI")
                            .font(.panel(size: 11, weight: .medium))
                            .opacity(0.75)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "play.fill")
                        .font(.panel(size: 11, weight: .bold))
                }
                .foregroundStyle(WrappedLook.cover.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(WrappedLook.cover.background.opacity(isHovered ? 0.88 : 1), in: Theme.cardShape)
                .contentShape(Theme.cardShape)
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .padding(.bottom, PanelMetrics.sectionSpacing)
        }
    }

    static func shows(_ year: Int, on tab: DashboardTab, openedYear: Int) -> Bool {
        tab == .stats || openedYear != year
    }
}
