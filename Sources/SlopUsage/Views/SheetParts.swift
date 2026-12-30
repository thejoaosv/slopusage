import SwiftUI

// What the steps of Add Account share.

struct SheetHeader: View {
    let provider: ProviderKind?
    var icon: String?
    let title: String
    let message: String
    var link: Link<Text>?

    #if os(iOS)
    private let alignment = HorizontalAlignment.center
    private let iconSide: CGFloat = 48
    private let titleFont = Font.title2.bold()
    #else
    private let alignment = HorizontalAlignment.leading
    private let iconSide: CGFloat = 32
    private let titleFont = Font.headline
    #endif

    var body: some View {
        VStack(alignment: alignment, spacing: 4) {
            if let icon = icon ?? provider?.rawValue {
                ProviderIcon(id: icon, side: iconSide, inset: 0.04)
                    .padding(.bottom, 8)
            }
            Text(title)
                .font(titleFont)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let link {
                link
                    .font(.subheadline)
                    .padding(.top, 2)
            }
        }
        .multilineTextAlignment(alignment == .center ? .center : .leading)
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
        .padding([.horizontal, .top], 20)
        .padding(.bottom, 14)
    }
}

struct SheetAction {
    let title: String
    var isDisabled = false
    var shortcut: KeyboardShortcut?
    let action: () -> Void
}

struct SheetButtons: View {
    let secondary: SheetAction
    let primary: SheetAction

    var body: some View {
        #if os(iOS)
        VStack(spacing: 12) {
            button(primary, shortcut: primary.shortcut ?? .defaultAction)
                .buttonStyle(.borderedProminent)
            // The toolbar has Cancel.
            if secondary.shortcut != .cancelAction {
                button(secondary, shortcut: secondary.shortcut)
                    .buttonStyle(.bordered)
            }
        }
        .controlSize(.large)
        .buttonBorderShape(.capsule)
        .padding([.horizontal, .top], 20)
        #else
        HStack {
            button(secondary, shortcut: secondary.shortcut)
                .buttonStyle(.bordered)
            button(primary, shortcut: primary.shortcut ?? .defaultAction)
                .buttonStyle(.borderedProminent)
        }
        .padding([.horizontal, .top], 20)
        #endif
    }

    private func button(_ action: SheetAction, shortcut: KeyboardShortcut?) -> some View {
        Button(action: action.action) {
            Text(action.title).frame(maxWidth: .infinity)
        }
        .keyboardShortcut(shortcut)
        .disabled(action.isDisabled)
    }
}

struct ErrorText: View {
    let message: String
    var alignment: Alignment = .leading

    init(_ message: String, alignment: Alignment = .leading) {
        self.message = message
        self.alignment = alignment
    }

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.red)
            .multilineTextAlignment(alignment == .center ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: alignment)
    }
}
