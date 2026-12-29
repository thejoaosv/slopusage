import AppKit
import Combine
import Foundation
import Observation
import Sparkle

/// Wraps Sparkle's standard updater so the rest of the app stays Sparkle-agnostic.
///
/// The updater starts whenever the app runs from a packaged bundle that declares a `SUFeedURL`. Only the
/// signed release build bakes one in, so the Settings "Updates" controls work there alone. A bare
/// `swift run` and the in-place dev build ship no feed, leaving the updater dormant and the controls
/// disabled. See `docs/updates.md` for the user-facing behavior.
///
/// It is also both of Sparkle's delegates. `SPUUpdaterDelegate` is main-actor isolated in Sparkle;
/// `SPUStandardUserDriverDelegate` is nonisolated, so its methods are `nonisolated` here and assume the
/// main actor, which Sparkle calls them on.
@MainActor
@Observable
final class UpdaterController: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    private static let betaChannelDefaultsKey = "betaUpdatesEnabled"

    private var updater: SPUUpdater?
    private var driver: UserDriver?
    private var canCheckObservation: AnyCancellable?
    @ObservationIgnored private var installFailed: ((String) -> Void)?
    /// The version whose banner the user closed. A newer one shows again.
    @ObservationIgnored private var closedVersion: String?

    var isActive = false
    var canCheckForUpdates = false
    var availableUpdateVersion: String?

    var betaChannelEnabled: Bool {
        didSet {
            UserDefaults.standard.set(betaChannelEnabled, forKey: Self.betaChannelDefaultsKey)
            updater?.resetUpdateCycle()
            AppLog.info(.updates, "channel set to \(self.betaChannelEnabled ? "early access" : "stable")")
        }
    }

    var automaticallyChecksForUpdates: Bool {
        get { updater?.automaticallyChecksForUpdates ?? false }
        set { updater?.automaticallyChecksForUpdates = newValue }
    }

    override init() {
        self.betaChannelEnabled = UserDefaults.standard.bool(forKey: Self.betaChannelDefaultsKey)
        super.init()
    }

    func start() {
        guard updater == nil else { return }
        guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else {
            AppLog.info(.updates, "disabled: no SUFeedURL (unbundled or dev build)")
            return
        }
        let driver = UserDriver(hostBundle: .main, delegate: self)
        driver.foundInBackground = { [weak self] in self?.offer($0) }
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        do {
            try updater.start()
        } catch {
            AppLog.error(.updates, "updater didn't start: \(error.logDescription)")
            return
        }
        self.driver = driver
        self.updater = updater
        isActive = true
        canCheckForUpdates = updater.canCheckForUpdates
        canCheckObservation = updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                MainActor.assumeIsolated { self?.canCheckForUpdates = value }
            }
        AppLog.info(.updates, "started (feed present)")
    }

    func checkForUpdates() {
        guard let updater else { return }
        // Sparkle 2.9.4 also activates dockless apps with `ignoringOtherApps`, but promote SlopUsage
        // before handing control over so the activation-policy transition cannot leave Sparkle's
        // checking window behind the currently active app. The next-runloop handoff mirrors the
        // workaround verified in sparkle-project/Sparkle#2889.
        bringToFront(reason: "user initiated check")
        DispatchQueue.main.async {
            updater.checkForUpdates()
        }
    }

    /// Installs the newest version and restarts the app without asking, for Update All and for another of
    /// the user's machines. False when this copy can't update itself. `onFailure` gets why it stopped.
    @discardableResult
    func installNow(onFailure: @escaping (String) -> Void = { _ in }) -> Bool {
        guard let updater, let driver else { return false }
        AppLog.info(.updates, "installing the newest version without asking")
        installFailed = onFailure
        // Sparkle checks for nothing else while its window waits for an answer.
        if !driver.installWithoutAsking() { updater.checkForUpdatesInBackground() }
        return true
    }

    /// Shows the banner for an update a scheduled check found.
    func offer(_ version: String) {
        guard version != closedVersion else { return }
        availableUpdateVersion = version
        AppLog.info(.updates, "scheduled check found \(version); showing in-app banner")
    }

    func closeBanner() {
        closedVersion = availableUpdateVersion
        availableUpdateVersion = nil
    }

    /// The app runs as an accessory (no Dock icon), so Sparkle's update window would open behind
    /// everything and without focus. Become a regular app while the update UI is on screen.
    /// `NSApplication.activate()` is unreliable when another app is active (sparkle-project/Sparkle#2889),
    /// so this deliberately uses the older API that ignores the current foreground app.
    private func bringToFront(reason: String) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        AppLog.info(.updates, "foreground updater (reason=\(reason))")
    }

    /// Stable channel is the default (every user). Returning `["beta"]` additionally opts a user into
    /// pre-release items tagged `<sparkle:channel>beta</sparkle:channel>`; Sparkle always includes the
    /// default channel regardless, so stable users are never starved of stable releases.
    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        betaChannelEnabled ? ["beta"] : []
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        let channel = betaChannelEnabled ? "early access" : "stable"
        driver?.asksAgain()
        if let installFailed {
            self.installFailed = nil
            let isMissing = error.map { ($0 as NSError).code == Int(SUError.noUpdateError.rawValue) } ?? true
            installFailed(isMissing
                ? String(localized: "The update isn’t ready for this Mac yet. Try again in a few minutes.")
                : error!.localizedDescription)
        }
        guard let error else {
            AppLog.info(.updates, "check finished (channel=\(channel), no error)")
            return
        }
        let code = (error as NSError).code
        if code == Int(SUError.noUpdateError.rawValue) {
            availableUpdateVersion = nil
            AppLog.info(.updates, "check finished (channel=\(channel), no update available)")
        } else if code == Int(SUError.installationCanceledError.rawValue) {
            AppLog.info(.updates, "check finished (channel=\(channel), user canceled)")
        } else {
            AppLog.warn(.updates, "check/download failed: \(error.logDescription)")
        }
    }

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        MainActor.assumeIsolated {
            bringToFront(reason: "Sparkle will show update")
        }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated {
            availableUpdateVersion = nil
        }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated {
            NSApp.setActivationPolicy(.accessory)
            AppLog.info(.updates, "finish updater presentation")
        }
    }
}

