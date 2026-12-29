# Menu bar

The menu bar shows each account's session and weekly limits, or [the closest thing its provider
reports](#what-appears), in All Usage order. To add or remove a reading, right-click it in
[All Usage](dashboard.md#all-usage) and choose **Show in Menu Bar**. A row hidden in All Usage is
hidden here too.

A [unified reading](dashboard.md#unify-multiple-accounts) is checked if it’s selected on at
least one account where it’s visible. Hidden readings keep their saved choices.

## Max Accounts Shown

In **Settings → Menu Bar**, choose **1** through **5** or **All**.
The default is **3**. Session and Weekly from the same account count as one.
[Unified accounts](dashboard.md#unify-multiple-accounts) also count as one.

SlopUsage takes the first accounts in All Usage order with readings to show, after
applying **Show Priority Only**. To show an account first, drag it higher in
**Customize**. If space is tight, SlopUsage keeps the first readings that fit. If adding
more crowds the item out, it keeps the shorter list until there’s more room or the
readings change. Your choices stay saved.

## Show Priority Only

Turn on **Show Priority Only** in
**Settings → Menu Bar** to show a reading only while it appears under **Running Out**,
**Use It or Lose It**, or **Used Up**. Your choices and order stay the same. When no
reading qualifies, the menu bar shows just the app icon.

**Running Out** starts at 30% left by default. Change **Warning** in
[Settings → Alerts → Thresholds](settings.md#thresholds). The same Priority options for
**Burning Fast** and **Use It or Lose It** apply here. Account notices have no reading to show.

## What appears

For a new account, SlopUsage shows whichever of these readings your plan reports.
If Claude reports only Weekly, it appears on its own. If Session becomes available, both appear.

| Provider | Starting readings |
| --- | --- |
| Claude, ChatGPT, Muse Code, Z.ai | Session and Weekly |
| Antigravity | Gemini 5h and Gemini Weekly |
| Amp | Agent Usage and Orb Hours |
| Capy | Credits in dollars left, even when the dashboard shows Used |
| Copilot | Credits for individuals, Org Credits for organizations |
| Devin | Weekly and Extra Usage |
| Grok | Weekly |
| Grok Build | Total Usage |
| Ollama | First available of Session, Weekly, Monthly, or Extra Usage |
| OpenCode | Session, Weekly, and Monthly |
| OpenRouter | Balance |
| Vercel | Session and Monthly |

If none of these readings are available, SlopUsage shows the first available limit or
balance in the provider’s usual order. You can also select history and reset counts.

Once you use **Show in Menu Bar** on an account, SlopUsage remembers exactly those choices. Turning
everything off leaves just the app icon. A selected reading that’s temporarily unavailable shows
a dash. A different limit running low still appears on [Priority](dashboard.md#priority)
and can send a [notification](settings.md#alerts) if enabled.

Readings from one account share a provider icon. Read each pair from top to bottom, then
move right. A value without a partner appears larger. Full names are available in All Usage
and through VoiceOver.

If you have several accounts with one provider, the menu bar icons show account initials.
If initials repeat, SlopUsage uses a second letter or a number.

[Privacy Mode](privacy.md#privacy-mode) shows just the app icon while sharing or recording.
An available [update](updates.md) adds a dot to the app icon, which appears on the left.
Right-click or Control-click the menu bar item for **Settings** and **Quit SlopUsage**.

## Upgrading from 0.8.1

The first time you open the beta, it copies your layout and ignores pins for removed
accounts or readings. To change what shows, right-click a reading in **All Usage**.

- **App Icon Only** leaves all readings off, even if you had pins.
- **With pins**, just those readings start on. They can appear even when usage is healthy.
- **Without pins**, **Show Priority Only** starts on. Each existing account follows all its
  reported limits and balances until you change one. Org Credits has no cap, so
  it appears when you turn off **Show Priority Only**.

A saved limit of 1 through 5 becomes **Max Accounts Shown**. Priority now lists readings
based on their status alone.

Going back to 0.8.1 brings back its original pins, order, hidden readings, and menu bar settings.
Returning to the beta resumes your beta layout. Both versions share your accounts, alert
thresholds, and other Priority preferences.
