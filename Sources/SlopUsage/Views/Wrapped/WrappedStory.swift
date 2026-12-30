#if canImport(AppKit)
import AppKit
#endif
import SwiftUI

enum WrappedSlide: CaseIterable {
    case cover, tokens, providers, models, spend, machines, hours, streak, peak, title, card

    /// The slides this year has enough history for, in order.
    static func slides(for report: WrappedReport) -> [WrappedSlide] {
        allCases.filter { slide in
            switch slide {
            case .cover, .tokens, .title, .card: true
            case .providers: report.stats.providersByTokens.count > 1
            case .models: report.mainModel != nil
            case .spend: report.stats.totalCostUsd >= 1
            case .machines: !report.machines.isEmpty
            case .hours: !report.hours.isEmpty
            case .streak: report.stats.streak.longest >= 3
            case .peak: report.stats.peakTokenDay != nil
            }
        }
    }

    var seconds: Double { self == .cover ? 5 : 8 }

    var look: WrappedLook {
        switch self {
        case .cover, .card: .cover
        case .tokens: WrappedLook(background: 0x14180A, ink: 0xF6F8EA, accent: 0xC8E03C)
        case .providers: WrappedLook(background: 0x1D1530, ink: 0xFFFFFF, accent: 0xE9855B)
        case .models: WrappedLook(background: 0xDCE8FF, ink: 0x0E1A38, accent: 0x1F49D6)
        case .spend: WrappedLook(background: 0x06382A, ink: 0xF4F1E2, accent: 0x6EE7B0)
        case .machines: WrappedLook(background: 0xFFC93C, ink: 0x241900, accent: 0x7A2E00)
        case .hours: WrappedLook(background: 0x101A4A, ink: 0xF3F5FF, accent: 0xFFB84D)
        case .streak: WrappedLook(background: 0xE5401F, ink: 0xFFF6EC, accent: 0xFFDE8A)
        case .peak: WrappedLook(background: 0xFFBBD9, ink: 0x33091F, accent: 0xC2005C)
        case .title: WrappedLook(background: 0x4320B5, ink: 0xF6F1FF, accent: 0xC8E03C)
        }
    }
}

struct WrappedLook {
    let background: Color
    let ink: Color
    let accent: Color

    init(background: Int, ink: Int, accent: Int) {
        self.background = Color(rgb: background)
        self.ink = Color(rgb: ink)
        self.accent = Color(rgb: accent)
    }

    var dim: Color { ink.opacity(0.74) }

    static let cover = WrappedLook(background: 0xC8E03C, ink: 0x1D260A, accent: 0x44600A)
}

