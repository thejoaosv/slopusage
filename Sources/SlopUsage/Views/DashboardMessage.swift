import SwiftUI

/// What the dashboard says when it has nothing to list.
struct DashboardMessage: View {
    let text: LocalizedStringKey

    static var everythingHidden: DashboardMessage { DashboardMessage(text: "Everything is hidden. Choose Customize in All Usage to choose what shows.") }

    var body: some View {
        Text(text)
            .font(.panel(size: 12))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 22)
    }
}
