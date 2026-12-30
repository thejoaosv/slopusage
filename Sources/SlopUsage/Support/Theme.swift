import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

enum Theme {
    static let iconGray = AnyShapeStyle(.secondary)

    static func severityColor(_ severity: WidgetData.MeterSeverity) -> Color {
        switch severity {
        case .normal: return Color(nsColor: .systemBlue)
        case .warning: return Color(nsColor: .systemOrange)
        case .critical: return Color(nsColor: .systemRed)
        }
    }

    /// The severity colors darkened enough to read as small text on a light panel.
    static func severityTextColor(_ severity: WidgetData.MeterSeverity) -> Color {
        switch severity {
        case .normal: severityColor(.normal)
        case .warning: adaptive(light: NSColor(red: 0.7, green: 0.37, blue: 0, alpha: 1), dark: .systemOrange)
        case .critical: adaptive(light: NSColor(red: 0.84, green: 0, blue: 0.08, alpha: 1), dark: .systemRed)
        }
    }

    static let notice = AnyShapeStyle(severityColor(.warning))

    static let positive = AnyShapeStyle(severityColor(.normal))

    /// The same system colours Settings' grouped `Form` uses, so every screen matches it.
    static let panelBody = Color(nsColor: .windowBackgroundColor)
    #if os(macOS)
    static let cardFill = Color(nsColor: .quaternarySystemFill)
    #else
    /// Translucent cards that sit cleanly over the iOS olive/sage backdrop gradient.
    static let cardFill = adaptive(
        light: UIColor(white: 1.0, alpha: 0.78),
        dark: UIColor(red: 0.13, green: 0.14, blue: 0.11, alpha: 0.76)
    )

    /// Ambient SlopUsage gradient background (dark olive-charcoal / light warm lime-sage).
    static var appBackground: some View {
        LinearGradient(
            colors: [
                adaptive(
                    light: UIColor(red: 0.816, green: 0.867, blue: 0.514, alpha: 1),
                    dark: UIColor(red: 0.165, green: 0.184, blue: 0.094, alpha: 1)
                ),
                adaptive(
                    light: UIColor(red: 0.863, green: 0.906, blue: 0.651, alpha: 1),
                    dark: UIColor(red: 0.122, green: 0.137, blue: 0.075, alpha: 1)
                ),
                adaptive(
                    light: UIColor(red: 0.933, green: 0.945, blue: 0.831, alpha: 1),
                    dark: UIColor(red: 0.078, green: 0.082, blue: 0.059, alpha: 1)
                ),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }
    #endif
    static let hairline = adaptive(light: NSColor(white: 0, alpha: 0.05), dark: NSColor(white: 1, alpha: 0.06))
    static let meterTrack = adaptive(light: NSColor(white: 0, alpha: 0.09), dark: NSColor(white: 1, alpha: 0.12))
    static let paceMark = Color.primary.opacity(0.55)
    static let skeleton = adaptive(light: NSColor(white: 0, alpha: 0.075), dark: NSColor(white: 1, alpha: 0.086))

    static let controlFill = adaptive(light: NSColor(white: 0, alpha: 0.06), dark: NSColor(white: 1, alpha: 0.1))
    static let segmentThumb = adaptive(light: .white, dark: NSColor(white: 1, alpha: 0.18))

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
        #else
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
        #endif
    }

    #if os(iOS) && !WIDGETS
    static let cardCornerRadius: CGFloat = 24
    #else
    static let cardCornerRadius: CGFloat = 12
    #endif

    static var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
    }
}

extension View {
    func cardSurface() -> some View {
        modifier(CardSurfaceModifier())
    }

    /// The floating controls' surface: Liquid Glass, or a flat fill before macOS 26. Cards stay flat, since
    /// glass on glass muddies both.
    @ViewBuilder
    func glassControl(in shape: some Shape, tint: Color? = nil) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular.tint(tint).interactive(), in: shape)
        } else {
            background(tint ?? Theme.controlFill, in: shape)
        }
    }

    func liftedRowSurface() -> some View {
        cardSurface()
            .overlay { Theme.cardShape.strokeBorder(.separator, lineWidth: 0.5) }
    }

    /// A grouped form laid out inline in a sheet or a popover screen: sized to its rows instead of
    /// scrolling, and without the extra vertical margin the form adds around itself when it fills a
    /// window.
    func inlineGroupedForm() -> some View {
        #if os(iOS)
        // An iPhone's grouped form is a list: it takes the space left between the header and the buttons.
        formStyle(.grouped)
            .contentMargins(.top, 8, for: .scrollContent)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #else
        formStyle(.grouped)
            .scrollDisabled(true)
            .scrollContentBackground(.hidden)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, -16)
        #endif
    }

    /// Names a form's field. On a Mac the field shows its own title; on an iPhone the prompt takes its place.
    @ViewBuilder
    func fieldLabel(_ title: LocalizedStringKey) -> some View {
        #if os(iOS)
        LabeledContent(title) { self }
        #else
        self
        #endif
    }
}

#if os(macOS)
/// What the panel's content sits on: Liquid Glass that lets a little of the screen through, washed with
/// the panel's color so text stays readable. It is solid with Reduce Transparency on, and before macOS 27,
/// where the top bar hides what scrolls under it behind that same solid color.
struct PanelBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if #available(macOS 27, *), !reduceTransparency {
            // Glass tint alone leaves text hard to read over a busy screen, so wash it with the panel's color.
            Theme.panelBody.opacity(0.7)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: MenuBarPanel.cornerRadius, style: .continuous))
        } else {
            Theme.panelBody
        }
    }
}
#endif

private struct CardSurfaceModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.background {
            Theme.cardShape
                .fill(Theme.cardFill)
                .overlay { Theme.cardShape.strokeBorder(Theme.hairline, lineWidth: 0.5) }
        }
    }
}
