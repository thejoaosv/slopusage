import Foundation

/// Requests sent to `POST /v1/antigravity` over Tailscale so a Mac or iPhone can sign in to or remove an
/// Antigravity CLI account on another machine (typically the main machine).
struct AntigravityRemoteRequest: Codable, Equatable, Sendable {
    enum Action: String, Codable, Sendable {
        case start
        case poll
        case submitCode
        case cancel
        case remove
    }

    let action: Action
    var sessionID: String?
    var code: String?
    var label: String?
    /// Existing account card ID on the target machine when re-signing in to an expired account.
    var replaceAccountID: String?
    /// Account card ID (or identity hash) to remove on the target machine.
    var accountID: String?
}

struct AntigravityRemoteReply: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case starting
        case waitingForCode
        case finishing
        case done
        case failed
        case cancelled
        case removed
    }

    let state: State
    var sessionID: String?
    var authorizationURL: String?
    var accountID: String?
    var label: String?
    var email: String?
    var error: String?
}

struct RemoteAntigravityError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

/// Runs an Antigravity CLI sign-in on another of the user's machines (e.g. the main machine) while showing the
/// Google sign-in link and code prompt on this device.
struct RemoteAntigravityLogin: ProviderLogin {
    let host: String
    let machineName: String
    var replaceAccountID: String? = nil
    var customLabel: String? = nil
    var pollInterval: Duration = .milliseconds(250)
    var timeout: Duration = .seconds(600)
    var fetch: MachineDirectory.Fetch = MachineDirectory.download

    /// Sentinel UUID returned in `.antigravity` to tell `AddAccountFlow` that the sign-in lives on the remote
    /// machine and needs no local profile in `AccountStore`.
    static let remoteProfileMarker = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    func login(
        prompt: @Sendable (LoginPrompt) async -> Void,
        pastedCode: AsyncStream<String>
    ) async throws -> (label: String, credential: AccountCredential) {
        let startReply = try await send(AntigravityRemoteRequest(action: .start, replaceAccountID: replaceAccountID))
        guard let sessionID = startReply.sessionID, !sessionID.isEmpty else {
            throw remoteError(startReply.error, fallback: "Couldn’t start Antigravity sign-in on \(machineName).")
        }
        let deadline = ContinuousClock.now + timeout
        do {
            // 1. Poll until the target machine's `agy` prints the Google OAuth URL.
            var reply = startReply
            while reply.state == .starting {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else {
                    throw ProviderError.unavailable("Antigravity sign-in on \(machineName) timed out. Try again.")
                }
                try await Task.sleep(for: pollInterval)
                reply = try await send(AntigravityRemoteRequest(action: .poll, sessionID: sessionID))
            }
            if reply.state == .failed {
                throw remoteError(reply.error, fallback: "Antigravity couldn’t sign you in on \(machineName).")
            }
            guard reply.state == .waitingForCode, let urlString = reply.authorizationURL,
                  let url = try AntigravityLogin.authorizationURL(in: Data((urlString + "\n").utf8))
            else {
                throw LoginError.invalidResponse
            }

            // 2. Show the link on this device and wait for the user to paste the code or redirect URL, bounded by `deadline`.
            await prompt(.browser(url, acceptsPastedCode: true))
            let remaining = deadline - ContinuousClock.now
            guard remaining > .zero else {
                throw ProviderError.unavailable("Antigravity sign-in on \(machineName) timed out. Try again.")
            }
            let pasted: String? = try await withThrowingTaskGroup(of: String?.self) { group in
                group.addTask {
                    var iterator = pastedCode.makeAsyncIterator()
                    return await iterator.next()
                }
                group.addTask { [machineName] in
                    try await Task.sleep(for: remaining)
                    throw ProviderError.unavailable("Antigravity sign-in on \(machineName) timed out. Try again.")
                }
                defer { group.cancelAll() }
                return try await group.next() ?? nil
            }
            guard let rawCode = pasted else {
                try Task.checkCancellation()
                throw LoginError.cancelled
            }
            let code = rawCode.trimmed
            guard !code.isEmpty, code.utf8.count <= 8192, !code.contains(where: \.isNewline) else {
                throw LoginError.invalidCode
            }

            // 3. Send the code to the target machine and poll until sign-in completes.
            reply = try await send(AntigravityRemoteRequest(
                action: .submitCode, sessionID: sessionID, code: code, label: customLabel
            ))
            while reply.state == .finishing || reply.state == .waitingForCode {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else {
                    throw ProviderError.unavailable("Antigravity sign-in on \(machineName) timed out. Try again.")
                }
                try await Task.sleep(for: pollInterval)
                reply = try await send(AntigravityRemoteRequest(action: .poll, sessionID: sessionID))
            }
            switch reply.state {
            case .done:
                let label = reply.label ?? reply.email ?? ProviderKind.antigravity.displayName
                return (label, .antigravity(AntigravityProfile(id: Self.remoteProfileMarker, email: reply.email)))
            case .failed:
                throw remoteError(reply.error, fallback: "Antigravity couldn’t sign you in on \(machineName).")
            default:
                throw LoginError.invalidResponse
            }
        } catch {
            let cancelRequest = AntigravityRemoteRequest(action: .cancel, sessionID: sessionID)
            if let body = try? JSONEncoder().encode(cancelRequest),
               let request = MachineDirectory.request(host: host, path: MachineServer.antigravityPath, body: body, timeout: 4) {
                Task.detached { _ = await fetch(request) }
            }
            throw error
        }
    }

    static func remove(accountID: String, on host: String, fetch: MachineDirectory.Fetch = MachineDirectory.download) async -> Bool {
        guard let body = try? JSONEncoder().encode(AntigravityRemoteRequest(action: .remove, accountID: accountID)),
              let request = MachineDirectory.request(host: host, path: MachineServer.antigravityPath, body: body, timeout: 10),
              let answer = await fetch(request) else { return false }
        return answer.status == 200 || answer.status == 404
    }

    private func send(_ payload: AntigravityRemoteRequest) async throws -> AntigravityRemoteReply {
        guard let body = try? JSONEncoder().encode(payload),
              let request = MachineDirectory.request(host: host, path: MachineServer.antigravityPath, body: body, timeout: 10),
              let answer = await fetch(request) else {
            throw ProviderError.unavailable("\(machineName) didn’t answer.")
        }
        if let decoded = try? JSONDecoder().decode(AntigravityRemoteReply.self, from: answer.body) {
            if answer.status >= 400, let error = decoded.error {
                throw RemoteAntigravityError(message: error)
            }
            return decoded
        }
        switch answer.status {
        case 400, 404, 501:
            throw ProviderError.unavailable("Update SlopUsage on \(machineName) first.")
        default:
            throw ProviderError.unavailable("\(machineName) couldn’t run Antigravity sign-in.")
        }
    }

    private func remoteError(_ message: String?, fallback: LocalizedStringResource) -> any Error {
        if let message, !message.isEmpty { return RemoteAntigravityError(message: message) }
        return ProviderError.unavailable(fallback)
    }
}
