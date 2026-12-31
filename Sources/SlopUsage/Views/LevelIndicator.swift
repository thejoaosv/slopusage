import SwiftUI

extension EnvironmentValues {
    /// `ImageRenderer` can't draw AppKit controls, so a share image draws its bars as shapes.
    @Entry var drawsLevelsAsShapes = false
}

/// A limit's level as Apple's progress bar, with a tick where it would be at an even pace.
struct LevelIndicator: View {
    let fill: Double
    let severity: WidgetData.MeterSeverity
    var paceMark: Double?

    @Environment(\.drawsLevelsAsShapes) private var drawsAsShapes

    #if os(macOS)
    private static let shape = RoundedRectangle(cornerRadius: 2, style: .continuous)
    #else
    private static let shape = Capsule()
    #endif
    private static let shortestFill: CGFloat = 4

    var body: some View {
        level
            .overlay {
                if let paceMark {
                    GeometryReader { proxy in
                        Capsule()
                            .fill(Theme.paceMark)
                            .frame(width: 2, height: PanelMetrics.scaled(12))
                            .position(x: proxy.size.width * paceMark, y: proxy.size.height / 2)
                    }
                    .accessibilityHidden(true)
                }
            }
            .animation(Motion.spring, value: fill)
            .animation(Motion.spring, value: paceMark)
    }

    @ViewBuilder
    private var level: some View {
        #if os(iOS)
        shapes
        #else
        if drawsAsShapes {
            shapes
        } else {
            ProgressView(value: min(max(fill, 0), 1))
                .progressViewStyle(.linear)
                .tint(Theme.severityColor(severity))
                .accessibilityHidden(true)
        }
        #endif
    }

    private var shapes: some View {
        let clamped = min(max(fill, 0), 1)
        return Self.shape
            .fill(Theme.meterTrack)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    let width = clamped > 0 ? max(Self.shortestFill, proxy.size.width * clamped) : 0
                    Self.shape
                        .fill(Theme.severityColor(severity))
                        .frame(width: width)
                        .opacity(clamped > 0 ? 1 : 0)
                }
            }
            .clipShape(Self.shape)
            .accessibilityHidden(true)
    }
}
