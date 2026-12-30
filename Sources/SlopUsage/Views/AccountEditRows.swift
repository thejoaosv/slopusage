import SwiftUI

// The rows that change an account or a hub, on its page.

extension View {
    /// A text row of an Accounts card that acts when clicked anywhere along it.
    func actionRowLabel() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PanelMetrics.margin)
            .padding(.vertical, PanelMetrics.controlRowPadding)
            .contentShape(Rectangle())
    }
}

/// Removes an account or a hub from its page, once the user confirms.
struct RemovalRow: View {
    let title: LocalizedStringKey
    let question: String
    let confirmation: LocalizedStringKey
    let message: LocalizedStringKey
    let remove: () -> Void

    @State private var isConfirming = false

    var body: some View {
        Button(role: .destructive) {
            isConfirming = true
        } label: {
            Text(title)
                .foregroundStyle(Color(nsColor: .systemRed))
                .actionRowLabel()
        }
        .buttonStyle(.plain)
        .confirmationDialog(question, isPresented: $isConfirming, titleVisibility: .visible) {
            Button(confirmation, role: .destructive, action: remove)
        } message: {
            Text(message)
        }
    }
}

/// Replaces a key, or changes a hub's address, in place: what's typed is kept only once `commit` accepts it.
struct ReplaceValueRow: View {
    let field: String
    /// The value to edit, shown as it is typed. Nil for a key, which is typed anew and never shown.
    var current: String?
    let commit: @MainActor (String) async throws -> Void
    @State private var isEditing = false
    @State private var value = ""
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        if isEditing { editor } else { replaceButton }
    }

    private var replaceButton: some View {
        Button {
            value = current ?? ""
            isEditing = true
        } label: {
            Text(current == nil ? "Replace \(field)…" : "Change \(field)…")
                .foregroundStyle(.tint)
                .actionRowLabel()
        }
        .buttonStyle(.plain)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            input
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(save)
                .onExitCommand(perform: close)
                .onAppear { isFocused = true }
            if let errorMessage {
                ErrorText(errorMessage)
            }
            HStack {
                if isSaving {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                Button("Cancel", action: close)
                Button("Save", action: save)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
            }
        }
        .disabled(isSaving)
        .padding(12)
    }

    @ViewBuilder private var input: some View {
        if current == nil {
            SecureField(field, text: $value, prompt: Text("New \(field)"))
        } else {
            TextField(field, text: $value, prompt: Text("New \(field)"))
        }
    }

    private var canSave: Bool {
        !isSaving && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
        guard canSave else { return }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                try await commit(value)
                close()
            } catch {
                errorMessage = error.localizedDescription
            }
            isSaving = false
        }
    }

    private func close() {
        isEditing = false
        value = ""
        errorMessage = nil
    }
}