/// Sparkle's own windows, except that the user may have already said yes, and that an update a scheduled
/// check found only shows the banner: for a dockless app macOS would put Sparkle's window behind everything.
private final class UserDriver: SPUStandardUserDriver {
    var foundInBackground: (String) -> Void = { _ in }
    private var installsWithoutAsking = false
    /// Answers the update Sparkle found, until someone does.
    private var answer: ((SPUUserUpdateChoice) -> Void)?

    /// Installs the found update, or the next one that is found. False when there is none yet.
    func installWithoutAsking() -> Bool {
        installsWithoutAsking = true
        guard let answer else { return false }
        answer(.install)
        return true
    }

    func asksAgain() {
        installsWithoutAsking = false
        answer = nil
    }

    override func showUpdateFound(
        with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        // Sparkle accepts one answer only.
        answer = { [weak self] choice in
            guard let self, answer != nil else { return }
            answer = nil
            reply(choice)
        }
        if installsWithoutAsking {
            answer?(.install)
        } else if !state.userInitiated {
            foundInBackground(appcastItem.displayVersionString)
            // Sparkle checks for nothing newer until it has an answer. Installing starts with a new check.
            answer?(.dismiss)
        } else {
            super.showUpdateFound(with: appcastItem, state: state) { [weak self] in self?.answer?($0) }
        }
    }

    override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if installsWithoutAsking { reply(.install) } else { super.showReady(toInstallAndRelaunch: reply) }
    }
}
