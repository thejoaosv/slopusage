import SwiftUI

/// Links the iPhone to a Mac: by the code the Mac shows, which opens this page filled in, or by its address.
struct ConnectView: View {
    @Environment(PhoneLink.self) private var link
    @Environment(\.dismiss) private var dismiss
    /// The link in the code the user scanned.
    private let scannedLink: String?
    @State private var address: String
    @State private var isConnecting = false
    @State private var errorMessage: String?

    init(scannedLink: String?) {
        self.scannedLink = scannedLink
        _address = State(initialValue: scannedLink.flatMap(PhoneLink.host(in:)) ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    step(1, "Install Tailscale on this iPhone and sign in with the account your Mac uses.")
                    step(2, "On your Mac, open Settings → Machines in SlopUsage and turn on Share Between Machines, then choose Add iPhone.")
                    step(3, "Scan the code it shows with your iPhone’s camera, or type the address under it.")
                }
                Section {
                    TextField("Address", text: $address, prompt: Text(verbatim: "macbook.tailnet.ts.net"))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit(connect)
                } footer: {
                    if let errorMessage { ErrorText(errorMessage) }
                }
                Section {
                    Button(action: connect) {
                        Text(isConnecting ? "Connecting…" : "Connect").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .disabled(host == nil || isConnecting)
                }
                Section {
                    Link("Get Tailscale", destination: URL(string: "https://apps.apple.com/app/tailscale/id1470499037")!)
                }
            }
            .scrollContentBackground(.hidden)
            .background { Theme.appBackground }
            .navigationTitle("Connect Your Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }

    private var host: String? { PhoneLink.host(in: address) }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        Label { Text(text) } icon: { Image(systemName: "\(number).circle.fill").foregroundStyle(.tint) }
    }

    private func connect() {
        guard let host, !isConnecting else { return }
        isConnecting = true
        errorMessage = nil
        Task {
            let isScanned = scannedLink.flatMap(PhoneLink.host(in:)) == host
            let state = await link.connect(to: host, code: isScanned ? scannedLink.flatMap(PhoneLink.code(in:)) : nil)
            isConnecting = false
            errorMessage = switch state {
            case .connected, .withoutLimits: nil
            case .unreachable, .idle: String(localized: "SlopUsage didn’t answer at \(host). Check that Tailscale is connected on both and that Share Between Machines is on.")
            case .refused: String(localized: "\(host) uses another Tailscale account. Sign in to the same one on this iPhone.")
            case .incompatible: String(localized: "SlopUsage on \(host) needs an update to talk to this iPhone.")
            }
            if errorMessage == nil { dismiss() }
        }
    }
}
