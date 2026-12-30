import SwiftUI

/// The Mac's panel as a whole screen: the tabs on top, the footer's controls at the bottom, and Settings in a sheet.
struct RootView: View {
    @Environment(AppContainer.self) private var container
    @Environment(PopoverState.self) private var popover
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(AppearanceSetting.key) private var appearance = AppearanceSetting.system
    @State private var reorderLift: ReorderLift?
    @State private var scrollPosition = ScrollPosition(edge: .top)
    /// The address a scanned code named, to confirm before anything connects.
    @State private var scannedHost: String?

    /// Wide enough for the rows, and no wider on an iPad.
    static let maxWidth: CGFloat = 560

    var body: some View {
        @Bindable var popover = popover
        DashboardContentView(reorderLift: $reorderLift, scrollPosition: $scrollPosition)
            .refreshable { await container.refreshNow() }
            .safeAreaBar(edge: .top, spacing: 0) { PopoverTopBar(screen: .dashboard).frame(maxWidth: Self.maxWidth) }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                PopoverFooter(screen: .dashboard)
                    .frame(maxWidth: Self.maxWidth)
                    // Always over the rows, so it can't take the room the largest text sizes ask for.
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
            }
            // The footer's small text has no glass of its own to stand on.
            .scrollEdgeEffectStyle(.hard, for: .bottom)
            .reorderSpace($reorderLift)
            // Every size follows the text size, so a new one starts the layout over.
            .id(dynamicTypeSize)
            .frame(maxWidth: Self.maxWidth)
            .frame(maxWidth: .infinity)
            .background(Theme.panelBody)
            .environment(\.concealsAccountNames, container.hideFromScreenShare.isConcealing)
            .onChange(of: popover.isCustomizing) { reorderLift = nil }
            .sheet(isPresented: Binding(get: { isInSettings }, set: { if !$0 { popover.screen = .dashboard } })) {
                SettingsSheet()
                    .addAccountSheet(isPresented: $popover.isAddingAccount)
                    .connectSheet(isPresented: $popover.isConnecting, scannedHost: scannedHost)
                    .environment(\.concealsAccountNames, container.hideFromScreenShare.isConcealing)
                    .preferredColorScheme(appearance.colorScheme)
            }
            .addAccountSheet(isPresented: over($popover.isAddingAccount))
            .connectSheet(isPresented: over($popover.isConnecting), scannedHost: scannedHost)
            .fullScreenCover(isPresented: Binding(get: { popover.wrappedYear != nil }, set: { if !$0 { popover.wrappedYear = nil } })) {
                if let year = popover.wrappedYear { WrappedScreen(year: year) { popover.wrappedYear = nil } }
            }
            .preferredColorScheme(appearance.colorScheme)
            .onOpenURL { url in
                if url.host() == "stats" { return popover.showDashboard(on: .stats) }
                guard let host = PhoneLink.host(in: url.absoluteString) else { return }
                scannedHost = host
                popover.isConnecting = true
            }
            .onChange(of: popover.isConnecting) { _, isConnecting in
                if !isConnecting { scannedHost = nil }
            }
    }

    private var isInSettings: Bool { popover.screen != .dashboard }

    /// A sheet opens from the screen that is in front, which is Settings while it is open.
    private func over(_ isPresented: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { isPresented.wrappedValue && !isInSettings }, set: { isPresented.wrappedValue = $0 })
    }
}

extension View {
    /// Draws the row being dragged over the page.
    func reorderSpace(_ lift: Binding<ReorderLift?>) -> some View {
        overlay(alignment: .topLeading) {
            if let lift = lift.wrappedValue { ReorderLiftPreview(lift: lift) }
        }
        .coordinateSpace(name: ReorderSpace.name)
    }

    fileprivate func addAccountSheet(isPresented: Binding<Bool>) -> some View {
        modifier(AddAccountPresenter(isPresented: isPresented))
    }

    fileprivate func connectSheet(isPresented: Binding<Bool>, scannedHost: String?) -> some View {
        sheet(isPresented: isPresented) { ConnectView(address: scannedHost ?? "") }
    }
}

private struct AddAccountPresenter: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(AppContainer.self) private var container
    @Environment(PopoverState.self) private var popover

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented, onDismiss: { popover.signingInAgainProviderID = nil }) {
            AddAccountSheet(flow: AddAccountFlow(
                store: container.accounts,
                connectHub: { url, key in try await container.hubs.connect(url: url, key: key) },
                replaceCredential: { credential, id in try await container.signInAgain(credential, for: id) },
                signingInAgainTo: popover.signingInAgainProviderID.flatMap(container.accounts.account(cardID:))
            ), kind: popover.signingInAgainProviderID.flatMap(container.layout.provider(id:)).flatMap { $0.isFromMac ? $0.kind : nil })
        }
    }
}

/// Wrapped over the whole screen, laid out on one canvas and scaled to the iPhone.
private struct WrappedScreen: View {
    let year: Int
    let close: () -> Void

    private static let width: CGFloat = 500

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let size = CGSize(width: proxy.size.width, height: proxy.size.height + insets.top + insets.bottom)
            let isPortrait = size.height > size.width
            let scale = isPortrait ? size.width / Self.width : min(size.width / 1_000, size.height / 640)
            let canvas = isPortrait
                ? WrappedCanvas(size: CGSize(width: Self.width, height: size.height / scale), top: insets.top / scale, bottom: insets.bottom / scale)
                : .landscape
            WrappedView(year: year, close: close)
                .environment(\.wrappedCanvas, canvas)
                .scaleEffect(scale)
                .frame(width: size.width, height: size.height)
                .ignoresSafeArea()
        }
        .background(WrappedLook.cover.background)
    }
}
