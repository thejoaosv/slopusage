import SwiftUI

struct AddAccountSheet: View {
    @State private var flow: AddAccountFlow
    @Environment(\.dismiss) private var dismiss

    init(flow: AddAccountFlow) {
        _flow = State(initialValue: flow)
    }

    var body: some View {
        #if os(iOS)
        NavigationStack {
            steps
                .navigationTitle(isChoosingProvider ? String(localized: "Add Account") : "")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if isChoosingProvider || flow.isDirectEntry {
                            Button("Cancel", systemImage: "xmark") { dismiss() }
                        } else {
                            Button("Back", systemImage: "chevron.backward") { flow.back() }
                        }
                    }
                }
        }
        #else
        steps
        #endif
    }

    #if os(iOS)
    private var isChoosingProvider: Bool { flow.provider == nil && !flow.isConnectingHub }
    #endif

    private var steps: some View {
        VStack(alignment: .leading, spacing: 0) {
            if flow.isConnectingHub {
                HubConnectStep(flow: flow, cancel: { flow.back() })
            } else if let provider = flow.provider {
                switch flow.method {
                case nil: MethodChoiceStep(flow: flow, provider: provider, cancel: { flow.back() })
                case .oauth where flow.isEnteringDomain: GitHubDomainStep(flow: flow, provider: provider, cancel: { flow.back() })
                case .oauth where flow.isChoosingAntigravityTarget: AntigravityTargetStep(flow: flow, cancel: { flow.back() })
                case .oauth: BrowserSignInStep(flow: flow, provider: provider, cancel: { flow.isDirectEntry ? dismiss() : flow.back() })
                case .apiKey(let keyPage): APIKeyStep(flow: flow, provider: provider, keyPage: keyPage, cancel: { flow.back() })
                case .organizationToken: OrganizationTokenStep(flow: flow, provider: provider, cancel: { flow.back() })
                }
            } else {
                ProviderChoiceStep(flow: flow, cancel: { dismiss() })
            }
        }
        #if os(macOS)
        .frame(width: 300)
        #else
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(.systemGroupedBackground))
        #endif
        // The browser the sign-in opens takes the keyboard, and AppKit then draws the sheet's controls
        // inactive: a grey default button. The sheet belongs to a menu-bar panel, where that state
        // means nothing, so its controls always draw active and the primary button keeps its accent.
        .environment(\.appearsActive, true)
        // The popover panel takes keys without activating the app, but this sheet is an ordinary
        // window: without activation its fields never receive typing. A process that may not be
        // activated (the test suite) has nothing to gain and would take the keyboard from its owner.
        .onAppear {
            #if os(macOS)
            if NSApp.activationPolicy() != .prohibited { NSApp.activate(ignoringOtherApps: true) }
            #endif
            flow.startSigningInAgain()
        }
        .onDisappear { flow.cancel() }
        .onChange(of: flow.isFinished) { _, isFinished in
            #if os(iOS)
            if isFinished { SignInBrowser.close() }
            #endif
            if isFinished { dismiss() }
        }
    }
}

private struct ProviderChoiceStep: View {
    @Bindable var flow: AddAccountFlow
    let cancel: () -> Void

    var body: some View {
        #if os(macOS)
        SheetHeader(provider: nil, title: String(localized: "Add Account"), message: String(localized: "Choose a provider to sign in to."))
        #endif
        ChoiceList(
            items: flow.availableChoices,
            selection: $flow.selection,
            choose: { choice in
                switch choice {
                case .provider(let kind): flow.choose(kind)
                case .cliproxyHub: flow.chooseHub()
                }
            }
        ) { choice in
            switch choice {
            case .provider(let provider):
                ProviderIcon(id: provider.rawValue, side: 20, inset: 0.06)
                Text(provider.displayName)
            case .cliproxyHub:
                ProviderIcon(id: CLIProxyHub.markID, side: 20, inset: 0.06)
                Text("CLIProxyAPI")
            }
        }
        CancelRow(cancel: cancel)
    }
}

private struct MethodChoiceStep: View {
    let flow: AddAccountFlow
    let provider: ProviderKind
    let cancel: () -> Void
    @State private var selection: ProviderAuthMethod?

