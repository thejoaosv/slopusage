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
