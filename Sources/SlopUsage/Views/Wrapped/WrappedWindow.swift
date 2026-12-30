import AppKit
import SwiftUI

/// Wrapped has its own window, because the panel is too small for it and closes on a click elsewhere.
@MainActor
final class WrappedWindow: NSObject, NSWindowDelegate {
    static let size = WrappedCanvas.landscape.size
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
