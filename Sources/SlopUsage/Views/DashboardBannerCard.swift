import SwiftUI

struct DashboardBannerCard<Action: View>: View {
    let symbol: String
    let title: Text
    let message: Text
    let action: Action

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.panel(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: PanelMetrics.scaled(20), height: PanelMetrics.scaled(20))

            VStack(alignment: .leading, spacing: 4) {
                title
                    .font(.subheadline.weight(.semibold))
                message
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                action
                    .controlSize(.small)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .cardSurface()
    }
}
