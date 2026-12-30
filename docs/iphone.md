# iPhone app

SlopUsage for iPhone and iPad shows Priority, All Usage, Stats and Wrapped, with widgets and alerts. It
needs iOS 26 or later. It isn't on the App Store: [build it from source](#build-it).

## Connect your Mac

Your iPhone and your Mac share their accounts, sign-ins included, and the iPhone gets the stats of all your
[machines](machines.md), over [Tailscale](https://tailscale.com).

1. Install Tailscale on the iPhone and sign in with the account your Mac uses.
2. On the Mac, open **Settings → Machines**, turn on **Share Between Machines** and choose **Add iPhone…**.
3. Scan the code with the iPhone's camera. You can also type the address under it, and then click **Allow**
   on the Mac. The iPhone then shows in the Mac's list of machines.

Your Mac's order and hidden rows come along the first time. After that the iPhone keeps its own.

An account you add, rename or remove on one device changes on all of them. One you had already signed in to on
both shows once, so removing it removes it from both. See
[Share your sign-ins](machines.md#share-your-sign-ins).

## When a machine is off

- **Limits.** They work with every computer off. The iPhone asks each provider itself.
  With a [main machine](machines.md#choose-a-main-machine), it asks that one first.
- **Stats.** Every machine counts with what it last shared, as on the Mac. If the iPhone never reached it, your Mac
  passes on what it saved. If the connected Mac is off, any
  other machine that is on tells the iPhone about the rest.
- **Accounts the iPhone can't run locally.** Antigravity signs in with Google's command line tool on a computer:
  you can add Antigravity from the iPhone onto your [main machine](machines.md#choose-a-main-machine) or any
  connected machine, and manage per-machine sign-ins and fallbacks from **Signed In On** on the account's page.
  The iPhone asks the main machine first, falling back to any other signed-in machine and then to the last saved
  numbers. Logins of a [CLIProxyAPI hub](cliproxyapi.md) connected on a Mac stay with that Mac.

**Disconnect** in **Settings → Machines** removes the accounts that came from your other devices and keeps those
you signed in to on the iPhone.

## Widgets

- **Limits**: the most urgent limits, or those of one account. Small, medium and large, and on the Lock
  Screen. A clock means the Mac didn't answer, so its limits are the last ones it gave.
- **Stats**: tokens or spend for a time range, your streak and a heatmap. Small, medium and large.

Touch and hold a widget and choose **Edit Widget** to pick the account, range or number. A widget asks the
Mac itself. Stats and the iPhone's own accounts update when you open the app, and when iOS lets it refresh in
the background.

## What differs from the Mac

There is no menu bar, global shortcut, command line, local log scanning, proxy or automatic update. Pictures
open the share sheet instead of going to the clipboard.

## Build it

You need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
script/build_ios.sh generate     # writes iOS/SlopUsage.xcodeproj, to run on your iPhone from Xcode
script/build_ios.sh              # builds for the simulator
DEMO=1 script/build_ios.sh       # the same with sample accounts and usage
```

To run it on your own iPhone, set your team as `DEVELOPMENT_TEAM` in `iOS/project.yml`.

The app compiles the Mac app's own code in `Sources/SlopUsage`, except its AppKit parts. `iOS/project.yml` lists
what is left out, `iOS/Shared` has the iPhone's versions of those parts, and `iOS/App` and `iOS/Widgets`
have the rest. `PhoneSession` puts it together: `SignInSharing` brings the accounts, `PhoneLink` asks the Mac for the
rest, and each account the iPhone can't sign in to gets a `RemoteAccountRuntime`.
