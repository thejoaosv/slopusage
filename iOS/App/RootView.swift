import SwiftUI

/// The dashboard's tabs, and the sheets over them.
struct RootView: View {
    @Environment(AppContainer.self) private var container
    @Environment(PopoverState.self) private var popover
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(AppearanceSetting.key) private var appearance = AppearanceSetting.system

    var body: some View {
        @Bindable var popover = popover
        TabView(selection: $popover.dashboardTab) {
            ForEach(DashboardTab.allCases, id: \.self) { tab in
                Tab(tab.label, systemImage: tab.symbol, value: tab) { DashboardPage(tab: tab) }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        // Every size follows the text size, so a new one starts the layout over.
        .id(dynamicTypeSize)
        .environment(\.concealsAccountNames, container.hideFromScreenShare.isConcealing)
        .task(id: popover.popoverShown) {
            guard popover.popoverShown else { return }
            container.stats.sharing.refresh()
            await container.machineUpdates.check()
        }
        .sheet(isPresented: Binding(get: { isInSettings }, set: { if !$0 { popover.screen = .dashboard } })) {
            SettingsSheet()
                .addAccountSheet(isPresented: $popover.isAddingAccount)
                .connectSheet(isPresented: $popover.isConnecting)
                .environment(\.concealsAccountNames, container.hideFromScreenShare.isConcealing)
                .preferredColorScheme(appearance.colorScheme)
        }
        .addAccountSheet(isPresented: over($popover.isAddingAccount))
        .connectSheet(isPresented: over($popover.isConnecting))
        .fullScreenCover(isPresented: Binding(get: { popover.wrappedYear != nil }, set: { if !$0 { popover.wrappedYear = nil } })) {
            if let year = popover.wrappedYear { WrappedScreen(year: year) { popover.wrappedYear = nil } }
        }
        .preferredColorScheme(appearance.colorScheme)
        .onOpenURL { url in
            if url.host() == "stats" { return popover.showDashboard(on: .stats) }
            guard PhoneLink.host(in: url.absoluteString) != nil else { return }
            popover.scannedLink = url.absoluteString
            popover.isConnecting = true
        }
    }

    private var isInSettings: Bool { popover.screen != .dashboard }

    /// A sheet opens from the screen that is in front, which is Settings while it is open.
    private func over(_ isPresented: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { isPresented.wrappedValue && !isInSettings }, set: { isPresented.wrappedValue = $0 })
    }
}

private extension DashboardTab {
    var symbol: String {
        switch self {
        case .priority: "gauge.with.dots.needle.67percent"
        case .allUsage: "square.stack.3d.up.fill"
        case .stats: "chart.bar.fill"
        }
    }
}

extension View {
    fileprivate func addAccountSheet(isPresented: Binding<Bool>) -> some View {
        modifier(AddAccountPresenter(isPresented: isPresented))
    }

    fileprivate func connectSheet(isPresented: Binding<Bool>) -> some View {
        modifier(ConnectPresenter(isPresented: isPresented))
    }
}

/// Reads the scanned link itself: a sheet inside Settings would get the one from before the scan.
private struct ConnectPresenter: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(PopoverState.self) private var popover

    func body(content: Content) -> some View {
        let scannedLink = popover.scannedLink
        content.sheet(isPresented: $isPresented, onDismiss: { popover.scannedLink = nil }) { ConnectView(scannedLink: scannedLink).id(scannedLink) }
    }
}

private struct AddAccountPresenter: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(AppContainer.self) private var container
    @Environment(PopoverState.self) private var popover

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented, onDismiss: { popover.clearAddAccountContext() }) {
            let remoteSource = popover.signingInAgainProviderID.flatMap(container.remoteAntigravity.primarySource(for:))
            let remoteReauth = popover.signingInAgainRemoteTarget ?? remoteSource.map { ($0.host, $0.machineName, $0.remoteAccountID) }
            AddAccountSheet(flow: AddAccountFlow(
                store: container.accounts,
                connectHub: { url, key in try await container.hubs.connect(url: url, key: key) },
                replaceCredential: { credential, id in try await container.signInAgain(credential, for: id) },
                remoteAntigravityHost: container.remoteAntigravity.preferredRemoteHost,
                antigravityTargetOptions: container.antigravityAvailableTargets(),
                initialAntigravityTarget: popover.antigravitySignInTarget,
                expectedAntigravityEmail: popover.antigravityExpectedEmail,
                signingInAgainTo: popover.signingInAgainProviderID.flatMap(container.accounts.account(cardID:)),
                signingInAgainRemote: remoteReauth,
                onRemoteAntigravityFinished: {
                    await container.remoteAntigravity.discover(forced: true)
                    container.syncAccounts()
                    await container.refreshLimits()
                },
                fetch: container.signIns.fetch
            ))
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
