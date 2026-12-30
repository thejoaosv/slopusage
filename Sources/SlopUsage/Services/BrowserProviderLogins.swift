import Foundation

extension ClaudeLogin: ProviderLogin {
    func login(prompt: @Sendable (LoginPrompt) async -> Void, pastedCode: AsyncStream<String>) async throws -> (label: String, credential: AccountCredential) {
        let pkce = PKCE.generate()
        let state = UUID().uuidString
        let server = try await LoopbackCallbackServer.start(state: state)
        let code = try await authorizeInBrowser(
            Self.authorizeURL, clientID: Self.clientID, scopes: Self.scopes, state: state, pkce: pkce, server: server,
            extraQuery: [URLQueryItem(name: "code", value: "true")],
            prompt: prompt, pastedCode: pastedCode
        )
        let response = try await http.post(Self.tokenURL, json: [
            "grant_type": "authorization_code",
            "client_id": Self.clientID,
            "code": code,
            "state": state,
            "redirect_uri": server.redirectURI,
            "code_verifier": pkce.verifier
        ])
        let token = try response.decoded(OAuthTokenResponse.self)
        let info: ClaudeProfileResponse
        do {
            info = try await http.get(ClaudeUsageClient.profileURL, bearer: token.accessToken).decoded(ClaudeProfileResponse.self)
        } catch {
            AppLog.error(LogTag.auth("claude"), "profile read failed after the token exchange: \(error.logDescription)")
            throw LoginError.failed("Claude didn’t return your profile. Choose Try Again to sign in again.")
        }
        let identity = ClaudeAccountProfile.identity(accountUUID: info.account.uuid, organizationUUID: info.organization?.uuid)
        return (info.account.email ?? info.email ?? ProviderKind.claude.displayName, .oauth(token.tokens(extras: [OAuthTokens.identityKey: identity])))
    }
}

extension CodexLogin: ProviderLogin {
    func login(prompt: @Sendable (LoginPrompt) async -> Void, pastedCode: AsyncStream<String>) async throws -> (label: String, credential: AccountCredential) {
        let pkce = PKCE.generate()
        let state = UUID().uuidString
        guard let server = try? await LoopbackCallbackServer.start(state: state, port: 1455, path: "/auth/callback") else {
            return try await deviceLogin(prompt: prompt)
        }
        let code = try await authorizeInBrowser(
            Self.authorizeURL, clientID: Self.clientID, scopes: Self.scopes, state: state, pkce: pkce, server: server,
            extraQuery: [
                URLQueryItem(name: "id_token_add_organizations", value: "true"),
                URLQueryItem(name: "codex_cli_simplified_flow", value: "true"),
                URLQueryItem(name: "originator", value: "pi")
            ],
            prompt: prompt, pastedCode: pastedCode
        )
        return try await exchange(code: code, verifier: pkce.verifier, redirectURI: server.redirectURI)
    }

    private func deviceLogin(prompt: @Sendable (LoginPrompt) async -> Void) async throws -> (label: String, credential: AccountCredential) {
        let deviceURL = URL(string: "https://auth.openai.com/api/accounts/deviceauth/usercode")!
        let start = try await http.post(deviceURL, json: ["client_id": Self.clientID])
        let device = try start.decoded(CodexDeviceStart.self)
        let verifyURL = URL(string: "https://auth.openai.com/codex/device")!
        await prompt(.deviceCode(userCode: device.userCode, verificationURL: verifyURL))
        let interval = ProviderParse.number(ProviderParse.jsonObject(start.body)?["interval"]) ?? 5
        let deviceToken: CodexDeviceToken = try await DeviceCodePoller.poll(interval: interval, expiresIn: 900) { [http] in
            let url = URL(string: "https://auth.openai.com/api/accounts/deviceauth/token")!
            let response = try await http.post(url, json: [
                "device_auth_id": device.deviceAuthID,
                "user_code": device.userCode
            ])
            if response.isSuccess { return .complete(try response.decoded(CodexDeviceToken.self)) }
            if response.statusCode == 403 || response.statusCode == 404 { return .pending }
            let error = ProviderParse.jsonObject(response.body)?["error"] as? String ?? ""
            if error == "deviceauth_authorization_pending" { return .pending }
            if error == "slow_down" { return .slowDown }
            if error == "expired_token" { return .failed("Device sign-in expired.") }
            return .failed("Device sign-in failed.")
        }
        return try await exchange(
            code: deviceToken.authorizationCode,
            verifier: deviceToken.codeVerifier,
            redirectURI: "https://auth.openai.com/deviceauth/callback"
        )
    }

