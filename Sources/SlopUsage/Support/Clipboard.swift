#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

@MainActor
enum Clipboard {
    /// The Mac copies its pictures. An iPhone opens the share sheet, which also copies.
    #if os(macOS)
    static let pictureSymbol = "doc.on.doc"
    #else
    static let pictureSymbol = "square.and.arrow.up"
    #endif

    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}
