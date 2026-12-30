import Foundation

/// Handles non-blocking remote Antigravity CLI sign-in and removal requests arriving on `POST /v1/antigravity`.
/// Each request returns immediately so `MachineServer`'s accept loop never blocks while `agy` runs.
@MainActor
final class AntigravitySignInServer {
    private static let sessionTTL: TimeInterval = 11 * 60
    private static let maxActiveSessions = 3
    private static let maxRetainedSessions = 10
    private static let maxFieldBytes = 256

    private final class Session {
        let id: String
        let createdAt: Date
        let replaceAccountID: String?
        var state: AntigravityRemoteReply.State = .starting
        var authorizationURL: String?
        var customLabel: String?
        var accountID: String?
        var label: String?
        var email: String?
        var error: String?
        var codeContinuation: AsyncStream<String>.Continuation?
        var task: Task<Void, Never>?

        init(id: String, createdAt: Date, replaceAccountID: String?) {
            self.id = id
            self.createdAt = createdAt
            self.replaceAccountID = replaceAccountID
        }

        var isActive: Bool {
            state == .starting || state == .waitingForCode || state == .finishing
        }

        func cancel() {
            codeContinuation?.finish()
            codeContinuation = nil
            task?.cancel()
            task = nil
        }

        var reply: AntigravityRemoteReply {
            AntigravityRemoteReply(
                state: state, sessionID: id, authorizationURL: authorizationURL,
                accountID: accountID, label: label, email: email, error: error
            )
        }
    }

    private let makeLogin: () -> AntigravityLogin
    private let saveAccount: @MainActor (_ label: String, _ credential: AccountCredential, _ replaceCardID: String?) async throws -> Account
    private let removeAccount: @MainActor (_ cardID: String) throws -> Bool
    private let finishSignIn: @MainActor (_ credential: AccountCredential, _ cli: AntigravityCLI) -> Void
    private let now: () -> Date
    private var sessions: [String: Session] = [:]

    init(
        makeLogin: @escaping () -> AntigravityLogin = { AntigravityLogin() },
        saveAccount: @escaping @MainActor (_ label: String, _ credential: AccountCredential, _ replaceCardID: String?) async throws -> Account,
        removeAccount: @escaping @MainActor (_ cardID: String) throws -> Bool,
        finishSignIn: @escaping @MainActor (_ credential: AccountCredential, _ cli: AntigravityCLI) -> Void,
        now: @escaping () -> Date = Date.init
    ) {
        self.makeLogin = makeLogin
        self.saveAccount = saveAccount
        self.removeAccount = removeAccount
        self.finishSignIn = finishSignIn
        self.now = now
    }

    func handle(_ body: Data) -> (status: String, body: Data) {
        pruneExpired()
        guard let request = try? JSONDecoder().decode(AntigravityRemoteRequest.self, from: body) else {
            return encode("400 Bad Request", AntigravityRemoteReply(state: .failed, error: String(localized: "Invalid request.")))
        }
        switch request.action {
        case .start:
            if let replaceID = request.replaceAccountID, !isBoundedField(replaceID) {
                return encode("400 Bad Request", AntigravityRemoteReply(state: .failed, error: String(localized: "Invalid request.")))
            }
            return start(replaceAccountID: request.replaceAccountID?.trimmed)
        case .poll:
            guard let id = request.sessionID, isBoundedField(id), let session = sessions[id] else {
                return encode("404 Not Found", AntigravityRemoteReply(state: .failed, error: String(localized: "Sign-in session expired. Try again.")))
            }
            return encode("200 OK", session.reply)
        case .submitCode:
            guard let id = request.sessionID, isBoundedField(id), let session = sessions[id] else {
                return encode("404 Not Found", AntigravityRemoteReply(state: .failed, error: String(localized: "Sign-in session expired. Try again.")))
            }
            if let label = request.label, !isBoundedField(label) {
                return encode("400 Bad Request", AntigravityRemoteReply(state: .failed, sessionID: id, error: String(localized: "Invalid request.")))
            }
            guard session.state == .waitingForCode, let continuation = session.codeContinuation else {
                return encode("409 Conflict", AntigravityRemoteReply(state: .failed, sessionID: id, error: String(localized: "Sign-in session isn’t waiting for a code.")))
            }
            guard let code = request.code?.trimmed, !code.isEmpty, code.utf8.count <= 8192, !code.contains(where: \.isNewline) else {
                return encode("400 Bad Request", AntigravityRemoteReply(state: .failed, sessionID: id, error: String(localized: "Invalid authorization code.")))
            }
            session.customLabel = request.label?.trimmed
            session.state = .finishing
            session.codeContinuation = nil
            continuation.yield(code)
            continuation.finish()
            return encode("200 OK", session.reply)
        case .cancel:
            if let id = request.sessionID, isBoundedField(id), let session = sessions.removeValue(forKey: id) {
                session.cancel()
            }
            return encode("200 OK", AntigravityRemoteReply(state: .cancelled, sessionID: request.sessionID))
        case .remove:
            guard let accountID = request.accountID?.trimmed, !accountID.isEmpty, isBoundedField(accountID) else {
                return encode("400 Bad Request", AntigravityRemoteReply(state: .failed, error: String(localized: "Missing account ID.")))
            }
            do {
                let removed = try removeAccount(accountID)
                return encode(removed ? "200 OK" : "404 Not Found", AntigravityRemoteReply(state: .removed, accountID: accountID))
            } catch {
                return encode("500 Internal Server Error", AntigravityRemoteReply(state: .failed, error: error.localizedDescription))
            }
        }
    }

