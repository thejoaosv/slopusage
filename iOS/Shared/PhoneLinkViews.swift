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

    /// A Mac that is off is nothing to fix: everything it last said is still here.
    fileprivate var problemStyle: AnyShapeStyle { state == .unreachable ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.notice) }
}

/// The footer's first line: the Mac the iPhone is linked to, or the app's version.
struct PhoneLinkStatus: View {
    @Environment(PhoneLink.self) private var link

    var body: some View {
        if let problem = link.problem {
            Text(verbatim: problem)
                .foregroundStyle(link.problemStyle)
        } else if link.host != nil {
            Text(verbatim: link.name)
        } else {
            Text("SlopUsage \(AppInfo.version)")
        }
    }
}

/// Machines' first card: the Mac this iPhone is linked to.
struct PhoneLinkCard: View {
    let signIns: SignInSharing
    @Environment(PhoneLink.self) private var link
    @Environment(PopoverState.self) private var popover

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(spacing: 0) {
                if link.host != nil {
                    linked
                } else {
                    Button { popover.isConnecting = true } label: {
                        Text("Connect Your Mac…")
                            .foregroundStyle(.tint)
                            .actionRowLabel()
                    }
                    .buttonStyle(.plain)
                }
            }
            .cardSurface()
            Text(note)
                .font(.panel(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
        }
    }

    private var linked: some View {
        HStack(spacing: 10) {
            Image(systemName: "link")
                .font(.panel(size: 14))
                .foregroundStyle(.secondary)
                .frame(width: PanelMetrics.scaled(20))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: link.name)
                Group {
                    if signIns.state == .waiting {
                        Text("Approve this iPhone in Settings → Machines on \(link.name)")
                    } else if let problem = link.problem ?? signIns.problem {
                        Text(verbatim: problem).foregroundStyle(link.problemStyle)
                    } else if let fetchedAt = link.fetchedAt {
                        Text("Updated \(fetchedAt, format: .relative(presentation: .named))").foregroundStyle(.secondary)
                    }
                }
                .font(.panel(size: 11))
            }
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Disconnect", role: .destructive) { link.disconnect() }
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, PanelMetrics.controlRowPadding)
    }

    private var note: LocalizedStringKey {
        link.state == .withoutLimits
            ? "To see its limits here too, turn on Share Sign-Ins on that Mac, in Settings → Machines."
            : "Your accounts and the stats of all your computers show here, over Tailscale. Limits work with your computers off."
    }
}
