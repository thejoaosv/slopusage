#if canImport(AppKit)
import AppKit
#endif
import SwiftUI
import UniformTypeIdentifiers

/// The picture to share. It leaves out money and machine names, which people may not want to post.
struct WrappedCard: View {
    let report: WrappedReport

    static let size = CGSize(width: 760, height: 428)
    private static let gap: CGFloat = 8

    var body: some View {
        HStack(spacing: Self.gap) {
            main.frame(width: 356)
            VStack(spacing: Self.gap) {
                tile(.title) {
                    label("I’m the")
                    figure(report.title.name, size: 38, color: WrappedSlide.title.look.accent)
                }
                HStack(spacing: Self.gap) {
                    tile(.tokens) {
                        figure(StatsFormat.tokens(report.stats.tokens.total), color: WrappedSlide.tokens.look.accent)
                        label("tokens")
                    }
                    tile(.streak) {
                        figure(report.stats.streak.longest.formatted(), color: WrappedSlide.streak.look.accent)
                        label("days in a row")
                    }
                }
                HStack(spacing: Self.gap) {
                    tile(.models) {
                        figure(report.stats.streak.activeDays.formatted(), color: WrappedSlide.models.look.accent)
                        label("active days")
                    }
                    if let hour = report.busiestHour {
                        tile(.hours) {
                            figure(WrappedFormat.hour(hour), color: WrappedSlide.hours.look.accent)
                            label("my busiest hour")
                        }
                    }
                }
                HStack(spacing: 8) {
                    Image(nsImage: ProviderMarks.image(for: "slopusage", side: 24, inset: 0))
                        .renderingMode(.template)
                    Text("SlopUsage Wrapped \(String(report.year))")
                        .font(.system(size: 16, weight: .bold))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(WrappedLook.cover.ink)
                .padding(.horizontal, 16)
                .frame(height: 52)
                .background(WrappedLook.cover.background, in: shape)
            }
        }
        .padding(Self.gap)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Color(rgb: 0x0C0F06), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .environment(\.colorScheme, .light)
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 16, style: .continuous) }

    private var main: some View {
        let look = WrappedSlide.providers.look
        let model = report.mainModel
        return VStack(alignment: .leading, spacing: 0) {
            if let model {
                Text("My main model")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(look.dim)
                Text(verbatim: model.name)
                    .font(.system(size: 44, weight: .bold))
                    .tracking(-1.8)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text("for \(model.days.count) days")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(look.dim)
            }
            ProviderLegend(report: report, limit: 3)
                .padding(.top, 16)
                .padding(.bottom, 10)
            ProviderBars(report: report, isShown: true, showsShares: false)
        }
        .foregroundStyle(look.ink)
        .padding(18)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(look.background, in: shape)
    }

    private func tile(_ slide: WrappedSlide, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .foregroundStyle(slide.look.ink)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(slide.look.background, in: shape)
    }

    private func figure(_ text: String, size: CGFloat = 42, color: Color) -> some View {
        Text(verbatim: text)
            .font(.system(size: size, weight: .bold))
            .tracking(-1.6)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(color)
    }

    private func label(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .opacity(0.8)
    }
}

/// The last slide: the card, and what to do with it.
struct WrappedFinale: View {
    let report: WrappedReport
    @State private var isCopied = false
    @Environment(\.wrappedCanvas) private var canvas

    var body: some View {
        let look = WrappedLook.cover
        // The card keeps its size, so the picture is the same from every device; an iPhone shows it smaller.
        let scale = canvas.isPortrait ? (canvas.size.width - 40) / WrappedCard.size.width : 1
        VStack(alignment: .leading, spacing: canvas.isPortrait ? 28 : 16) {
            HStack(alignment: .bottom) {
                Text("See you next year.")
                    .font(.system(size: canvas.isPortrait ? 48 : 38, weight: .bold))
                    .tracking(-1.5)
                #if os(macOS)
                Spacer()
                Button {
                    isCopied = ShareCardRenderer.copy(WrappedCard(report: report), named: "wrapped")
                } label: {
                    Label(isCopied ? String(localized: "Copied") : String(localized: "Copy Image"), systemImage: isCopied ? "checkmark" : "doc.on.doc")
                }
                Button(action: save) { Label("Save Image…", systemImage: "square.and.arrow.down") }
                #endif
            }
            WrappedCard(report: report)
                .compositingGroup()
                .scaleEffect(scale)
                .frame(width: WrappedCard.size.width * scale, height: WrappedCard.size.height * scale)
                .shadow(color: .black.opacity(0.28), radius: 22, y: 12)
            #if os(iOS)
            Button { ShareCardRenderer.copy(WrappedCard(report: report), named: "SlopUsage Wrapped \(report.year)") } label: {
                Label("Share Image", systemImage: "square.and.arrow.up")
            }
            #endif
        }
        .buttonStyle(WrappedButtonStyle(look: look))
        .foregroundStyle(look.ink)
        .frame(width: WrappedCard.size.width * scale, alignment: .leading)
        .padding(.top, canvas.isPortrait ? canvas.top + 100 : 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    #if os(macOS)
    private func save() {
        guard let png = ShareCardRenderer.png(for: WrappedCard(report: report)) else {
            AppLog.error(.lifecycle, "failed to render the Wrapped card")
            NSSound.beep()
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "SlopUsage Wrapped \(report.year).png"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try png.write(to: url)
            } catch {
                AppLog.error(.lifecycle, "failed to save the Wrapped card: \(error.logDescription)")
                NSAlert(error: error).runModal()
            }
        }
    }
    #endif
}
