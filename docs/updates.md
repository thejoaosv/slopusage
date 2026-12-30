# Updates

SlopUsage updates itself with [Sparkle](https://sparkle-project.org). It verifies every update before
installing it.

- **Automatic checks.** About once an hour. A found update shows a blue arrow button at the bottom of the
  dashboard and a dot on the menu bar icon. Click the button to install the newest version and restart
  SlopUsage, without another question.
- **All your machines.** The same button shows when any of your other machines is behind. It updates
  them all, then this Mac. See [Update all at once](machines.md#update-all-at-once).
- **Manual check.** **Check for Updates…** in the dashboard's gear menu or in **Settings → General → Updates**.
  Its window lists what's new before you install.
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
- The Deploy Pages workflow publishes the same signed update feed to the project site and the
  [personal Pages repository](https://github.com/thejoaosv/thejoaosv.github.io) that serves the original
  URL. Its repository-scoped deploy key is stored as the `ORIGINAL_PAGES_DEPLOY_KEY` Actions secret.
- Each download is notarized by Apple and signed by SlopUsage. The app refuses anything that doesn't match.
- Only the official release build updates. Local developer builds don't.
