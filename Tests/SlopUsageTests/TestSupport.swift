import AppKit
import SwiftUI
import Vision
import XCTest
@testable import SlopUsage

/// Plays the browser's part of a loopback sign-in: calls the authorize URL's redirect with its state and a
/// fake code, and returns the status the app's callback server answered with.
func completeLoopbackCallback(_ authorizeURL: URL) async -> Int? {
    guard
        let items = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)?.queryItems,
        let redirect = items.first(where: { $0.name == "redirect_uri" })?.value,
        let state = items.first(where: { $0.name == "state" })?.value,
        var callback = URLComponents(string: redirect)
    else { return nil }
    callback.host = "127.0.0.1"
    callback.queryItems = [
        URLQueryItem(name: "code", value: "fake-authorization-code"),
        URLQueryItem(name: "state", value: state)
    ]
    guard let url = callback.url else { return nil }
    do {
        let (_, response) = try await URLSession.shared.data(from: url)
        return (response as? HTTPURLResponse)?.statusCode
    } catch {
        return nil
    }
}

extension LoginPrompt {
    var browserURL: URL? {
        guard case .browser(let url, _) = self else { return nil }
        return url
    }

    var deviceCode: (userCode: String, verificationURL: URL)? {
        guard case .deviceCode(let userCode, let verificationURL) = self else { return nil }
        return (userCode, verificationURL)
    }
}

/// A sign-in that shows `prompt`, when it has one, and then answers with `finish`.
struct StubLogin: ProviderLogin {
    var prompt: LoginPrompt?
    let finish: @Sendable (AsyncStream<String>) async throws -> (label: String, credential: AccountCredential)

    init(prompt: LoginPrompt? = nil, finish: @escaping @Sendable (AsyncStream<String>) async throws -> (label: String, credential: AccountCredential)) {
        self.prompt = prompt
        self.finish = finish
    }

    func login(prompt show: @Sendable (LoginPrompt) async -> Void, pastedCode: AsyncStream<String>) async throws -> (label: String, credential: AccountCredential) {
        if let prompt { await show(prompt) }
        return try await finish(pastedCode)
    }
}

extension AppContainer {
    static func forTesting(
        accounts: AccountStore,
        defaults: UserDefaults,
        http: any HTTPClient = URLSessionHTTPClient()
    ) -> AppContainer {
        AppContainer(
            accounts: accounts,
            defaults: defaults,
            http: http
        )
    }
}

@MainActor
func scrollViews(in view: NSView) -> [NSScrollView] {
    [view as? NSScrollView].compactMap { $0 } + view.subviews.flatMap(scrollViews)
}

struct HostedPopover {
    let panel: QuietMenuBarPanel
    let host: NSView
    let popover: PopoverState
    let defaults: UserDefaults
    let dataStore: WidgetDataStore
    let accounts: AccountStore

    @MainActor
    func open() {
        popover.show(dashboardTab: .preferred(in: defaults))
        host.layoutSubtreeIfNeeded()
    }
}

extension QuietWindowTestCase {
    /// The popover as `StatusItemController` hosts it, on its dashboard, one Claude account of two rows
    /// per label, in an offscreen panel. Motion is on whatever the Mac's Reduce Motion setting (the CI
    /// runner image turns it on), since the tests watch the slide and the morph. The caller installs a
    /// height bridge on `MenuBarPopover`, cleared when the test ends, and then calls `open()`.
    func hostPopover(accounts labels: [String]) async throws -> HostedPopover {
        let defaults = isolatedDefaults()
        let container = makeContainer(defaults: defaults)
        let ids = try labels.map { try container.accounts.add(kind: .claude, label: $0, credential: .apiKey("key")).cardID }
        try await waitUntil { container.layout.displayGroups.count >= ids.count }
        XCTAssertEqual(container.layout.displayGroups.count, ids.count, "the accounts never reached the dashboard")
        for id in ids {
            container.dataStore.snapshots[id] = ProviderSnapshot(
                providerID: id, displayName: "Claude", plan: "Ultra",
                lines: ["Session", "Weekly"].map {
                    .progress(label: $0, used: 30, limit: 100, format: .percent, resetsAt: Date().addingTimeInterval(3600), periodDurationMs: 5 * 3_600_000)
                }
            )
        }
        defaults.set(DashboardTab.allUsage.rawValue, forKey: DashboardTab.defaultKey)
        let hosting = NSHostingView(rootView: AnyView(
            DashboardView()
                .defaultAppStorage(defaults)
                .environment(\.reduceAnimations, false)
                .slopUsageEnvironment(container, updater: UpdaterController())
                .environment(\.colorScheme, .light)
        ))
        let panel = QuietMenuBarPanel(contentRect: NSRect(x: 0, y: 0, width: PanelMetrics.width, height: PanelHeightController.defaultHeight))
        panel.appearance = NSAppearance(named: .aqua)
        panel.host(hosting)
        addTeardownBlock {
            MenuBarPopover.applyHeight = nil
            MenuBarPopover.clampHeight = nil
        }
        QuietTestProcess.show(panel, in: self)
        return HostedPopover(panel: panel, host: hosting, popover: container.popover, defaults: defaults, dataStore: container.dataStore, accounts: container.accounts)
    }
}

/// The lines Vision reads in an image. Accurate recognition throws `nilError` on a virtual Mac, such
/// as an Amp Mac satellite, so there the tests read with fast recognition instead.
func recognizedLines(in image: CGImage, usesLanguageCorrection: Bool = true) throws -> [String] {
    func read(_ level: VNRequestTextRecognitionLevel) throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = usesLanguageCorrection
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }
    do {
        return try read(.accurate)
    } catch {
        return try read(.fast)
    }
}

extension XCTestCase {
    /// An app container over an empty account store, both on one defaults suite.
    @MainActor
    func makeContainer(defaults: UserDefaults? = nil) -> AppContainer {
        let defaults = defaults ?? isolatedDefaults()
        let accounts = AccountStore(defaults: defaults, vault: InMemoryCredentialVault(), hubKeys: InMemoryHubKeyVault())
        return .forTesting(accounts: accounts, defaults: defaults)
    }
}
