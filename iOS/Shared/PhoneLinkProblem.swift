import SwiftUI

extension PhoneLink {
    /// The Mac's name, without its network's.
    var name: String { host?.split(separator: ".").first.map(String.init) ?? "" }

    /// What the user should know about the link, or nil while it works.
    var problem: String? {
        switch state {
        case .idle, .connected: nil
        case .withoutLimits: String(localized: "\(name) shares only its stats")
        case .unreachable:
            fetchedAt.map { String(localized: "\(name) last answered \($0.formatted(.relative(presentation: .named)))") }
                ?? String(localized: "Can’t reach \(name)")
        case .refused: String(localized: "\(name) uses another Tailscale account")
        case .incompatible: String(localized: "Update SlopUsage on \(name)")
        }
    }
}
