# SlopUsage (OpenUsage Fork)

A fork of [OpenUsage](https://github.com/robinebers/openusage) that adds a **Stats** tab with
all-time and windowed coding statistics — inspired by [t3code](https://github.com/pingdotgg/t3code).

### What's New in This Fork

- **Stats tab** alongside Priority and All Usage:
  - **Current Streak & Longest Streak** (with date range and daily active indicator)
  - **All-Time & Windowed Tokens** (`All Time`, `30d`, `7d`, `Today`) with Input / Cache Read / Cache Write / Output / Reasoning mix and cache hit rate
  - **All-Time Spend at API Prices** priced via [LiteLLM's model rate catalog](https://github.com/BerriAI/litellm/blob/main/model_prices_and_context_window.json) (24h cached, with bundled offline fallback) plus prompt cache savings and effective `$/1M`
  - **Peak Day Spend & Peak Day Tokens** (single highest day and date)
  - **16-Week Daily Heatmap** (toggleable between Daily Tokens and Daily Spend, with month headers, quartile intensity scaling, hover/click day inspector with per-provider breakdown, active-day averages, and legend)
  - **Most Used Provider & Most Used Model** plus ranked breakdowns toggleable by Cost or Tokens
  - **Shareable Stats Card** (4× Retina PNG copied to clipboard)
- **[All Your Machines](docs/machines.md)**: one switch shares your accounts, limits and stats between your Macs, iPhone, Linux machines and Windows PCs over Tailscale. Set up each with one command and update them all with one click. One that is always on can [check the limits for the rest](docs/machines.md#choose-a-main-machine)
- **[iPhone App](docs/iphone.md)**: your limits and stats on the go, with Home Screen and Lock Screen widgets. Sign in once and [share it with your Macs](docs/machines.md#share-your-sign-ins) over Tailscale. Build it from source for now
- **[Wrapped](docs/wrapped.md)**: your year with AI as a short story, with a card to share. On the dashboard in December and January
- **Combined Data Sources**:
  - Incremental local log & database scanning (toggleable in **Settings → Privacy**) for **Claude Code**, **Codex**, **GitHub Copilot CLI**, **OpenCode**, **Antigravity** (app, CLI, and T3 Code), **Pi**, **Muse**, and **Grok**
  - Persistent disk storage of SlopUsage's provider API histories (**Cursor**, **OpenRouter**, **Capy**, **Ollama**, **Codex**) so history beyond 30 days accumulates permanently without double-counting
- **No Telemetry**: the upstream analytics and crash reporting are removed.

---

Track your AI coding subscriptions from the macOS menu bar.
The dashboard opens above the current app’s windows.

See what needs attention on **Priority**. Open **All Usage** for every account, limit, and balance.
Click **Customize** to hide rows and drag them into order. The [menu bar](docs/menu-bar.md) shows
session and weekly limits in the same order. When space is tight, your first readings stay in view.
Hidden readings keep their settings, even when you [unify accounts](docs/dashboard.md#unify-multiple-accounts).

Upgrading from 0.8.1? [Priority pins for your current accounts carry over](docs/menu-bar.md#upgrading-from-081).
The beta keeps a separate layout so you can go back.

| Priority | All Usage | Stats |
| --- | --- | --- |
| <picture><source media="(prefers-color-scheme: dark)" srcset="assets/priority-dark.jpg"><img src="assets/priority-light.jpg" alt="Limits running out, to use before they reset, and used up in Priority" width="270"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="assets/all-usage-dark.jpg"><img src="assets/all-usage-light.jpg" alt="Claude, ChatGPT and Grok Build limits in All Usage" width="270"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="assets/stats-dark.jpg"><img src="assets/stats-light.jpg" alt="Spend, streaks, peak days and a heatmap across all machines in Stats" width="270"></picture> |

[Settings](docs/settings.md) has a tab for each part of the app:

| Settings | Machines | Alerts |
|---|---|---|
| <picture><source media="(prefers-color-scheme: dark)" srcset="assets/settings-dark.jpg"><img src="assets/settings-light.jpg" alt="Settings, with Accounts and Machines above a page for each kind of setting" width="270"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="assets/machines-dark.jpg"><img src="assets/machines-light.jpg" alt="One switch that shares everything, above the machines, their versions and a connected iPhone" width="270"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="assets/settings-alerts-dark.jpg"><img src="assets/settings-alerts-light.jpg" alt="Warning and critical thresholds, and a switch per alert" width="270"></picture> |

<img src="assets/wrapped.webp" alt="Four slides of Wrapped: tokens per month, providers per month, the busiest hour, and the card to share" width="820">

## Installation

Download the DMG from the [latest release](https://github.com/thejoaosv/slopusage/releases/latest), open
it, and drag SlopUsage to your Applications folder. The app updates itself through the
[signed update feed](docs/updates.md#where-updates-come-from).

Requires macOS 15 (Sequoia) or later, on Apple Silicon or Intel.

## Supported Providers

- **[Claude](docs/providers.md#claude)**: session, weekly, model limits, extra usage (Enterprise spend), rate-limit resets
- **[ChatGPT](docs/providers.md#chatgpt)**: session, weekly, Spark, extra usage, credit limit, rate-limit resets, daily tokens
- **[Grok Build](docs/providers.md#grok-build)**: total usage, model usage, extra usage, requests, credits, daily spend and tokens
- **[Amp](docs/providers.md#amp)**: agent usage, orb hours, Amp Free, credits
- **[Antigravity](docs/providers.md#antigravity)**: Gemini, Argon, and Claude/GPT limits via `agy` 1.5.22 or later.
  SlopUsage supports mise installs. Each account uses its own private CLI profile.
- **[Capy](docs/providers.md#capy)**: organization credits, reviews, machine minutes, and daily API value, tokens and top models
- **[Copilot](docs/providers.md#copilot)**: credits, extra usage, chat, completions, organization billing, GitHub Enterprise on GHE.com
- **[Devin](docs/providers.md#devin)**: daily and weekly quota, extra usage
- **[Grok](docs/providers.md#grok)**: weekly limit, extra usage
- **[Muse Code](docs/providers.md#muse-code)**: session, weekly
- **[Ollama](docs/providers.md#ollama)**: session, weekly, monthly, extra usage, daily usage and tokens
- **[OpenCode](docs/providers.md#opencode)**: session, weekly, monthly via Console sign-in or a Go API key
- **[OpenRouter](docs/providers.md#openrouter)**: balance, spend, key limit, budget
- **[Vercel](docs/providers.md#vercel)**: Token Pass monthly usage, 5-hour window and AI Gateway balance. Sign-in checks listed teams even if Vercel can’t find your profile.
- **[Z.ai](docs/providers.md#zai)**: session, weekly, web searches, rate-limit resets
- **[CLIProxyAPI hubs](docs/cliproxyapi.md)**: every Claude, ChatGPT, Devin, and Grok login on
  a [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI) server

Add your accounts from the app's Accounts screen. SlopUsage never reads other tools'
credentials. The Stats tab reads their local usage logs, which you can turn off in Settings → Privacy.
See [Accounts](docs/accounts.md). Coming from 0.7.x? See [Upgrading from 0.7.x](docs/settings.md#upgrading-from-07x).

## Features

- **Menu bar.** Show up to three accounts by default. The [starting readings](docs/menu-bar.md#what-appears)
  follow your plan. For example, a Claude account with only Weekly shows Weekly on its own.
  Change **Max Accounts Shown** or **Show Priority Only** in [Settings → Menu Bar](docs/settings.md#menu-bar).
  Right-click a reading in All Usage to add or remove it.
- **Priority.** What's running low, what's used up, and which accounts need you.
- **All Usage.** Every account and limit in one place, with resets, your pace, and an optional mark
  where an even pace would be.
- **Your layout.** Drag providers, accounts, and readings into order. Hide anything you don’t track.
- **Disable accounts.** Pause an account without losing its sign-in or settings. Turning it back on
  respects [provider rate limits](docs/refreshing.md#when-a-fetch-fails).
- **Unify multiple accounts.** Show your Claude or ChatGPT accounts as one card, with one bar per limit.
- **Rate-limit resets.** See and spend Claude, ChatGPT, and Z.ai resets.
- **Share.** Copy a picture of your usage to the clipboard.
- **Notifications.** A heads-up before a limit runs out, or before a weekly limit resets with most of
  it unused.
- **Priority limits.** Choose how much left turns a limit orange or red, see limits you're burning
  through too fast while they still have plenty left, and see limits about to reset mostly unused.
- **Global shortcut.** Toggle the panel from anywhere.
- **Languages.** Follows your macOS language; English and Simplified Chinese are supported.
- **[Command line](docs/cli.md).** Print cached usage for enabled accounts as JSON. With
  `slopusage --refresh`, the running app reuses readings less than 60 seconds old and updates older ones.
  The command warns you when a provider's rate limit prevents an update.
- **[Automatic updates](docs/updates.md).** Signed, notarized updates, with an optional beta channel.
- **[Proxy support](docs/proxy.md).** Route provider requests through a SOCKS5, HTTP, or HTTPS proxy.

## Documentation

How everything works is in [docs/](docs/README.md).

## License

[MIT](LICENSE)

---

<details>
<summary><strong>Build from source</strong></summary>

```sh
./script/build_and_run.sh   # build and launch the dev app from dist/
```

The dev app has its own bundle identifier, so it runs beside an installed SlopUsage. See
[debugging](docs/debugging.md).

[AGENTS.md](AGENTS.md) has the build and test commands and the conventions. To learn the code, read
the [architecture overview](docs/architecture.md) and [adding a provider](docs/adding-a-provider.md).

</details>

<details>
<summary><strong>Releasing</strong></summary>

Create the GitHub Release for the tag as a draft with its notes, then push a `v*` tag on `main` to
build, sign, notarize, and publish it. A tag without a release that has notes fails before the build.

- A plain tag (`v0.8.0`) ships to everyone.
- A pre-release tag (`v0.8.0-beta.1`) ships to the beta channel.

The pipeline is [release.yml](.github/workflows/release.yml), and the steps are in the
`release-swift` skill.

### Release setup (one-time)

The workflow needs these repository secrets (Settings → Secrets and variables → Actions):

| Secret                       | What it is                                                            |
| ---------------------------- | --------------------------------------------------------------------- |
| `APPLE_CERTIFICATE`          | base64 of your Developer ID Application `.p12`                        |
| `APPLE_CERTIFICATE_PASSWORD` | the password set when exporting that `.p12`                           |
| `APPLE_ID`                   | the Apple ID email used for notarization                              |
| `APPLE_PASSWORD`             | an app-specific password for that Apple ID                            |
| `APPLE_TEAM_ID`              | your Apple Developer team ID                                          |
| `SPARKLE_PUBLIC_KEY`         | base64 EdDSA public key, baked into the build as `SUPublicEDKey`      |
| `SPARKLE_PRIVATE_KEY`        | base64 EdDSA private key used to sign the DMG                         |

- Export the Developer ID Application certificate, with its private key, from Keychain Access as a
  `.p12`. Then run `base64 -i DeveloperID.p12 | pbcopy`.
- Create the app-specific password at appleid.apple.com → Sign-In and Security → App-Specific
  Passwords.
- Generate the Sparkle key pair once with Sparkle's `generate_keys` tool. If the two keys don't match,
  signing is silently skipped.
- Keep the repository public, because Sparkle fetches the DMG and appcast anonymously. After the first
  release, confirm that Settings → Pages → Source is GitHub Actions; `deploy-pages.yml` publishes `gh-pages`.

</details>

<details>
<summary><strong>Contributing</strong></summary>

Pull requests are issue-first:

1. Comment on an issue.
2. Wait for a maintainer to add the `approved` label and assign it to you.
3. Open your PR with `Fixes #123`.

Automation closes external PRs that skip this. Read [CONTRIBUTING.md](CONTRIBUTING.md) first. Report
security issues privately per [SECURITY.md](SECURITY.md). The OpenUsage name and logo belong to the
upstream project and are covered by its [trademark policy](TRADEMARK.md).

</details>
