#if canImport(AppKit)
import AppKit
#endif
import SwiftUI

struct EmptyDashboardView: View {
    var defaults: UserDefaults = .standard
    let addAccount: () -> Void
    /// Links the iPhone to a Mac, which then brings its accounts.
    var connect: (() -> Void)?

    /// 0.7.x found accounts on its own, so an install it ran on opens here with nothing signed in. Every
    /// 0.7.x release stamps `slopusage.settings.schemaVersion` at launch, and this build never writes it.
    var copy: (title: String, message: String) {
        defaults.object(forKey: "slopusage.settings.schemaVersion") != nil
            ? (String(localized: "Welcome Back"), String(localized: "SlopUsage no longer reads your local accounts automatically. Add back any account you'd like it to track. Even multiple of the same provider!"))
            : connect != nil
            ? (String(localized: "Connect Your Mac"), String(localized: "See the limits and stats SlopUsage tracks on your Mac, over Tailscale. You can also add accounts to this iPhone."))
            : (String(localized: "Add an Account"), String(localized: "SlopUsage tracks however many accounts you'd like to monitor. Just add them and they'll show right up, even multiple of the same provider!"))
    }

    var body: some View {
        let copy = copy
        VStack(spacing: 0) {
            appIcon
                .frame(width: PanelMetrics.scaled(56), height: PanelMetrics.scaled(56))
                .padding(.bottom, 14)
                .accessibilityHidden(true)

            Text(copy.title)
                .font(.panel(size: 19, weight: .semibold))
                .padding(.bottom, 7)
            Text(copy.message)
                .font(.panel(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: PanelMetrics.scaled(230))
                .padding(.bottom, 20)

            if let connect {
                Button("Connect", action: connect)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.bottom, 10)
                Button("Add Account", action: addAccount)
                    .controlSize(.large)
            } else {
                Button(action: addAccount) {
                    Label("Add Account", systemImage: "plus")
                        .font(.panel(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 3)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 22)
        .padding(.bottom, 26)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var appIcon: some View {
        #if os(macOS)
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
        #else
        ProviderIcon(id: "slopusage", side: 56, inset: 0)
        #endif
    }
}