    private func start(replaceAccountID: String?) -> (status: String, body: Data) {
        let active = sessions.values.filter(\.isActive)
        if active.count >= Self.maxActiveSessions {
            return encode("429 Too Many Requests", AntigravityRemoteReply(state: .failed, error: String(localized: "Too many Antigravity sign-ins are already in progress.")))
        }
        trimRetainedSessions()
        let id = UUID().uuidString
        let replace = replaceAccountID.flatMap { $0.isEmpty ? nil : $0 }
        let session = Session(id: id, createdAt: now(), replaceAccountID: replace)
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        session.codeContinuation = continuation
        let login = makeLogin()
        let server = self
        session.task = Task { [weak server] in
            do {
                let result = try await login.login(prompt: { [weak server] prompt in
                    await MainActor.run {
                        guard let session = server?.sessions[id], case .browser(let url, _) = prompt else { return }
                        session.authorizationURL = url.absoluteString
                        session.state = .waitingForCode
                    }
                }, pastedCode: stream)
                guard let server, let session = server.sessions[id], !Task.isCancelled else {
                    if case .antigravity(let profile) = result.credential { try? login.cli.remove(profile: profile.id) }
                    return
                }
                defer { server.finishSignIn(result.credential, login.cli) }
                let chosenLabel = session.customLabel.flatMap { $0.isEmpty ? nil : $0 } ?? result.label
                let saved = try await server.saveAccount(chosenLabel, result.credential, session.replaceAccountID)
                session.accountID = saved.cardID
                session.label = saved.label
                if case .antigravity(let profile) = result.credential { session.email = profile.email }
                session.state = .done
            } catch {
                guard let server, let session = server.sessions[id], !Task.isCancelled else { return }
                session.codeContinuation?.finish()
                session.codeContinuation = nil
                session.error = error.localizedDescription
                session.state = .failed
            }
        }
        sessions[id] = session
        return encode("202 Accepted", session.reply)
    }

    private func isBoundedField(_ value: String) -> Bool {
        value.utf8.count <= Self.maxFieldBytes && !value.contains(where: \.isNewline)
    }

    private func pruneExpired() {
        let cutoff = now().addingTimeInterval(-Self.sessionTTL)
        for (id, session) in sessions where session.createdAt < cutoff {
            session.cancel()
            sessions.removeValue(forKey: id)
        }
    }

    private func trimRetainedSessions() {
        guard sessions.count >= Self.maxRetainedSessions else { return }
        let finished = sessions.values.filter { !$0.isActive }.sorted { $0.createdAt < $1.createdAt }
        for session in finished where sessions.count >= Self.maxRetainedSessions {
            sessions.removeValue(forKey: session.id)
        }
    }

    private func encode(_ status: String, _ reply: AntigravityRemoteReply) -> (String, Data) {
        (status, (try? JSONEncoder().encode(reply)) ?? Data())
    }
}
