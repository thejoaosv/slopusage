import AppKit
import SwiftUI

/// Settings → Advanced → Machines: adds up the usage of the user's computers, and helps set up the others.
struct MachineSettings: View {
    let sharing: MachineSharing
    @State private var copiedID: String?

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { sharing.isEnabled }, set: { sharing.setEnabled($0) })) {
                SettingsScreen.titled(
                    "Combine Stats",
                    info: "Add up usage from all your computers in Stats, over Tailscale. Only totals are shared, never chats or project names."
                )
            }
            if sharing.isEnabled {
                ForEach(sharing.machines, content: row)
            }
        } header: {
            Text("Machines")
        } footer: {
            if sharing.isEnabled {
                if !sharing.isConnected {
                    SettingsNote(String(localized: "Tailscale isn’t connected on this Mac. Install it from tailscale.com, sign in, and open Settings again."))
                } else if sharing.machines.contains(where: { $0.state == .notSetUp }) {
                    Text("To add a machine, copy its command and run it there once. On a Mac, turn on Combine Stats in SlopUsage.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear { sharing.refresh() }
    }

    private func row(_ machine: Machine) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: machine.name)
                Text(verbatim: machine.stateLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if [.notSetUp, .incompatible].contains(machine.state), let command = machine.installCommand {
                Button(copiedID == machine.id ? String(localized: "Copied") : String(localized: "Copy Command")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                    copiedID = machine.id
                }
                .accessibilityLabel("Copy the Command for \(machine.name)")
            } else if machine.state == .offline, machine.usage != nil {
                Button("Remove") { sharing.remove(machine) }
                    .accessibilityLabel("Remove \(machine.name)")
            }
        }
    }
}
