# Privacy

SlopUsage uses only accounts you add in the app. It never looks for credentials in other tools'
Keychain items, auth files, logs, databases, or environment variables.

## Credentials stored on this Mac

- OAuth tokens and API keys that SlopUsage manages live in the app's own Keychain service
  (`com.thejoaosv.slopusage.accounts`), one item per account. Removing an account deletes its item.
- For [Antigravity](providers.md#antigravity), Google's CLI stores credentials in a private folder
  for each account under Application Support. SlopUsage saves the profile ID and any reported
  email with the account. Removing the account deletes its private folder. Your usual CLI sign-in
  stays separate. If sign-in is interrupted, the app removes the unfinished profile on its next launch.
  SlopUsage checks that the CLI's `cli.log` link points to a timestamped log inside the profile.
  It never reads the log.
- A [CLIProxyAPI hub](cliproxyapi.md)'s management key lives in `com.thejoaosv.slopusage.cliproxy-hubs`
  and is deleted with the hub. Hub accounts hold no token.
- Account names, the layout, settings, and the last fetched usage live in the app's preferences.
- Provider responses are never written to disk. Nothing syncs to iCloud.
- [Share Between Machines](machines.md#what-is-shared) is off by default. While it's on, your own machines read
  each other's usage totals over Tailscale. Prompts, answers, file names and project names are never
  shared. Your machines can also ask each other to install the newest official release. While it's on, the
  app looks up that release's version on GitHub. A Mac remembers the names of the iPhones that connect.
- The same switch [shares your sign-ins](machines.md#share-your-sign-ins). The Macs and iPhones you
  allow keep the same accounts, each with the sign-ins in its own Keychain. They travel only between your own
  machines, over Tailscale, sealed with a key that only those devices have
  (`com.thejoaosv.slopusage.sharing`). Your Linux and Windows machines may hold a sealed copy, which they can't
  read. The exception is one you choose as the [main machine](machines.md#choose-a-main-machine): it gets the key, in a
  file only your user there can read, and asks the providers for your limits. Your other devices can also read this Mac's account names and limits.
- The [`slopusage` command](cli.md) reads saved accounts and usage. It makes no network request
  and reads no Keychain item. `--refresh` asks the running app to fetch usage. Local macOS
  notifications carry account IDs and refresh status, not usage values or credentials.
- A [proxy](proxy.md) password stays in your `~/.slopusage/config.json`. SlopUsage reads it but never
  writes or logs it.

## Privacy Mode

**Settings → Privacy → Privacy Mode** hides usage and account names from screen recordings.
While your screen is shared or recorded, the menu bar shows the app icon instead of your usage and the
panel blurs account names. While it's on, copied usage pictures blur every account name; while it's
off, they leave email addresses out. It is off by default. A single still screenshot (⌘⇧3, ⌘⇧4) can't
be detected, so use the copy button to share a picture.

## No telemetry

SlopUsage sends no analytics or crash reports.
