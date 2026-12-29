import Foundation

extension StatsTimeRange {
    var label: String {
        switch self {
        case .allTime: String(localized: "All Time")
        case .days30: String(localized: "30d")
        case .days7: String(localized: "7d")
        case .today: String(localized: "Today")
        }
    }
}

extension StatsMetricFocus {
    var label: String {
        switch self {
        case .spend: String(localized: "Cost")
        case .tokens: String(localized: "Tokens")
        }
    }
}

extension StatsProvider {
    /// Maps a SlopUsage account's `ProviderKind` to its `StatsProvider`, when applicable.
    init?(providerKind: ProviderKind) {
        switch providerKind {
        case .claude: self = .claude
        case .codex: self = .codex
        case .cursor: self = .cursor
        case .copilot: self = .copilot
        case .opencodeGo: self = .opencode
        case .antigravity: self = .antigravity
        case .muse: self = .muse
        case .grok: self = .grok
        case .openrouter: self = .openrouter
        case .capy: self = .capy
        case .ollama: self = .ollama
        case .amp, .devin, .vercel, .zai: return nil
        }
    }
}

extension Machine {
    var stateLabel: String {
        switch state {
        case .ready: String(localized: "Connected")
        case .counting: String(localized: "Counting…")
        case .notSetUp: String(localized: "Not Set Up")
        case .refused: String(localized: "Needs Your Tailscale Login")
        case .incompatible: String(localized: "Needs an Update")
        case .offline:
            if usage != nil, let updatedAt {
                String(localized: "Offline, counted up to \(updatedAt.formatted(date: .abbreviated, time: .shortened))")
            } else {
                String(localized: "Offline")
            }
        }
    }
}
