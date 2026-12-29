import SwiftUI

struct UpdateBannerCard: View {
    @Environment(UpdaterController.self) private var updater
    @Environment(AppContainer.self) private var container
    @Environment(PopoverState.self) private var popover
    let version: String

    var body: some View {
        DashboardBannerCard(
            symbol: "arrow.down.circle",
            title: Text("Update Available"),
            message: Text("SlopUsage \(version) is ready to download."),
            action: Button(updatesMachines ? "Update All Machines" : "Install Update") {
                if updatesMachines {
                    popover.toggle(.machines)
                    Task { await container.machineUpdates.updateAll() }
                } else {
                    updater.checkForUpdates()
                }
            },
            dismiss: { withAnimation(Motion.spring) { updater.closeBanner() } }
        )
        .task { await container.machineUpdates.check() }
    }

    private var updatesMachines: Bool { !container.machineUpdates.outdated.isEmpty }
}

struct DashboardBannerCard<Action: View>: View {
    let symbol: String
    let title: Text
    let message: Text
    let action: Action
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)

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

            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(12)
        .cardSurface()
    }
}
