import SwiftUI

enum PanelMetrics {
    static let width: CGFloat = 340
    static let margin: CGFloat = 12
    static let sectionSpacing: CGFloat = 14
    static var controlRowPadding: CGFloat { scaled(9) }

    #if os(iOS) && !WIDGETS
    /// An iPhone is held closer than a Mac's screen but touched with a finger, so the panel's sizes grow a
    /// little there, and further with the user's text size as far as the rows' columns still fit.
    static func scaled(_ size: CGFloat) -> CGFloat {
        let chosen = UIFontMetrics.default.scaledValue(for: 100, compatibleWith: UITraitCollection.current) / 100
        return (size * 1.17 * min(max(chosen, 0.9), 1.25) * 2).rounded() / 2
    }
    #else
    static func scaled(_ size: CGFloat) -> CGFloat { size }
    #endif
}

extension Font {
    /// The system font at one of the panel's sizes.
    static func panel(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: PanelMetrics.scaled(size), weight: weight, design: design)
    }
}
