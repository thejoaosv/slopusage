import SafariServices
import SwiftUI

/// Signs in inside the app. The page can reach the callback this iPhone listens for only while the app is open.
@MainActor
enum SignInBrowser {
    private static weak var shown: SFSafariViewController?

    static func open(_ url: URL) {
        let browser = SFSafariViewController(url: url)
        // Any other style takes the sign-in sheet off screen, and a sheet that disappears cancels its sign-in.
        browser.modalPresentationStyle = .overFullScreen
        shown = browser
        browser.present()
    }

    static func close() {
        shown?.presentingViewController?.dismiss(animated: true)
    }
}

/// Where the Mac's pictures go, as the shared views name it. An iPhone hands them to the share sheet.
enum NSPasteboard {
    case general
}

@MainActor
enum ShareCardRenderer {
    /// Opens the share sheet with the picture. Always false: nothing is copied until the user picks Copy there.
    @discardableResult
    static func copy<Card: View>(_ card: Card, named name: String, to pasteboard: NSPasteboard = .general) -> Bool {
        let renderer = ImageRenderer(content: card)
        renderer.scale = 4
        let file = FileManager.default.temporaryDirectory.appending(path: "\(name.replacing("/", with: "-")).png")
        do {
            guard let png = renderer.uiImage?.pngData() else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: file)
        } catch {
            AppLog.error(.lifecycle, "share card: failed to make a PNG for \(name): \(error.logDescription)")
            return false
        }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.present()
        return false
    }
}

private extension UIViewController {
    /// Shows it over whatever is on screen.
    func present() {
        #if !WIDGETS
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        guard var top = windows.first?.rootViewController else { return }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        // An iPad shows the share sheet as a popover, which needs a place to point at.
        popoverPresentationController?.sourceView = top.view
        popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 80, width: 1, height: 1)
        top.present(self, animated: true)
        #endif
    }
}
