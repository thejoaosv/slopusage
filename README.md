<div align="center">

# SlopUsage

**Native, local-first AI usage & limits tracker for macOS, iOS, Linux, and Windows.**

Track rate limits, streaks, token spend, and 16-week heatmaps across all your AI coding subscriptions and machines — with zero cloud servers and zero telemetry.

[Website](https://zulelabs.github.io/slopusage/) · [Download Latest Release](https://github.com/zulelabs/slopusage/releases/latest) · [Privacy](docs/privacy.md) · [Documentation](docs/README.md)

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/hero-showcase-dark.jpg">
  <img src="assets/hero-showcase-light.jpg" alt="SlopUsage on macOS menu bar and iPhone showing Priority, All Usage, and Stats" width="900">
</picture>

</div>

---

## Privacy & Local-First

Your credentials, prompts, and usage history stay on **your own machines**. SlopUsage has no backend, no user accounts, and no cloud relay.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/privacy-architecture-dark.png">
    <img src="assets/privacy-architecture-light.png" alt="Local-First and Zero-Cloud architecture: your devices sync end-to-end encrypted over Tailscale and connect directly to AI providers" width="880">
  </picture>
</p>

| Guarantee | How SlopUsage enforces it |
| --- | --- |
| **No SlopUsage cloud** | Devices talk directly to AI providers over HTTPS. Nothing is proxied through or stored on third-party servers. |
| **Zero telemetry** | No analytics, no usage tracking, no crash reporting SDKs. |
| **Zero credential scraping** | SlopUsage only uses accounts you explicitly add. It never reads Keychain items, auth files, or environment variables from other tools. |
| **End-to-end encrypted peer sync** | Optional **Share Between Machines** runs strictly over your private [Tailscale](https://tailscale.com) tailnet, sealed with a key only your devices hold. |
| **Prompts & project names stay local** | Multi-machine sync exchanges aggregated token/cost totals only — never chat transcripts, file paths, or repo names. |
| **Opt-in local logs & Privacy Mode** | Local usage log scanning can be toggled off anytime in **Settings → Privacy**, and **Privacy Mode** hides account names and usage during screen sharing. |

Read the full security & storage breakdown in [docs/privacy.md](docs/privacy.md).

---

## macOS Menu Bar

Opens right above your active window. Check **Priority** for what is running low or used up, **All Usage** for every account and reset timer, and **Stats** for all-time API spend, streaks, cache savings, and a 16-week daily heatmap.

| Priority | All Usage | Stats |
| :---: | :---: | :---: |
| <picture><source media="(prefers-color-scheme: dark)" srcset="assets/priority-dark.jpg"><img src="assets/priority-light.jpg" alt="Limits running out, to use before they reset, and used up in Priority" width="270"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="assets/all-usage-dark.jpg"><img src="assets/all-usage-light.jpg" alt="Claude, ChatGPT, and Grok Build limits in All Usage" width="270"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="assets/stats-dark.jpg"><img src="assets/stats-light.jpg" alt="Spend, streaks, peak days, and 16-week heatmap in Stats" width="270"></picture> |

| Settings | Machines | Alerts |
| :---: | :---: | :---: |
| <picture><source media="(prefers-color-scheme: dark)" srcset="assets/settings-dark.jpg"><img src="assets/settings-light.jpg" alt="Settings with Accounts and Machines above a page for each category" width="270"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="assets/machines-dark.jpg"><img src="assets/machines-light.jpg" alt="One switch for Share Between Machines, connected devices, and one-click updates" width="270"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="assets/settings-alerts-dark.jpg"><img src="assets/settings-alerts-light.jpg" alt="Warning and critical thresholds, plus switches for each alert" width="270"></picture> |

---

## iPhone App & Widgets

Take your limits and cross-machine stats everywhere with the native iOS app plus **Home Screen** and **Lock Screen** widgets. Widgets prioritize exhausted and tightest limits first, suppress blocked session windows when a weekly limit is exhausted, and support every account — including remote Antigravity accounts.

| Priority | All Usage | Stats | Machines |
| :---: | :---: | :---: | :---: |
| <picture><source media="(prefers-color-scheme: dark)" srcset="assets/ios-priority-dark.jpg"><img src="assets/ios-priority-light.jpg" alt="SlopUsage iOS Priority tab" width="200"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="assets/ios-all-usage-dark.jpg"><img src="assets/ios-all-usage-light.jpg" alt="SlopUsage iOS All Usage tab" width="200"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="assets/ios-stats-dark.jpg"><img src="assets/ios-stats-light.jpg" alt="SlopUsage iOS Stats tab with 16-week heatmap" width="200"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="assets/ios-machines-dark.jpg"><img src="assets/ios-machines-light.jpg" alt="SlopUsage iOS Machines screen" width="200"></picture> |

See [docs/iphone.md](docs/iphone.md) to build and install the iOS app on your iPhone.

---

## Stats & Year in Review

- **All-Time & Windowed Stats** (`All Time`, `30d`, `7d`, `Today`) combining local usage logs (**Claude Code**, **Codex**, **GitHub Copilot CLI**, **OpenCode**, **Antigravity**, **Pi**, **Muse**, **Grok**) with persisted provider API histories (**Cursor**, **OpenRouter**, **Capy**, **Ollama**, **Codex**).
- **API Spend & Cache Savings** priced via [LiteLLM's model rate catalog](https://github.com/BerriAI/litellm/blob/main/model_prices_and_context_window.json) (24h cached, with bundled offline fallback), showing effective `$/1M`, cache hit rate, and prompt cache savings.
- **Streaks, Peak Days & 16-Week Heatmap** toggleable between Tokens and Cost, with per-day provider breakdowns and a one-click 4× Retina shareable stats card.
- **[Wrapped](docs/wrapped.md)** — your year with AI as an interactive story with a shareable summary card (available in December and January).

<p align="center">
  <img src="assets/wrapped.webp" alt="Four slides of Wrapped: tokens per month, providers per month, busiest hour, and shareable summary card" width="820">
</p>

---

## All Your Machines

Turn on **Share Between Machines** once to keep accounts, limits, and combined stats in sync across your Macs, iPhone, Linux servers, and Windows PCs over Tailscale.

- **[Main Machine](docs/machines.md#choose-a-main-machine)** — designate one always-on machine (Linux, Windows, or Mac) to check limits, renew sign-ins, refresh resets, and aggregate stats for every other device. If it goes offline, each device falls back to checking directly.
- **One-Command Setup & One-Click Updates** — add a Linux or Windows machine in seconds and update your whole fleet from **Settings → Machines**.

```sh
# Linux (systemd user/system daemon)
curl -fsSL https://zulelabs.github.io/slopusage/install.sh | sh
```

```powershell
# Windows (64-bit)
irm https://zulelabs.github.io/slopusage/install.ps1 | iex
```

See [docs/machines.md](docs/machines.md) for details.

---

## Installation

### macOS

Download the signed, notarized DMG from the [latest release](https://github.com/zulelabs/slopusage/releases/latest), open it, and drag **SlopUsage** to **Applications**. Updates arrive automatically through the [signed Sparkle feed](docs/updates.md#where-updates-come-from).

> Requires **macOS 15 (Sequoia)** or later on Apple Silicon or Intel.

### iOS

Build and install from source via Xcode (`./script/build_ios.sh`). See [docs/iphone.md](docs/iphone.md).

### Linux & Windows

Use the one-line installers above or grab the static binaries directly from [Releases](https://github.com/zulelabs/slopusage/releases/latest).

---

## Supported Providers

| Provider | Tracked Metrics |
| --- | --- |
| **[Claude](docs/providers.md#claude)** | Session, weekly, model limits, extra usage (Enterprise spend), rate-limit resets |
| **[ChatGPT](docs/providers.md#chatgpt)** | Session, weekly, Spark, extra usage, credit limit, rate-limit resets, daily tokens |
| **[Antigravity](docs/providers.md#antigravity)** | Gemini, Argon, and Claude/GPT limits via `agy` 1.5.22+ (private per-account profiles on macOS, Linux, and Windows) |
| **[Grok Build](docs/providers.md#grok-build)** | Total usage, model usage, extra usage, requests, credits, daily spend & tokens |
| **[Copilot](docs/providers.md#copilot)** | Credits, extra usage, chat, completions, organization billing, GHE.com |
| **[OpenCode](docs/providers.md#opencode)** | Session, weekly, monthly via Console sign-in or Go API key |
| **[Z.ai](docs/providers.md#zai)** | Session, weekly, web searches, rate-limit resets |
| **[Amp](docs/providers.md#amp)** | Agent usage, orb hours, Amp Free, credits |
| **[Capy](docs/providers.md#capy)** | Organization credits, reviews, machine minutes, daily API value, tokens & top models |
| **[Devin](docs/providers.md#devin)** | Daily and weekly quota, extra usage |
| **[Grok](docs/providers.md#grok)** | Weekly limit, extra usage |
| **[Muse Code](docs/providers.md#muse-code)** | Session, weekly |
| **[Ollama](docs/providers.md#ollama)** | Session, weekly, monthly, extra usage, daily usage & tokens |
| **[OpenRouter](docs/providers.md#openrouter)** | Balance, spend, key limit, budget |
| **[Vercel](docs/providers.md#vercel)** | Token Pass monthly usage, 5-hour window, AI Gateway balance |
| **[CLIProxyAPI hubs](docs/cliproxyapi.md)** | Claude, ChatGPT, Devin, and Grok logins mirrored from a [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI) server |

---

## Highlights

- **Menu bar strip** — pin up to three accounts (or Priority-only) right in the macOS menu bar with customizable ordering and pace indicators ([docs/menu-bar.md](docs/menu-bar.md)).
- **Unified accounts** — merge multiple Claude or ChatGPT accounts into a single card with combined bars.
- **Rate-limit resets** — view and spend Claude, ChatGPT, and Z.ai resets with immediate main-machine recheck.
- **Smart alerts** — warning and critical thresholds, burning-fast pace alerts, and use-it-or-lose-it reminders before weekly resets.
- **Command line** — print cached usage for enabled accounts as JSON or trigger refreshes with `slopusage --refresh` ([docs/cli.md](docs/cli.md)).
- **Global shortcut, Proxy & Localization** — toggle from anywhere, route requests through SOCKS5/HTTP/HTTPS proxies ([docs/proxy.md](docs/proxy.md)), and follow macOS/iOS language settings (English & Simplified Chinese).

---

## Documentation

Full guides for every part of the app live in [docs/](docs/README.md).

---

<details>
<summary><strong>Build from source</strong></summary>

```sh
./script/build_and_run.sh   # build and launch the dev app from dist/
```

The dev app uses its own bundle identifier so it runs alongside an installed SlopUsage. See [docs/debugging.md](docs/debugging.md).

[AGENTS.md](AGENTS.md) documents build/test commands and conventions. See [docs/architecture.md](docs/architecture.md) and [docs/adding-a-provider.md](docs/adding-a-provider.md) for the codebase structure.

</details>

<details>
<summary><strong>Releasing</strong></summary>

Create the GitHub Release for the tag as a draft with its notes, then push a `v*` tag on `main` to build, sign, notarize, and publish it. A tag without a release that has notes fails before the build.

- A plain tag (`v0.18.0`) ships to the stable channel.
- A pre-release tag (`v0.18.0-beta.1`) ships to the Early Access beta channel.

The pipeline is [.github/workflows/release.yml](.github/workflows/release.yml), and the steps are in `.agents/skills/release-swift/SKILL.md`.

### Release setup (one-time)

Configure these repository secrets in **Settings → Secrets and variables → Actions**:

| Secret | What it is |
| --- | --- |
| `APPLE_CERTIFICATE` | Base64 of your Developer ID Application `.p12` |
| `APPLE_CERTIFICATE_PASSWORD` | Password set when exporting that `.p12` |
| `APPLE_ID` | Apple ID email used for notarization |
| `APPLE_PASSWORD` | App-specific password for that Apple ID |
| `APPLE_TEAM_ID` | Apple Developer Team ID |
| `SPARKLE_PUBLIC_KEY` | Base64 EdDSA public key baked into the build as `SUPublicEDKey` |
| `SPARKLE_PRIVATE_KEY` | Base64 EdDSA private key used to sign the DMG |

Keep the repository public so Sparkle can fetch releases and `appcast.xml` anonymously, and set **Settings → Pages → Source** to **GitHub Actions** (`deploy-pages.yml` publishes `site/` and `gh-pages`).

</details>

<details>
<summary><strong>Contributing</strong></summary>

Pull requests are issue-first:

1. Comment on an issue.
2. Wait for a maintainer to add the `approved` label and assign it to you.
3. Open your PR with `Fixes #123`.

Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a PR. Report security issues privately per [SECURITY.md](SECURITY.md).

</details>

---

## License & Credits

Licensed under the [MIT License](LICENSE).

Originally forked from [OpenUsage](https://github.com/robinebers/openusage) by Robin Ebers; Stats inspired by [t3code](https://github.com/pingdotgg/t3code).
