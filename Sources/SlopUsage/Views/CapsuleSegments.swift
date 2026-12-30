import SwiftUI

/// A row of choices on a capsule track, with a glass thumb that slides to the chosen one.
struct CapsuleSegments<Value: Hashable>: View {
    let options: [(value: Value, label: String)]
    @Binding var selection: Value
    var height: CGFloat = 28
    var fontSize: CGFloat = 13
    var segmentWidth: CGFloat?
    /// Picks a segment as the mouse goes down and moves the thumb there at once, like a native tab.
    var selectsOnPress = false

    @Environment(\.reduceAnimations) private var reduceAnimations

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { segment($0.value, label: $0.label) }
        }
        .background {
            GeometryReader { track in
                if let index = options.firstIndex(where: { $0.value == selection }) {
                    let width = track.size.width / CGFloat(options.count)
                    thumb
                        .frame(width: width)
                        .offset(x: width * CGFloat(index))
                }
            }
        }
        .padding(2)
        .frame(height: PanelMetrics.scaled(height))
        .background(Theme.controlFill, in: Capsule())
        .animation(reduceAnimations || selectsOnPress ? nil : Motion.navigation, value: selection)
    }

    /// One thumb that moves, so its glass slides instead of cross-fading between segments.
    @ViewBuilder
    private var thumb: some View {
        if #available(macOS 26, *) {
            Capsule().fill(Theme.segmentThumb).glassEffect(.regular, in: Capsule())
        } else {
            Capsule()
                .fill(Theme.segmentThumb)
                .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
                .overlay { Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5) }
        }
    }

    private func segment(_ value: Value, label: String) -> some View {
        let isSelected = selection == value
        return Button {
            selection = value
        } label: {
            Text(label)
                .font(.panel(size: fontSize, weight: isSelected ? .medium : .regular))
                .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(width: segmentWidth.map(PanelMetrics.scaled))
                .frame(maxWidth: segmentWidth == nil ? .infinity : nil, maxHeight: .infinity)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in
            if selectsOnPress, !isSelected { selection = value }
        })
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
