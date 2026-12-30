import SwiftUI

/// A row's detail popover. On the Mac resting the pointer opens it too; here a tap does.
@MainActor
@Observable
final class HoverPopoverState {
    private(set) var isPresented = false
    let overInline = false
    var openedExplicitly: Bool { isPresented }

    func openDetails() { isPresented = true }
    func dismiss() { isPresented = false }
    func setPinned(_ active: Bool) {}
    func resetPressed() {}
}

extension View {
    func hoverDetail<Detail: View>(_ hover: HoverPopoverState, @ViewBuilder detail: @escaping () -> Detail) -> some View {
        popover(isPresented: Binding(get: { hover.isPresented }, set: { if !$0 { hover.dismiss() } }), arrowEdge: .top) {
            detail()
                .presentationCompactAdaptation(.popover)
                .presentationBackground(.regularMaterial)
        }
    }
}

/// A page that scrolls under the bars set above and below it.
struct PopoverScrollView<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.vertical) { content }
            .scrollIndicators(.never)
            .scrollDismissesKeyboard(.interactively)
    }
}

@MainActor
enum Haptics {
    static func snap() { UISelectionFeedbackGenerator().selectionChanged() }
}
