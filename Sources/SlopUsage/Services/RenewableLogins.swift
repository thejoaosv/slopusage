import Foundation

// What renewing a sign-in needs as well as signing in. The main machine renews on Linux and Windows too, where
// nobody signs in, so the sign-ins themselves are in files of their own.

struct ClaudeLogin: Sendable {
    static let clientID = String(data: Data(base64Encoded: "OWQxYzI1MGEtZTYxYi00NGQ5LTg4ZWQtNTk0NGQxOTYyZjVl")!, encoding: .utf8)!
    static let authorizeURL = URL(string: "https://claude.ai/oauth/authorize")!
    static let tokenURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    /// `/api/oauth/usage` and `/api/oauth/profile` gate on `user:profile`. Spending a reset
    /// (`reset_rate_limits`) also needs `user:inference`: Anthropic answers a `user:profile`-only token there
    /// with a 401. Claude Code asks for both. The refresh grant sends the same string.
    static let scopes = "user:profile user:inference"
    /// What a sign-in from before `user:inference` holds; its refresh falls back to this.
    static let profileOnlyScopes = "user:profile"
    var http: any HTTPClient = URLSessionHTTPClient()
}

struct CodexLogin: Sendable {
    static let clientID = "app_EMoamEEZ73f0CkXaXp7hrann"
    static let authorizeURL = URL(string: "https://auth.openai.com/oauth/authorize")!
    static let tokenURL = URL(string: "https://auth.openai.com/oauth/token")!
    static let scopes = "openid profile email offline_access"
    var http: any HTTPClient = URLSessionHTTPClient()
}

struct GrokLogin: Sendable {
    static let clientID = "b1a00492-073a-47ea-816f-4c329264a828"
    static let tokenURL = URL(string: "https://auth.x.ai/oauth2/token")!
    static let scopes = "openid email offline_access grok-cli:access"
    var http: any HTTPClient = URLSessionHTTPClient()
}

/// Amp's device sign-in, the server-side flow `amp login` runs on ampcode.com: it names no client, and
/// Amp's confirm page knows only the codes this flow hands out. The token is a WorkOS token that renews
/// under the Amp CLI's own public client. The account takes the address Amp's usage text reports for it,
/// so the sign-in proves it can read usage.
struct AmpLogin: Sendable {
    static let clientID = "client_01JNSEYM3V0J5AXK4YXNXRXTGP"
    static let authenticateURL = URL(string: "https://authapi.ampcode.com/user_management/authenticate")!
    var http: any HTTPClient = URLSessionHTTPClient()
}

/// OpenCode Console's device sign-in, under the OpenCode CLI's own public client: the flow `opencode` runs to
/// connect a Console account. The token is scoped to the workspace picked on the confirm page and reads
/// both Go usage and the Go plan; the account takes the member's email, and each workspace is its own account.
struct OpenCodeLogin: Sendable {
    static let clientID = "opencode-cli"
    static let tokenURL = URL(string: "https://opencode.ai/console/auth/device/token")!
    /// Where the sign-in keeps the workspace it chose; every read names it.
    static let orgKey = "org_id"
    var http: any HTTPClient = URLSessionHTTPClient()
}

struct CursorLogin: Sendable {
    var http: any HTTPClient = URLSessionHTTPClient()
}

/// Vercel's device sign-in, under the public client of fx, Vercel's own coding agent, which reads Token Pass
/// the same way. It asks for what fx asks for: `openid offline_access`. A Token Pass belongs to a team, so the
/// sign-in checks the teams the account can reach and keeps one with a Token Pass: the account's default team
/// when it has one, else the first Vercel lists. The account takes the team's name, and each team is its own
/// account.
struct VercelLogin: Sendable {
    static let clientID = "cl_zzh5hiOZbwJ9bfqEcYqPIJv3TaPaEYL0"
    static let deviceURL = URL(string: "https://api.vercel.com/login/oauth/device-authorization")!
    static let tokenURL = URL(string: "https://api.vercel.com/login/oauth/token")!
    static let scopes = "openid offline_access"
    /// Where the sign-in keeps the team it chose; every read names it.
    static let teamKey = "team_id"
    /// The most teams the sign-in checks for a Token Pass, including the default team.
    static let maxCheckedTeams = 20
    var http: any HTTPClient = URLSessionHTTPClient()
    var savedTeamID: String?

    static func refresh(_ refreshToken: String, http: any HTTPClient, now: Date) async throws -> OAuthGrant {
        try await OAuthTokenResponse.renewed(refreshToken, clientID: clientID, at: tokenURL, kind: .vercel, http: http).grant(now: now)
    }
}
