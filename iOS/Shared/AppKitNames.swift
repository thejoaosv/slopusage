import SwiftUI
import UIKit

// The Mac app's views name AppKit's colors, fonts and images. These give the same names their iOS meaning.
typealias NSColor = UIColor
typealias NSFont = UIFont
typealias NSImage = UIImage

extension Color {
    init(nsColor color: UIColor) { self.init(uiColor: color) }
}

extension Image {
    init(nsImage image: UIImage) { self.init(uiImage: image) }
}

extension UIColor {
    static var windowBackgroundColor: UIColor { .systemGroupedBackground }
    static var textBackgroundColor: UIColor { .secondarySystemGroupedBackground }
    static var tertiaryLabelColor: UIColor { .tertiaryLabel }
}

extension View {
    func onExitCommand(perform action: (() -> Void)?) -> some View { self }

    /// Tooltips need a pointer. VoiceOver reads what they say.
    @ViewBuilder
    func hoverTooltip(_ text: String?) -> some View {
        if let text { accessibilityHint(text) } else { self }
    }
}

/// Opens links the way the Mac's workspace does.
@MainActor
final class NSWorkspace {
    static let shared = NSWorkspace()

    @discardableResult
    func open(_ url: URL) -> Bool {
        #if !WIDGETS
        UIApplication.shared.open(url)
        #endif
        return true
    }
}

/// Stands in for the Mac's checkbox with the circle iOS lists select with. Switches don't fit the rows it stands in.
struct CheckboxToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                    .font(.panel(size: 17))
                    .foregroundStyle(configuration.isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                configuration.label
            }
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

extension ToggleStyle where Self == CheckboxToggleStyle {
    static var checkbox: CheckboxToggleStyle { CheckboxToggleStyle() }
}
