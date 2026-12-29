# Updates

SlopUsage updates itself with [Sparkle](https://sparkle-project.org). It verifies every update before
installing it.

- **Automatic checks.** About once an hour. A found update shows an **Update Available** banner at the
  top of the panel. **Customize** hides the banner until you finish editing without dismissing the
  update. Click **Install Update** to open the update window, which lists what's new in that
  version. It looks for the newest version first, even if the banner found an older one. Closing the
  banner hides it and the menu bar's update dot until there is a newer version or SlopUsage restarts.
- **All your machines.** When your other machines are behind too, the banner has **Update All Machines**
  instead. It updates them all, then this Mac, without asking again. See
  [Update all at once](machines.md#update-all-at-once).
- **Manual check.** **Check for Updates…** in the dashboard's gear menu or in **Settings → General → Updates**.
- **Turn it off.** **Settings → General → Updates → Check Automatically** stops the background checks.
  Manual checks still work.
- SlopUsage shows a Dock icon while the update window is open, then hides it again.

## Beta updates

**Settings → General → Updates → Beta Updates** adds pre-release builds on top of stable releases. Turn
it off to go back to stable only. You stay on your current version until the next stable release catches up.

The menu bar beta [keeps its layout separate from 0.8.1](menu-bar.md#upgrading-from-081).

## Where updates come from

- Builds come from SlopUsage's GitHub releases. The appcast is
  `https://thejoaosv.github.io/slopusage/appcast.xml`.
- Each download is notarized by Apple and signed by SlopUsage. The app refuses anything that doesn't match.
- Only the official release build updates. Local developer builds don't.
