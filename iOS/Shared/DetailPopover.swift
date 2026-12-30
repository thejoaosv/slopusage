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
        sheet(isPresented: Binding(get: { hover.isPresented }, set: { if !$0 { hover.dismiss() } })) {
            DetailSheet(content: detail)
        }
    }
}

/// A detail in a sheet as tall as it is, which scrolls once that is more than the screen.
private struct DetailSheet<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var height: CGFloat = 320

    var body: some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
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
