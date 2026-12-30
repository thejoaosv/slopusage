import CoreImage.CIFilterBuiltins
import SwiftUI

/// The one switch that shares accounts, sign-ins and stats between the user's devices.
struct SharingCard: View {
    @Environment(AppContainer.self) private var container
    let isDisabled: Bool
    @State private var isConfirming = false

    private var signIns: SignInSharing { container.signIns }
    private var sharing: MachineSharing { container.stats.sharing }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(spacing: 0) {
                Toggle(isOn: Binding(get: { sharing.isEnabled }, set: { turn(on: $0) })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Share Between Machines")
                        if sharing.isEnabled, let status { detail(status) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(isDisabled)
                .padding(.horizontal, 12)
                .padding(.vertical, PanelMetrics.controlRowPadding)
                // Combine Stats of 0.13 and older shared no sign-ins, so they wait for the user's word.
                if sharing.isEnabled, sharing.isConnected, signIns.state == .off {
                    HStack(spacing: 10) {
                        detail(String(localized: "Your sign-ins aren’t shared yet."))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Share Sign-Ins") { signIns.turnOn() }
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, PanelMetrics.controlRowPadding)
                }
            }
            .cardSurface()
            Text("Sign in once, and see your limits and stats on all your machines and your iPhone, even with the others off. It goes encrypted over Tailscale, without your chats or project names.")
                .font(.panel(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
        }
        .confirmationDialog("Stop Sharing?", isPresented: $isConfirming, titleVisibility: .visible) {
            Button("Stop Sharing", role: .destructive) { container.setSharing(false) }
        } message: {
            Text("^[\(signIns.borrowed.count) account](inflect: true) you signed in to on another device will be removed from this Mac.")
        }
    }

    private func turn(on isOn: Bool) {
        if !isOn, !signIns.borrowed.isEmpty { isConfirming = true } else { container.setSharing(isOn) }
    }

    private func detail(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.panel(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var status: String? {
        switch signIns.state {
        case .waiting: String(localized: "Approve this Mac in Settings → Machines on your other device.")
        case .asking: String(localized: "Looking for your other devices…")
        case .on, .off: signIns.problem
        }
    }
}

/// The last row of the machines: a button that opens the code an iPhone scans. It closes once one did.
struct AddPhoneRow: View {
    let signIns: SignInSharing

    var body: some View {
        if signIns.isOn, let host = signIns.own {
            Group {
                if let code = signIns.code {
                    self.code(PhoneLink.link(to: host, code: code.text), host: host)
                } else {
                    Button { signIns.makeCode() } label: { Text("Add iPhone…").foregroundStyle(.tint).actionRowLabel() }
                        .buttonStyle(.plain)
                }
            }
            .task(id: signIns.code == nil) {
                while signIns.code != nil, !Task.isCancelled {
                    signIns.makeCode()
                    try? await Task.sleep(for: .seconds(30))
                }
            }
            .onDisappear { signIns.code = nil }
        }
    }

    private func code(_ link: URL, host: String) -> some View {
        VStack(spacing: 8) {
            if let image = Self.qrCode(link.absoluteString) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 164, height: 164)
                    .padding(8)
                    // A camera needs dark on light in Dark Mode too.
                    .background(.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityLabel("QR Code")
            }
            Text("Scan the code with your iPhone’s camera. Both need SlopUsage and Tailscale.")
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
            Text(verbatim: host)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Button("Cancel") { signIns.code = nil }
                .controlSize(.small)
        }
        .font(.panel(size: 11))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(12)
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
