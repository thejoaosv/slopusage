#if os(macOS)
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Shares this Mac's limits with the user's iPhone, and shows the code that connects it.
struct PhoneAppCard: View {
    let sharing: MachineSharing
    let isDisabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(spacing: 0) {
                Toggle(isOn: Binding(get: { isOn }, set: { sharing.setSharesLimits($0) })) {
                    Text("Share with iPhone")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(isDisabled)
                .padding(.horizontal, 12)
                .padding(.vertical, PanelMetrics.controlRowPadding)
                if isOn, let host = sharing.ownHost { code(for: host) }
            }
            .cardSurface()
            Text(note)
                .font(.panel(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
        }
        .task(id: isOn) { if isOn { await sharing.findOwnHost() } }
    }

    /// The iPhone reaches this Mac through Combine Stats, so without it nothing is shared.
    private var isOn: Bool { sharing.isEnabled && sharing.sharesLimits }

    private var note: LocalizedStringKey {
        isOn && sharing.ownHost != nil
            ? "Scan the code with your iPhone’s camera. Both need SlopUsage and Tailscale."
            : "Shows your limits and stats in SlopUsage for iPhone, over Tailscale. Your sign-ins stay on this Mac."
    }

    private func code(for host: String) -> some View {
        VStack(spacing: 8) {
            if let image = Self.qrCode(PhoneLink.link(to: host).absoluteString) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 132, height: 132)
                    .padding(8)
                    // A camera needs dark on light in Dark Mode too.
                    .background(.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityLabel("QR Code")
            }
            Text(verbatim: host)
                .font(.panel(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }

    static func qrCode(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage, let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }
}
#endif
