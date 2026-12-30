import Foundation

extension HTTPResponse {
    /// A sign-in step's answer: a non-2xx status fails the sign-in with its status.
    func decoded<T: Decodable>(_ type: T.Type) throws -> T {
        guard isSuccess else { throw LoginError.requestFailed(statusCode) }
        return try JSONDecoder().decode(type, from: body)
    }
}

struct OAuthTokenResponse: Decodable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Double?
    let idToken: String?
    /// The workspace an OpenCode Console sign-in is scoped to.
    let orgID: String?
    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case idToken = "id_token"
        case orgID = "org_id"
    }

    func grant(now: Date) -> OAuthGrant {
        OAuthGrant(accessToken: accessToken, refreshToken: refreshToken, expiresAt: expiresIn.map { now.addingTimeInterval($0) })
    }

    func tokens(extras: [String: String]) -> OAuthTokens {
        OAuthTokens(accessToken: accessToken, refreshToken: refreshToken, expiresAt: grant(now: Date()).expiresAt, extras: extras)
    }
}

extension OAuthTokenResponse {
    /// Only a refusal of the refresh token itself is an expired sign-in; an outage, a rate limit, or a
    /// malformed answer fails this refresh like any provider request, so the next pass renews again.
    init(renewal response: HTTPResponse, kind: ProviderKind) throws {
        if [400, 401, 403].contains(response.statusCode), let code = Self.errorCode(response.body),
           ["invalid_grant", "refresh_token_expired", "refresh_token_reused", "refresh_token_invalidated"].contains(code) {
            AppLog.warn(.auth, "\(kind.rawValue) sign-in renewal refused: \(code)")
            throw ProviderError.signInExpired(kind)
        }
        guard response.isSuccess else { throw ProviderError.failed(response) }
        guard let token = try? JSONDecoder().decode(Self.self, from: response.body), !token.accessToken.isEmpty else {
            throw ProviderError.invalidResponse
        }
        self = token
    }

    /// The refresh grant as the Codex and Grok clients send it: these three fields in this order, and no
    /// `Accept` header.
    static func renewed(
        _ refreshToken: String, clientID: String, at tokenURL: URL, kind: ProviderKind, http: any HTTPClient
    ) async throws -> OAuthTokenResponse {
        let body =
            "grant_type=refresh_token" +
            "&client_id=\(clientID.urlFormEncoded)" +
            "&refresh_token=\(refreshToken.urlFormEncoded)"
        let response = try await http.send(HTTPRequest(
            method: "POST", url: tokenURL, headers: ["Content-Type": "application/x-www-form-urlencoded"], body: Data(body.utf8)
        ))
        return try OAuthTokenResponse(renewal: response, kind: kind)
    }

    /// RFC 6749 sends `error` as a string; OpenAI also sends `error.code` or a top-level `code`.
    static func errorCode(_ body: Data) -> String? {
        let json = ProviderParse.jsonObject(body)
        let error = json?["error"]
        return error as? String ?? (error as? [String: Any])?["code"] as? String ?? json?["code"] as? String
    }
}

struct OAuthGrant: Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?
}

enum LoginError: UserFacingError, Sendable {
    case cancelled
    case invalidResponse
    case requestFailed(Int)
    case invalidState
    case invalidCode
    case listenerFailed(String)
    case invalidCallback
    case authorizationFailed(String)
    case failed(LocalizedStringResource)

    var message: LocalizedStringResource {
        switch self {
        case .cancelled: "Sign-in was cancelled."
        case .invalidResponse: "The sign-in service returned an invalid response."
        case .requestFailed(let status): "Sign-in failed with HTTP \(status)."
        case .invalidState: "The sign-in response did not match this request."
        case .invalidCode: "The authorization code was invalid."
        case .listenerFailed(let detail): "Could not start the sign-in callback: \(detail)"
        case .invalidCallback: "The sign-in callback request was invalid."
        case .authorizationFailed(let error): "Authorization failed: \(error)"
        case .failed(let message): message
        }
    }
}

extension AsyncStream<String> {
    /// The first value the user pastes, trimmed: cancelled when the stream ends without one, an invalid code
    /// when it's blank.
    func firstPasted() async throws -> String {
        var iterator = makeAsyncIterator()
        guard let value = await iterator.next() else { throw LoginError.cancelled }
        guard let pasted = value.trimmed.nilIfEmpty else { throw LoginError.invalidCode }
        return pasted
    }
}
