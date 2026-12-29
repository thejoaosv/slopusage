import AppKit
import SwiftUI

/// Wrapped has its own window, because the panel is too small for it and closes on a click elsewhere.
@MainActor
final class WrappedWindow: NSObject, NSWindowDelegate {
    static let size = CGSize(width: 1_000, height: 640)
    private static var open: WrappedWindow?

    let window: NSWindow

    static func present(year: Int, stats: StatsStore) {
        (NSApp.keyWindow as? MenuBarPanel)?.onDismiss?()
        if open == nil { open = WrappedWindow(year: year, stats: stats) }
        // A menu bar app isn't active, so its window would open behind the others.
        NSApp.activate(ignoringOtherApps: true)
        open?.window.makeKeyAndOrderFront(nil)
    }

    init(year: Int, stats: StatsStore) {
        window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        super.init()
        window.title = String(localized: "SlopUsage Wrapped \(String(year))")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        let host = NSHostingView(
            rootView: WrappedView(year: year, close: { [weak window] in window?.performClose(nil) })
                .environment(stats)
                .reduceAnimationsWhenRequested()
        )
        // The slides run under the title bar.
        host.safeAreaRegions = []
        window.contentView = host
        window.center()
    }

    /// Letting go of the window also stops the story's clock.
    func windowWillClose(_ notification: Notification) {
        window.contentView = nil
        Self.open = nil
    }
}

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
                WrappedWindow.present(year: year, stats: container.stats)
            } label: {
                HStack(spacing: 10) {
                    Image(nsImage: ProviderMarks.image(for: "slopusage", side: 22, inset: 0))
                        .renderingMode(.template)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Your \(String(year)) Wrapped")
                            .font(.system(size: 13, weight: .bold))
                        Text("Look back on your year with AI")
                            .font(.system(size: 11, weight: .medium))
                            .opacity(0.75)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "play.fill")
                        .font(.system(size: 11, weight: .bold))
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
