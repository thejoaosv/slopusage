import SwiftUI

struct AccountListRow<Grip: View>: View {
    let provider: Provider
    var subtitle: String? = nil
    var hasProblem = false
    @ViewBuilder var grip: Grip
    var onOpen: () -> Void = {}

    var body: some View {
        AccountsPageRow(icon: provider.icon, openLabel: "Open \(provider.fullName)", onOpen: onOpen) {
            grip
        } title: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(provider.displayName)
                        .foregroundStyle(provider.isEnabled ? .primary : .secondary)
                        .layoutPriority(1)
                    if let accountLabel = provider.labelBesideName {
                        Text(accountLabel)
                            .foregroundStyle(.secondary)
                            .concealingAccountName(of: provider)
                    }
                    if !provider.isEnabled {
                        Text("Disabled")
                            .font(.panel(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Theme.controlFill, in: Capsule())
                    }
                }
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(.panel(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            if hasProblem {
                Spacer(minLength: 4)
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.panel(size: 11))
                    .foregroundStyle(Theme.notice)
                    .accessibilityLabel("Needs Attention")
            }
        }
    }
}

/// A row in Accounts that opens a page: an optional grip, a mark, the title, and a chevron.
struct AccountsPageRow<Grip: View, Title: View>: View {
    let icon: String
    let openLabel: LocalizedStringKey
    let onOpen: () -> Void
    @ViewBuilder var grip: Grip
    @ViewBuilder var title: Title

    var body: some View {
        HStack(spacing: 10) {
            grip

            HStack(spacing: 8) {
                ProviderIcon(id: icon, side: 18)
                title
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: PanelMetrics.scaled(22), alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { onOpen() }

            Button(action: onOpen) {
                Image(systemName: "chevron.right")
                    .font(.panel(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: PanelMetrics.scaled(16), height: PanelMetrics.scaled(16))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(openLabel)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, PanelMetrics.controlRowPadding)
    }
}

struct ReorderGrip: View {
    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(.panel(size: 12, weight: .semibold))
            .foregroundStyle(.tertiary)
            .frame(width: PanelMetrics.scaled(16), height: PanelMetrics.scaled(22))
            .contentShape(Rectangle())
    }
}
