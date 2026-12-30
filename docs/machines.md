# Combine stats from several machines

The Stats tab can add up the usage of all your computers: Macs, Linux machines and Windows PCs. They
find each other over [Tailscale](https://tailscale.com), so each one needs Tailscale and the same
Tailscale account.

## Set up

1. On your Mac, open **Settings → Machines** and turn on **Combine Stats**. Your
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

3. On another Mac, install SlopUsage and turn on Combine Stats there too.

In Stats, a menu then picks **All Machines**, **This Mac**, or one of the others. A machine that is off counts with what it last
shared. A chat whose log is on two machines, as in a synced folder, counts once.

The command installs `slopusage`, a small tool that starts with the machine and works in the
background. It counts again only when one of your machines asks.

It updates itself: ten minutes after it starts and every six hours, it looks for a new stable release and
installs it. On a Linux machine without systemd, run the command again yourself. Do the same once on a
Windows PC with 0.12.3 or older, where Microsoft Defender can block the update.

## Manage your machines

**Settings → Machines** lists this Mac and every other machine with its state and
version. A machine's **…** menu can:

- **Show Stats**: open the Stats tab for that machine alone.
- **Leave Out of Stats**: stop counting it on this Mac. It stays in the list, and **Include in Stats**
  counts it again.
- **Copy Setup Command** and **Copy Uninstall Command**: for Linux and Windows.
- **Remove**: forget the usage of a machine that is offline.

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

## On your iPhone

**Share with iPhone** lets [SlopUsage for iPhone](iphone.md) read this Mac's limits and find your other
machines. It is off by default.

## What is shared

Each machine shares the SlopUsage version it runs, and its usage. For each half hour, chat and model: the provider, the token counts, the cost if the log has one, and
the number of requests. Chats are numbered with a hash of their ID. Prompts, answers, file names and
project names never leave the machine.

The tool and the Mac app listen only on the machine's Tailscale address, port 47613. They ask
Tailscale who is calling, and answer only machines signed in to your own Tailscale account. Tailscale
encrypts the connection. Nothing goes through a SlopUsage server, because there is none.

Usage that a provider reports for a whole account, such as Cursor's, already includes every machine,
so it isn't shared with other machines. It shows with All Machines and This Mac.

With **Share with iPhone** on, the Mac also shares its accounts' names, plans, last readings, and that provider-reported usage,
with your order and hidden rows. It never shares a sign-in or a key.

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
slopusage status                      # whether this machine shares its usage
slopusage stats                       # this machine's totals
slopusage stats --all-machines        # every machine's
slopusage stats --range 7d --json     # everything the Stats tab shows, for the last week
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
around it. On a Mac, `SLOPUSAGE_TOOL=1 swift build` builds the tool. `script/build_tool.sh` and
`script/build_tool.ps1` make the downloads.

An app for another system can use the tool instead of reading logs itself:

- `slopusage stats --json [--all-machines] [--range all|30d|7d|today]` prints a `StatsSnapshot`.
- `GET http://<tailscale address>:47613/v1/usage` returns `MachineUsage` (`Machines/MachineUsage.swift`).
  It answers 503 during a first count, 403 to anyone else's machine, and 304 when `If-None-Match` has
  the current `ETag`. Every answer but a 403 has the version in
  `SlopUsage-Version`. Change `MachineUsage.currentVersion` when an old reader would misread the rows.
- `GET /v1/update` answers with only that version. `POST /v1/update` with the header `SlopUsage-Update: 1`
  starts an update to the newest release: 202 when it starts, 501 when that copy can't update itself.