    private func exchange(code: String, verifier: String, redirectURI: String) async throws -> (label: String, credential: AccountCredential) {
        let response = try await http.postForm(Self.tokenURL, [
            "grant_type": "authorization_code",
            "client_id": Self.clientID,
            "code": code,
            "code_verifier": verifier,
            "redirect_uri": redirectURI
        ])
        let token = try response.decoded(OAuthTokenResponse.self)
        let auth = ProviderParse.jwtPayload(token.accessToken)?["https://api.openai.com/auth"] as? [String: Any]
        let accountID = auth?["chatgpt_account_id"] as? String
        let email = token.idToken.flatMap(ProviderParse.jwtPayload)?["email"] as? String
        var extras: [String: String] = [:]
        extras["chatgpt_account_id"] = accountID
        if let accountID, let email { extras[OAuthTokens.identityKey] = "\(accountID)/\(email)" }
        return (email ?? ProviderKind.codex.displayName, .oauth(token.tokens(extras: extras)))
    }
}

private struct ClaudeProfileResponse: Decodable {
    struct Account: Decodable { let email: String?; let uuid: String }
    struct Organization: Decodable { let uuid: String? }
    let account: Account
    let organization: Organization?
    let email: String?
}

private struct CodexDeviceStart: Decodable {
    let deviceAuthID: String
    let userCode: String
    enum CodingKeys: String, CodingKey {
        case deviceAuthID = "device_auth_id"
        case userCode = "user_code"
    }
}

private struct CodexDeviceToken: Decodable {
    let authorizationCode: String
    let codeVerifier: String
    enum CodingKeys: String, CodingKey {
        case authorizationCode = "authorization_code"
        case codeVerifier = "code_verifier"
    }
}

func authorizeInBrowser(
    _ authorizeURL: URL,
    clientID: String,
    scopes: String,
    state: String,
    pkce: PKCEPair,
    server: LoopbackCallbackServer,
    extraQuery: [URLQueryItem] = [],
    prompt: @Sendable (LoginPrompt) async -> Void,
    pastedCode: AsyncStream<String>
) async throws -> String {
    defer { server.cancel() }
    var components = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
    components.queryItems = [
        URLQueryItem(name: "client_id", value: clientID),
        URLQueryItem(name: "response_type", value: "code"),
        URLQueryItem(name: "redirect_uri", value: server.redirectURI),
        URLQueryItem(name: "scope", value: scopes),
        URLQueryItem(name: "code_challenge", value: pkce.challenge),
        URLQueryItem(name: "code_challenge_method", value: "S256"),
        URLQueryItem(name: "state", value: state)
    ] + extraQuery
    guard let url = components.url else { throw LoginError.invalidResponse }
    await prompt(.browser(url, acceptsPastedCode: true))
    // The browser's callback and a pasted code race; the first wins and the other is cancelled.
    return try await withThrowingTaskGroup(of: String.self) { tasks in
        defer { tasks.cancelAll() }
        tasks.addTask { try await server.waitForCode() }
        tasks.addTask { try authorizationCode(pasted: try await pastedCode.firstPasted(), expectedState: state) }
        guard let code = try await tasks.next() else { throw LoginError.cancelled }
        return code
    }
}

/// The code in what the user pasted: a whole callback URL, a `code#state` pair, or a bare code.
func authorizationCode(pasted value: String, expectedState: String) throws -> String {
    let trimmed = value.trimmed
    let parsed: (code: String?, state: String?)
    // Only a whole callback URL is read for its query: `URL(string:)` also accepts a bare code or
    // a `code#state` pair as a relative URL, which has no query at all.
    if let url = URL(string: trimmed), url.scheme != nil, url.host != nil,
       let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
        parsed = (
            components.queryItems?.first(where: { $0.name == "code" })?.value,
            components.queryItems?.first(where: { $0.name == "state" })?.value
        )
    } else if trimmed.contains("#") {
        let values = trimmed.split(separator: "#", maxSplits: 1).map(String.init)
        parsed = (values.first, values.count > 1 ? values[1] : nil)
    } else {
        parsed = (trimmed, nil)
    }
    guard let code = parsed.code, !code.isEmpty else { throw LoginError.invalidCode }
    guard parsed.state == expectedState else { throw LoginError.invalidState }
    return code
}
