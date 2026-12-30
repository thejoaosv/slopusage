# Share between machines

One switch shares your accounts, sign-ins, limits and stats between all your devices: Macs, Linux machines,
Windows PCs and your [iPhone](iphone.md). They find each other over [Tailscale](https://tailscale.com), so each
one needs Tailscale and the same Tailscale account.

## Set up

1. On your Mac, open **Settings → Machines** and turn on **Share Between Machines**. Your
   other machines appear below it.
2. For each Linux or Windows machine, click **Copy Command** and run it there once:

   ```sh
   # Linux
   curl -fsSL https://thejoaosv.github.io/slopusage/install.sh | sh
   ```

   ```powershell
   # Windows, in PowerShell
   irm https://thejoaosv.github.io/slopusage/install.ps1 | iex
   ```

3. On another Mac, install SlopUsage and turn on **Share Between Machines** there too. Then click **Allow** on the
   first one, in **Settings → Machines**.
4. For an iPhone, choose **Add iPhone…** and scan the code.

If Tailscale is off when you turn it on, sharing starts once it is connected.

With 0.13 or older you turned on Combine Stats and Share Sign-Ins separately. If you only had the first, **Machines**
says your sign-ins aren't shared yet: click **Share Sign-Ins** to share those too.

In Stats, a menu then picks **All Machines**, **This Mac**, or one of the others. A machine that is off counts with what it last
shared with any of your devices: one that never reached it, such as a new iPhone, gets the newest copy from another. A chat whose log is on two machines, as in a synced folder, counts once.

The command installs `slopusage`, a small tool that starts with the machine and works in the
background. It counts again only when one of your machines asks.

It updates itself: ten minutes after it starts and every six hours, it looks for a new stable release and
installs it. On a Linux machine without systemd, run the command again yourself. Do the same once on a
Windows PC with 0.12.3 or older, where Microsoft Defender can block the update.

## Manage your machines

Open **Machines** from the panel's gear menu or **Settings → Machines**. It puts **Main Machine**
at the top (with an **Active** or **Offline** indicator) above **Your Devices**, where each machine
shows its state, version, **Main** badge when active, and how many Antigravity accounts are signed
in there. An iPhone or iPad appears once it connects, with when it was last seen. It goes when you
disconnect it there, or after 30 days without it. A machine's **…** menu can:

- **Set as Main Machine** / **Stop Being Main Machine**: make that machine the main one or step it down.
- **Add Antigravity Sign-In…**: start an Antigravity CLI sign-in directly on that machine.
- **Show Stats**: open the Stats tab for that machine alone.
- **Leave Out of Stats**: stop counting it on this Mac. It stays in the list, and **Include in Stats**
  counts it again.
- **Copy Setup Command** and **Copy Uninstall Command**: for Linux and Windows.
- **Remove**: forget the usage of a machine that is offline, on this device. It counts again once it shares something newer.

### Update all at once

When a machine runs an older version, **Machines** shows **Update Available**. **Update All** updates
every machine that is on at the same time, each showing its own progress. This Mac goes last, because
SlopUsage restarts to update.

The blue arrow button at the bottom of the dashboard does the same whenever any machine is behind, this
Mac included, and opens **Machines** to show how it goes.

- A machine that fails says why, and the others carry on. After five minutes without the new version, it
  counts as failed.
- Machines on 0.11 or older can't be updated from here. Linux and Windows machines update themselves
  within six hours. Update a Mac from its own SlopUsage.
- Any of your machines can start an update, but only to the newest official release. Nobody else's can.

## Choose a main machine

Each device normally checks every limit itself. If one of your machines is always on, choose it under
**Settings → Machines → Main Machine**, on any of your Macs or your iPhone. It then does the work for all of them:

- It checks your limits every few minutes (including Z.ai and any Antigravity accounts signed in there),
  renews your sign-ins and collects the stats of your other machines. The others ask it first, so they show
  the same numbers at once and each provider is asked once.
- When you use a rate-limit reset on any device, that device sends the claim itself (so it still works when the
  main machine is off) and immediately tells the main machine to recheck that account and its remaining resets.

When the main machine is off or can't be reached, each device falls back in order:

1. **Main machine**
2. **The device itself**, if it has that account signed in
3. **Another signed-in machine** (for Antigravity)
4. **The last saved numbers**

**Machines** notes whenever the main machine isn't answering.

- It can be a Mac, a Linux machine or a Windows PC with SlopUsage 0.15 or newer (0.16 or newer for Z.ai,
  Antigravity and immediate post-reset refreshes).
- Choosing a Linux machine or a Windows PC lets it use your sign-ins, so choose one that only you use. It keeps the
  key in a file that only your user can read there. Choose another machine or **None**, and it deletes the key and
  forgets the shared sign-ins once it hears of it. It does the same after a week in which none of your devices asked.
- **Antigravity**: sign-ins stay on the computer where `agy` ran and aren't copied, so sign in on each machine you
  want to check it (for example, the main machine plus your Mac as a fallback). Open the account's page in
  **Accounts** to see **Signed In On**, add a fallback machine in one tap, sign in again on a specific machine,
  or remove it from one machine without touching the others. Same-email sign-ins merge into one card.
- [CLIProxyAPI](cliproxyapi.md) logins stay with the Mac connected to that hub.
- An account you turned off on one device is still checked while it is on another.

## Share your sign-ins

With sharing on, you sign in to an account once, on any of your Macs or your [iPhone](iphone.md), and
every one of them checks its limits itself, even with the others off.

- An account you add, rename, sign in to again or remove on one device changes on all of them. Turning an
  account off, its place and its hidden rows stay with the device.
- An account two devices already had becomes one.
- Linux machines and Windows PCs pass the changes on when the others are off. They can't read them, unless
  you make one the [main machine](#choose-a-main-machine).
- Antigravity accounts and [CLIProxyAPI](cliproxyapi.md) logins aren't shared.

Turning sharing off removes the accounts that came from your other devices and keeps those you signed in to there.
An account you leave on both sides then renews on each by itself, and the provider may ask you to sign in to it
again.

If two Macs each started sharing on their own, turn it off on one, and on again while the other is on.

### If you lose a device

Remove it from Tailscale, so it gets nothing new. It still has the sign-ins it had, so sign it out on each
provider's site and sign in again. For a new key, turn **Share Between Machines** off on every device before you turn it on
again.

## What is shared

Each machine shares the SlopUsage version it runs, and its usage. For each half hour, chat and model: the provider, the token counts, the cost if the log has one, and
the number of requests. Chats are numbered with a hash of their ID. Prompts, answers, file names and
project names never leave the machine.

The tool and the Mac app listen only on the machine's Tailscale address, port 47613. They ask
Tailscale who is calling, and answer only machines signed in to your own Tailscale account. Tailscale
encrypts the connection. Nothing goes through a SlopUsage server, because there is none.

Usage that a provider reports for a whole account, such as Cursor's, already includes every machine,
so it isn't shared with other machines. It shows with All Machines and This Mac.

Your machines also hold a copy of your accounts' names and sign-ins, sealed with
AES-256. Only the devices you allowed have the key, in their Keychain, and a Linux or Windows
[main machine](#choose-a-main-machine), in a file. A Mac also tells your other devices its
accounts' names, plans and last readings, and that provider-reported usage, with your order and hidden rows.

## Machine states

| State | What to do |
|---|---|
| Connected | Nothing. |
| Counting… | Wait. The first count reads every log and can take minutes. |
| Not Set Up | Copy the command and run it there. The machine is on, but SlopUsage doesn't answer. |
| Offline | Its last usage still counts. **Remove** forgets it. |
| Needs an Update | Update SlopUsage on this Mac, or run the command there again. |
| Needs Your Tailscale Login | The machine has a Tailscale tag, so it has no owner. See below. |

A tagged machine needs your Tailscale login, the email you sign in to Tailscale with:

```sh
curl -fsSL https://thejoaosv.github.io/slopusage/install.sh | sh -s -- --allow you@example.com
```

## The `slopusage` tool

```sh
slopusage status                      # whether this machine shares its usage, and is the main one
slopusage stats                       # this machine's totals
slopusage stats --all-machines        # every machine's
slopusage stats --range 7d --json     # everything the Stats tab shows, for the last week
slopusage antigravity list|login|remove  # manage local Antigravity CLI accounts on this machine
```

This is not the Mac's [`slopusage` command](cli.md), which prints the limits the app last fetched.

On Linux it runs as the systemd user service `slopusage`: `journalctl --user -u slopusage` shows its
log. If your AI tools keep their logs in another folder, set the tool's variable, such as
`CLAUDE_CONFIG_DIR` or `CODEX_HOME`, before you run the command, and run it again if that changes.

To remove it:

```sh
curl -fsSL https://thejoaosv.github.io/slopusage/install.sh | sh -s -- --uninstall
```

```powershell
& ([scriptblock]::Create((irm https://thejoaosv.github.io/slopusage/install.ps1))) -Uninstall
```

## For developers

`Sources/SlopUsage/Stats/Core` builds on macOS, Linux and Windows. It reads the logs, prices them,
adds them up, and shares them. The Mac app compiles it in, and `Sources/SlopUsageTool` is the command
around it. For the main machine, the tool also compiles the app's accounts, sharing and limit code,
listed as `limitSources` in `Package.swift`. On a Mac, `SLOPUSAGE_TOOL=1 swift build` builds the tool. `script/build_tool.sh` and
`script/build_tool.ps1` make the downloads.

An app for another system can use the tool instead of reading logs itself:

- `slopusage stats --json [--all-machines] [--range all|30d|7d|today]` prints a `StatsSnapshot`.
- `GET http://<tailscale address>:47613/v1/usage` returns `MachineUsage` (`Machines/MachineUsage.swift`).
  It answers 503 during a first count, 403 to anyone else's machine, and 304 when `If-None-Match` has
  the current `ETag`. Every answer but a 403 has the version in
  `SlopUsage-Version`. Change `MachineUsage.currentVersion` when an old reader would misread the rows.
- `GET /v1/update` answers with only that version. `POST /v1/update` with the header `SlopUsage-Update: 1`
  starts an update to the newest release: 202 when it starts, 501 when that copy can't update itself.
- `GET /v1/saved` lists the other machines whose usage this one saved, as `Machine` without `usage`.
  `GET /v1/saved/<id>` gives one with its usage. Ask for it when that machine doesn't answer and the copy's
  `updatedAt` is newer than yours.
- `GET /v1/limits` gives a Mac's or the main machine's `SharedLimits`: each account with its `item` on the shelf below,
  its last reading and the usage its provider reported by the day. `POST` with the header reads the accounts
  again (or one account when given `{"item":"…","afterReset":true}`): it answers at once with `isRefreshing`, so ask with `GET`
  until that is false. 501 while it shares none.
- `POST /v1/antigravity` with the header starts, polls, completes, cancels or removes an Antigravity CLI sign-in
  on that machine without blocking the server.
- `POST /v1/leave` with that header tells a Mac that the iPhone asking disconnected, so it leaves the list.

### Sharing sign-ins

An app for another system can take part. `Sources/SlopUsage/Sharing` is the Mac's and iPhone's side, and
`Machines/SignInShelf.swift` the part every machine runs. Both requests need the header `SlopUsage-Update: 1`.

- **Key.** 32 random bytes. `POST /v1/join` with `{"token": <64 hex digits>, "code": <from the QR code, or left
  out>}` answers 200 with `{"key": <base64>}`, 202 while the user has to allow it, 409 when they didn't, and 501
  from a machine that shares nothing. Ask again with the same token every few seconds. Ask only machines of the
  user's own, not tagged ones. If nobody shares, make a key.
- **Shelf.** `POST /v1/shelf` with `{"group", "have": {id: version}, "items": {id: {"version", "box"}}, "claim"}`
  takes the newer items and answers `{"items": <newer ones>, "missing": <ids to send>, "isGranted"}`. The highest
  version wins. `group` is the hexadecimal HMAC-SHA256 of `slopusage-group` with the key.
- **Item.** The ID is the HMAC of `<provider>|<organization, identity or account ID>`, so an account has one on every
  device. `box` is AES-256-GCM (12-byte nonce, ciphertext, 16-byte tag, in base64) over the JSON of
  `SharedSignIn`, with `<id>|<version>` as additional data and dates in milliseconds since 1970. `label` and
  `signIn` each carry the time they changed, and the newer of each wins. `signIn` is null once the account is removed.
- **Renewing.** Most providers take a refresh token once. Before renewing, exchange with every machine in reach,
  use a newer sign-in if there is one, and send `"claim": {"id", "holder"}` to the machine whose host name sorts
  first. When `isGranted` is false, another device is renewing: wait a moment and start over. After renewing,
  exchange again at once.
- **Main machine.** The user's choice is an item of its own, whose ID is the HMAC of `slopusage-main`, over the JSON of
  `MainChoice`. A Mac has the key. To make a machine with the tool the main one, first
  `POST /v1/main` with `MainHandover`: `{"key", "machine"}`. It answers 200, or 404 or 400 when it is too old. Then use
  its `GET /v1/limits` for the accounts whose `item` you have, while a reading is under 7 minutes old, and else read the
  account yourself. On 501 it lost the key: hand it over again. A machine that isn't named any more
  deletes the key.
- **Windows.** Swift's `URLSession` on Windows stalls on an upload of more than about 130 KB, until it times out. Send
  the items in requests smaller than that, or use another client.