extension Color {
    init(rgb: Int) {
        self.init(red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
}

/// The page the slides are laid out on: the Mac's window, or an iPhone's whole screen.
struct WrappedCanvas: Equatable {
    let size: CGSize
    /// Kept clear of the clock and the home indicator.
    var top: CGFloat = 0
    var bottom: CGFloat = 0

    static let landscape = WrappedCanvas(size: CGSize(width: 1_000, height: 640))

    var isPortrait: Bool { size.height > size.width }
}

extension EnvironmentValues {
    @Entry var wrappedCanvas = WrappedCanvas.landscape
}

/// Reads the year, then plays it.
struct WrappedView: View {
    let year: Int
    let close: () -> Void

    @Environment(\.wrappedCanvas) private var canvas
    @Environment(StatsStore.self) private var stats
    @State private var report: WrappedReport?
    @State private var isEmpty = false

    var body: some View {
        Group {
            if let report {
                WrappedStory(report: report, close: close)
            } else if isEmpty {
                VStack(spacing: 14) {
                    Text("There isn’t enough usage in \(String(year)) yet.")
                        .font(.system(size: 22, weight: .bold))
                    Button("Close", action: close)
                        .keyboardShortcut(.cancelAction)
                }
            } else {
                MotionAwareProgressView(controlSize: .regular)
            }
        }
        .foregroundStyle(WrappedLook.cover.ink)
        .frame(width: canvas.size.width, height: canvas.size.height)
        .background(WrappedLook.cover.background)
        .environment(\.colorScheme, .light)
        .task {
            report = await stats.wrapped(year: year)
            isEmpty = report == nil
        }
    }
}

struct WrappedStory: View {
    let report: WrappedReport
    let close: () -> Void
    let slides: [WrappedSlide]

    @Environment(\.wrappedCanvas) private var canvas
    @Environment(\.reduceAnimations) private var reduceAnimations
    @State private var index: Int
    @State private var isForward = true
    @State private var isPaused = false
    @State private var elapsed = 0.0

    init(report: WrappedReport, startingAt slide: WrappedSlide = .cover, close: @escaping () -> Void) {
        self.report = report
        self.close = close
        slides = WrappedSlide.slides(for: report)
        _index = State(initialValue: slides.firstIndex(of: slide) ?? 0)
    }

    private var slide: WrappedSlide { slides[index] }
    private var isLast: Bool { index == slides.count - 1 }

    var body: some View {
        ZStack(alignment: .bottom) {
            WrappedSlideView(slide: slide, report: report)
                .id(slide)
                .transition(reduceAnimations ? .identity : .asymmetric(
                    insertion: .move(edge: isForward ? .trailing : .leading),
                    removal: .move(edge: isForward ? .leading : .trailing)
                ))
            controls
                .padding(.bottom, 20 + canvas.bottom)
        }
        #if os(iOS)
        .overlay(alignment: .topTrailing) { closeButton }
        #endif
        .frame(width: canvas.size.width, height: canvas.size.height)
        .clipped()
        .onAppear {
            // Nobody can read along at a pace they didn't choose.
            #if os(macOS)
            let isVoiceOverRunning = NSWorkspace.shared.isVoiceOverEnabled
            #else
            let isVoiceOverRunning = UIAccessibility.isVoiceOverRunning
            #endif
            isPaused = reduceAnimations || isVoiceOverRunning
        }
        .task(id: index) {
            elapsed = 0
            let tick = 1.0 / 30
            while !isLast, elapsed < slide.seconds {
                guard (try? await Task.sleep(for: .seconds(tick))) != nil else { return }
                if !isPaused { elapsed += tick }
            }
            if !isLast { go(to: index + 1) }
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button { go(to: index - 1) } label: { Label("Back", systemImage: "chevron.left") }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(index == 0)
            if isLast {
                Button { go(to: 0) } label: { Label("Replay", systemImage: "arrow.counterclockwise") }
                    .keyboardShortcut(.space, modifiers: [])
            } else {
                Button { isPaused.toggle() } label: {
                    Label(isPaused ? String(localized: "Play") : String(localized: "Pause"), systemImage: isPaused ? "play.fill" : "pause.fill")
                }
                .keyboardShortcut(.space, modifiers: [])
                .background(alignment: .leading) {
                    Capsule().fill(slide.look.ink.opacity(0.16))
                        .mask(alignment: .leading) {
                            GeometryReader { Rectangle().frame(width: $0.size.width * min(1, elapsed / slide.seconds)) }
                        }
                }
                Button { go(to: index + 1) } label: { Label("Next", systemImage: "chevron.right").labelStyle(TrailingIconLabelStyle()) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
            }
            #if os(macOS)
            Button("Close", action: close)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0)
                .accessibilityHidden(true)
            #endif
        }
        .buttonStyle(WrappedButtonStyle(look: slide.look))
    }

    #if os(iOS)
    /// A window has its own close button. A full screen page needs one.
    private var closeButton: some View {
        Button(action: close) { Label("Close", systemImage: "xmark").labelStyle(.iconOnly) }
            .buttonStyle(WrappedButtonStyle(look: slide.look))
            .padding(.top, canvas.top)
            .padding(.trailing, 20)
    }
    #endif

    private func go(to next: Int) {
        guard slides.indices.contains(next), next != index else { return }
        isForward = next > index
        withAnimation(reduceAnimations ? nil : .spring(response: 0.55, dampingFraction: 0.95)) { index = next }
    }
}

private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.title
            configuration.icon
        }
    }
}

struct WrappedButtonStyle: ButtonStyle {
    let look: WrappedLook
    @Environment(\.wrappedCanvas) private var canvas
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: canvas.isPortrait ? 17 : 12, weight: .semibold))
            .foregroundStyle(look.ink)
            .padding(.horizontal, canvas.isPortrait ? 20 : 14)
            .frame(height: canvas.isPortrait ? 54 : 32)
            .background(look.ink.opacity(configuration.isPressed ? 0.24 : 0.12), in: Capsule())
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.4)
    }
}
