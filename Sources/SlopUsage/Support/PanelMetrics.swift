import SwiftUI

enum PanelMetrics {
    static let width: CGFloat = 340
    #if os(iOS) && !WIDGETS
    static let margin: CGFloat = 16
    static let sectionSpacing: CGFloat = 24
    #else
    static let margin: CGFloat = 12
    static let sectionSpacing: CGFloat = 14
    #endif
    static var controlRowPadding: CGFloat { scaled(9) }

    #if os(iOS) && !WIDGETS
    /// The Mac's 13-point text becomes an iPhone's 17-point body, and grows from there with the user's text
    /// size as far as the cards still fit.
    static func scaled(_ size: CGFloat) -> CGFloat {
        let chosen = UIFontMetrics.default.scaledValue(for: 100, compatibleWith: UITraitCollection.current) / 100
        return (size * 1.3 * min(max(chosen, 0.85), 1.2) * 2).rounded() / 2
    }

    /// A detail's width, which also has to fit the narrowest iPhone.
    static func popoverWidth(_ width: CGFloat) -> CGFloat { min(scaled(width), 340) }
    #else
    static func scaled(_ size: CGFloat) -> CGFloat { size }
    static func popoverWidth(_ width: CGFloat) -> CGFloat { width }
    #endif
}

extension Font {
    /// The system font at one of the panel's sizes.
    static func panel(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: PanelMetrics.scaled(size), weight: weight, design: design)
    }
}
