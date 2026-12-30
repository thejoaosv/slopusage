import SwiftUI

/// A row of All Usage in Customize: a checkbox that shows or hides it, and a grip.
struct CustomizeRow<Grip: View>: View {
    let line: DashboardLine
    @Binding var isShown: Bool
    @ViewBuilder var grip: () -> Grip

    var body: some View {
        HStack(spacing: DashboardGrid.columnGap) {
            Toggle(isOn: $isShown) {
                Text(line.data.title)
                    .font(DashboardMetricRow.font)
                    .foregroundStyle(isShown ? .primary : .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: DashboardGrid.customizeRowHeight)
                    .contentShape(Rectangle())
            }
            .toggleStyle(.checkbox)
            grip().accessibilityHidden(true)
        }
        .lineLimit(1)
        .contentShape(Rectangle())
    }
}

extension View {
    @ViewBuilder
    func reorderActions(_ id: String, among ids: [String], move: @escaping (String) -> Bool) -> some View {
        if ids.count > 1, let index = ids.firstIndex(of: id) {
            accessibilityElement(children: .combine)
                .accessibilityActions {
                    if index > 0 {
                        Button("Move Up") { _ = move(ids[index - 1]) }
                    }
                    if index + 1 < ids.count {
                        Button("Move Down") { _ = move(ids[index + 1]) }
                    }
                }
        } else {
            self
        }
    }
}