    var body: some View {
        SheetHeader(
            provider: provider,
            title: String(localized: "Add \(provider.displayName)"),
            message: provider == .copilot
                ? String(localized: "Sign in to your own seat, or add your organization’s billing with a token.")
                : String(localized: "Sign in to your \(provider.displayName) account, or enter an API key.")
        )
        ChoiceList(items: provider.authMethods, selection: $selection, choose: { flow.choose($0) }) { method in
            switch method {
            case .oauth where provider == .copilot: Text("Sign In with GitHub")
            case .oauth: Text("Sign In with \(provider.displayName)")
            case .apiKey: Text("Use an API Key")
            case .organizationToken: Text("Organization Billing")
            }
        }
        CancelRow(cancel: cancel)
    }
}

/// Picks which machine hosts the Antigravity CLI sign-in.
private struct AntigravityTargetStep: View {
    let flow: AddAccountFlow
    let cancel: () -> Void
    @State private var selection: AntigravityTargetOption?

    var body: some View {
        SheetHeader(
            provider: .antigravity,
            title: String(localized: "Choose a Machine"),
            message: String(localized: "Antigravity keeps its sign-in on each machine. Sign in on your main machine first, or add another machine as a fallback.")
        )
        ChoiceList(items: flow.antigravityTargetOptions, rowHeight: 42, selection: $selection, choose: { flow.chooseAntigravityTarget($0.target) }) { option in
            Image(systemName: option.symbol)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: option.name)
                        .lineLimit(1)
                    if option.isMain {
                        Text("Main")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tint)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.tint.opacity(0.14), in: Capsule())
                    }
                }
                Text(verbatim: option.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        CancelRow(cancel: cancel)
    }
}

/// A provider's or a sign-in method's list: an arrow key moves the selection, and a click or Return
/// chooses.
private struct ChoiceList<Item: Hashable, Label: View>: View {
    let items: [Item]
    var rowHeight: CGFloat = 28
    @Binding var selection: Item?
    let choose: (Item) -> Void
    @ViewBuilder let label: (Item) -> Label
    @FocusState private var isFocused: Bool

