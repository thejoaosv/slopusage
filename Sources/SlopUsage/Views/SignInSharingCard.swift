#if os(macOS)
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Shares this Mac's sign-ins with the user's other devices, and shows the code that adds an iPhone.
struct SignInSharingCard: View {
    let signIns: SignInSharing
    let sharing: MachineSharing
    let isDisabled: Bool
    @State private var isAddingPhone = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(spacing: 0) {
                Toggle(isOn: Binding(get: { signIns.state != .off }, set: { turn(on: $0) })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Share Sign-Ins")
                        if let status {
                            Text(verbatim: status)
                                .font(.panel(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(isDisabled)
                .padding(.horizontal, 12)
                .padding(.vertical, PanelMetrics.controlRowPadding)
                if signIns.isOn, let host = signIns.own {
                    if isAddingPhone {
                        code(for: host)
                    } else {
                        Button { isAddingPhone = true } label: { Text("Add iPhone…").foregroundStyle(.tint).actionRowLabel() }
                            .buttonStyle(.plain)
                    }
                }
            }
            .cardSurface()
            Text(isAddingPhone && signIns.isOn
                ? "Scan the code with your iPhone’s camera. Both need SlopUsage and Tailscale."
                : "Sign in once, and your limits work on all your Macs and your iPhone, even with the others off. Sign-ins go encrypted from device to device, over Tailscale.")
                .font(.panel(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
        }
        .task(id: isAddingPhone && signIns.isOn) {
            while isAddingPhone, signIns.isOn, !Task.isCancelled {
                signIns.makeCode()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .onDisappear { signIns.code = nil }
    }

    private var status: String? {
        switch signIns.state {
        case .waiting: String(localized: "Approve this Mac in Settings → Machines on your other device.")
        case .asking: String(localized: "Looking for your other devices…")
        case .on, .off: signIns.problem
        }
    }

    /// The other devices reach this Mac through the server Combine Stats runs.
    private func turn(on isOn: Bool) {
        isAddingPhone = true
        guard isOn else { return signIns.turnOff() }
        sharing.setEnabled(true)
        signIns.turnOn()
    }

    private func code(for host: String) -> some View {
        VStack(spacing: 8) {
            if let code = signIns.code, let image = Self.qrCode(PhoneLink.link(to: host, code: code.text).absoluteString) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 164, height: 164)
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

/// The devices that ask to share this Mac's sign-ins.
struct JoinRequestsCard: View {
    let signIns: SignInSharing

    var body: some View {
        ForEach(signIns.requests) { request in
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: request.machine).lineLimit(1)
                    Text("Wants to share your sign-ins")
                        .font(.panel(size: 11))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Don’t Allow") { signIns.deny(request) }
                Button("Allow") { signIns.approve(request) }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, PanelMetrics.controlRowPadding)
            .cardSurface()
        }
        .task {
            while !Task.isCancelled {
                signIns.dropOldRequests()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}
#endif