    var body: some View {
        #if os(iOS)
        List(items, id: \.self) { item in
            Button { choose(item) } label: {
                HStack(spacing: 12) {
                    label(item)
                    Spacer()
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .contentMargins(.top, 8, for: .scrollContent)
        .scrollBounceBehavior(.basedOnSize)
        #else
        List(items, id: \.self, selection: $selection) { item in
            HStack(spacing: 10) {
                label(item)
                Spacer()
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
            .onTapGesture { choose(item) }
            .listItemTint(.monochrome)
        }
        .listStyle(.inset)
        // Text-only sign-in choices otherwise use shorter rows than the provider icons.
        .environment(\.defaultMinListRowHeight, rowHeight)
        .scrollContentBackground(.hidden)
        .scrollDisabled(true)
        .background(Theme.cardFill, in: .rect(cornerRadius: 10))
        .frame(height: CGFloat(items.count) * rowHeight + 20)
        .padding(.horizontal, 20)
        .focused($isFocused)
        .contextMenu(forSelectionType: Item.self, menu: { _ in }, primaryAction: { items in
            if let item = items.first { choose(item) }
        })
        .onAppear { isFocused = true }
        #endif
    }
}

private struct CancelRow: View {
    let cancel: () -> Void

    var body: some View {
        // An iPhone's sheet cancels from its toolbar.
        #if os(macOS)
        HStack {
            Spacer()
            Button("Cancel", action: cancel)
                .keyboardShortcut(.cancelAction)
        }
        .padding(20)
        #endif
    }
}

private struct BrowserSignInStep: View {
    @Bindable var flow: AddAccountFlow
    let provider: ProviderKind
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(provider: provider, title: title, message: message)
            if case .deviceCode(let userCode, _) = flow.prompt {
                DeviceCodeBox(code: userCode)
                    .padding(.horizontal, 20)
            }
            if flow.errorMessage == nil, case .browser(_, acceptsPastedCode: true) = flow.prompt {
                pastedCodeForm
            }
            #if os(iOS)
            Spacer(minLength: 0)
            status
                .padding(.horizontal, 20)
            SheetButtons(secondary: secondaryAction, primary: primaryAction)
                .padding(.bottom, 20)
            #else
            SheetButtons(secondary: secondaryAction, primary: primaryAction)
            status
                .padding(.top, 12)
                .padding([.horizontal, .bottom], 20)
            #endif
        }
        #if os(macOS)
        .overlay(alignment: .topTrailing) {
            CloseButton(action: cancel)
        }
        #endif
    }

    private var title: String {
        if provider == .antigravity {
            switch flow.antigravityTarget {
            case .remote(_, let name): return String(localized: "Sign In on \(name)")
            case .thisMac where flow.expectedAntigravityEmail != nil: return String(localized: "Sign In on This Mac")
            default: break
            }
        }
        return String(localized: "Sign In to \(provider.displayName)")
    }

    private var message: String {
        if provider == .antigravity {
            if let email = flow.expectedAntigravityEmail {
                switch flow.antigravityTarget {
                case .remote(_, let name):
                    return String(localized: "Sign in with \(email) in your browser, then paste the code or redirect URL here. It stays on \(name) and links automatically with your existing account.")
                case .thisMac, nil:
                    return String(localized: "Sign in with \(email) in your browser, then paste the code or redirect URL here. It stays on this Mac and links automatically with your existing account.")
                }
            }
            switch flow.antigravityTarget {
            case .remote(_, let name):
                return String(localized: "Sign in with Google in your browser, then paste the code or redirect URL here. The sign-in stays on \(name).")
            case .thisMac:
                return String(localized: "Sign in with Google in your browser, then paste the code or redirect URL here. The sign-in stays on this Mac.")
            case nil:
                return String(localized: "Sign in with Google in your browser, then paste the code or redirect URL here.")
            }
        }
        let enterpriseDomain = flow.gitHubDomain?.saved
        return switch flow.prompt {
        case .deviceCode:
            enterpriseDomain.map { String(localized: "Open \($0)/login/device in your browser and enter this code.") }
                ?? String(localized: "Open the verification page in your browser and enter this code.")
        case .browser: String(localized: "Continue in your browser. This sheet closes when you’re signed in.")
        case nil: enterpriseDomain.map { String(localized: "Signing in at \($0).") } ?? String(localized: "Continue in your browser. This sheet closes when you’re signed in.")
        }
    }

    private var status: some View {
        HStack(spacing: 8) {
            if let errorMessage = flow.errorMessage {
                ErrorText(errorMessage, alignment: .center)
            } else {
                if flow.isWorking {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(statusText)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity)
    }

    private var statusText: String {
        if flow.prompt == nil { return String(localized: "Preparing sign-in…") }
        return flow.isCodeSubmitted ? String(localized: "Signing in…") : String(localized: "Waiting for your browser…")
    }

    private var pastedCodeForm: some View {
        Form {
            Section {
                TextField("Code", text: $flow.pastedCode, prompt: Text("Paste code"))
                    .onSubmit { flow.submitCode() }
                    .disabled(flow.isCodeSubmitted)
            } footer: {
                if provider != .antigravity {
                    Text("Paste the code here if your browser shows one.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .inlineGroupedForm()
    }

    private var secondaryAction: SheetAction {
        if flow.errorMessage != nil, flow.canChangeDomain {
            return SheetAction(title: String(localized: "Change Domain")) { flow.changeDomain() }
        }
        return switch flow.prompt {
        case .browser(let url, _): SheetAction(title: String(localized: "Copy Link")) { Clipboard.copy(url.absoluteString) }
        case .deviceCode(let userCode, _): SheetAction(title: String(localized: "Copy Code")) { Clipboard.copy(userCode) }
        case nil: SheetAction(title: String(localized: "Copy Link"), isDisabled: true) {}
        }
    }

    private var primaryAction: SheetAction {
        if flow.errorMessage != nil {
            return SheetAction(title: String(localized: "Try Again")) { flow.signIn() }
        }
        if flow.hasPastedCode {
            return SheetAction(title: String(localized: "Continue"), isDisabled: !flow.canSubmitCode) { flow.submitCode() }
        }
        return SheetAction(title: String(localized: "Open Browser"), isDisabled: flow.prompt == nil) { flow.openBrowser() }
    }
}

private struct APIKeyStep: View {
    @Bindable var flow: AddAccountFlow
    let provider: ProviderKind
    let keyPage: URL
    let cancel: () -> Void

    var body: some View {
        SheetHeader(
            provider: provider,
            title: String(localized: "Add \(provider.displayName)"),
            message: String(localized: "Enter an API key from your \(provider.displayName) account. It’s stored in your Keychain."),
            link: Link("Get Your API Key", destination: keyPage)
        )
        Form {
            Section {
                SecureField("API Key", text: $flow.apiKey, prompt: Text("Required"))
                    .onSubmit { flow.addKey() }
                    .fieldLabel("API Key")
                TextField("Name", text: $flow.accountName, prompt: Text(provider.displayName))
                    .onSubmit { flow.addKey() }
                    .fieldLabel("Name")
            } footer: {
                if let errorMessage = flow.errorMessage {
                    ErrorText(errorMessage)
                }
            }
        }
        .inlineGroupedForm()
        SheetButtons(
            secondary: SheetAction(title: String(localized: "Cancel"), shortcut: .cancelAction, action: cancel),
            primary: SheetAction(title: String(localized: "Add Account"), isDisabled: !flow.canAddKey) { flow.addKey() }
        )
        .padding(.bottom, 20)
    }
}

/// Copilot's first sign-in step: blank signs in at github.com, or a company's GHE.com domain.
private struct GitHubDomainStep: View {
    @Bindable var flow: AddAccountFlow
    let provider: ProviderKind
    let cancel: () -> Void

    var body: some View {
        SheetHeader(
            provider: provider,
            title: String(localized: "Sign In to \(provider.displayName)"),
            message: String(localized: "Leave the domain blank for GitHub.com, or enter your company’s GitHub Enterprise address.")
        )
        Form {
            Section {
                TextField("Domain", text: $flow.domain, prompt: Text("github.com"))
                    .onSubmit { flow.continueToSignIn() }
                    .fieldLabel("Domain")
            } footer: {
                Group {
                    if let errorMessage = flow.errorMessage {
                        ErrorText(errorMessage)
                    } else {
                        Text("Only needed for GitHub Enterprise on GHE.com.")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.footnote)
            }
        }
        .inlineGroupedForm()
        SheetButtons(
            secondary: SheetAction(title: String(localized: "Cancel"), shortcut: .cancelAction, action: cancel),
            primary: SheetAction(title: String(localized: "Continue")) { flow.continueToSignIn() }
        )
        .padding(.bottom, 20)
    }
}

private struct OrganizationTokenStep: View {
    @Bindable var flow: AddAccountFlow
    let provider: ProviderKind
    let cancel: () -> Void

    var body: some View {
        SheetHeader(
            provider: provider,
            title: String(localized: "Add \(provider.displayName)"),
            message: String(localized: "Enter your organization and a token that can read its billing. It’s stored in your Keychain.")
        )
        Form {
            Section {
                TextField("Organization", text: $flow.organization, prompt: Text("Required"))
                    .onSubmit { flow.addKey() }
                    .fieldLabel("Organization")
                SecureField("Token", text: $flow.apiKey, prompt: Text("Required"))
                    .onSubmit { flow.addKey() }
                    .fieldLabel("Token")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Shows your organization’s Copilot credits and spend. Use a personal access token from an organization owner or billing manager: fine-grained, with Organization permissions → Administration → Read-only.")
                        .foregroundStyle(.secondary)
                    Link("Create a Token", destination: URL(string: "https://github.com/settings/personal-access-tokens/new")!)
                    if let errorMessage = flow.errorMessage {
                        ErrorText(errorMessage)
                    }
                }
                .font(.footnote)
            }
        }
        .inlineGroupedForm()
        SheetButtons(
            secondary: SheetAction(title: String(localized: "Cancel"), shortcut: .cancelAction, action: cancel),
            primary: SheetAction(title: String(localized: "Add Account"), isDisabled: !flow.canAddKey) { flow.addKey() }
        )
        .padding(.bottom, 20)
    }
}

#if os(macOS)
/// The close button where a macOS panel keeps one, in the top-right corner: SF Symbols'
/// xmark.circle.fill drawn hierarchically, the glyph system search fields and banners clear and
/// close with, since SwiftUI's own `Button(role: .close)` needs macOS 26. Escape presses it.
private struct CloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .symbolRenderingMode(.hierarchical)
                .font(.panel(size: 17))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel("Cancel")
        .padding(14)
    }
}
#endif

private struct DeviceCodeBox: View {
    let code: String

    var body: some View {
        Text(code)
            .font(.system(.title2, design: .monospaced).weight(.semibold))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Theme.cardFill, in: .rect(cornerRadius: 10))
    }
}
