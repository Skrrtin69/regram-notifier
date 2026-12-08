# Regram Notifier

Notifications for a **sideloaded Regram** on a stock (non-jailbroken) iPhone.

**No jailbreak, no paid certificate, no TrollStore: it works with a free Apple ID** (tested with
SideStore and the Regram *Duplicate* IPA).

> **Who is this for?** If you sign the original Regram with a paid distribution certificate, or
> install it with TrollStore, Regram already gets Instagram's push notifications and you don't
> need this. With a **free Apple ID** it gets none: you only see the official Instagram app's
> notifications, and tapping one opens the official app. This add-on fixes exactly that.

<p align="center">
  <img src="docs/media/showcase.gif" width="300" alt="Locked iPhone: Regram's 'saw your message' and 'is typing' alerts arrive, then a DM with its text; tapping it opens Regram straight into that chat; tapping an alert shows Regram's typing and seen history">
</p>

A sideloaded app signed with a free Apple ID cannot receive push notifications. This add-on
works around that: the official Instagram app (installed alongside, with its notifications
hidden) still receives the pushes, a **Shortcuts automation** hands each one to Regram, and
Regram posts it as its **own local notification**. A tap opens Regram directly, on the right chat.
**Both apps can be fully closed** (swiped away): the official app still receives the push, and
Shortcuts starts Regram's extension on its own.

Not affiliated with Instagram, Meta, or the Regram developer.

## Compared with the other ways to run Regram

| | Free Apple ID, no add-on | **Free Apple ID + Regram Notifier** | Paid certificate | TrollStore / jailbreak |
|---|:---:|:---:|:---:|:---:|
| Costs nothing | ✅ | ✅ | ❌ yearly fee | ✅ |
| Works on current iOS, any iPhone | ✅ | ✅ | ✅ | ❌ only some iOS versions |
| Notifications with Regram fully closed | ⚠️ only the official app's | ✅ | ✅ | ✅ |
| Notification belongs to Regram (its icon, its banner) | ❌ | ✅ | ✅ | ✅ |
| Tap opens Regram | ❌ opens the official app¹ | ✅ | ✅ | ✅ |
| Tap opens the right chat | ❌¹ | ✅ | ✅ | ✅ |
| Message text in the notification | ✅ (official app) | ✅ | ✅ | ✅ |
| Photo previews in the notification | ✅ (official app) | ⚠️ while Regram runs in the background⁴ | ✅ | ✅ |
| Unread badge on Regram's icon | ❌ | ✅ | ✅ | ✅ |
| Regram's "saw your message" / "is typing" alerts, Regram in the background | ❌ don't show up² | ✅ | ✅ | ✅ |
| Those alerts with Regram swiped away | ❌ | ❌³ | ❌³ | ❌³ |
| Calls ring in Regram | ❌ | ❌ ring in the official app | ⚠️ depends on the certificate | ✅ |
| Needs the official Instagram app installed | ✅ yes | ✅ yes | ❌ no | ❌ no |
| Re-sign every 7 days | ⚠️ yes (SideStore does it) | ⚠️ yes (SideStore does it) | ❌ once a year | ❌ never |

¹ A Shortcuts automation can bounce you from the official app into Regram after a tap, but the
official app opens first.
² Tested on Regram 7.3 Duplicate with a free Apple ID: Regram creates the alerts, but they never
appear. This add-on forwards them so they do.
³ Nobody gets these with Regram killed: they come from Regram itself, not from Instagram's
servers, so Regram has to be running. Regram's *Run in Background* option (Silent Audio or
Location) keeps it alive while it's in the app switcher, at the cost of battery.
⁴ The Shortcuts trigger passes text only. While Regram is alive it sees the photo message
itself and downloads the picture, so the notification has it (shared posts and reels get
their cover). With Regram swiped away the notification stays text-only until Regram next starts.

In short: with a free Apple ID you already *get* notifications from the official app, but they
belong to the wrong app. This add-on makes them Regram's, for free.

## What it does

- **Relays notifications** through a small Intents extension inside Regram ("Post Regram
  Notification" action in Shortcuts). Works with the phone locked.
- **Tap routing**: a direct message opens that chat, a group message opens the group, follows
  and likes open the right page. Instagram titles a message with the sender's display name when
  there is one; the chat is then found by that name. Rules live in a JSON file you can change without rebuilding
  ([docs/ROUTING.md](docs/ROUTING.md)).
- **Badge** that follows Instagram's own unread-chat count, so the relay never double-counts.
- **While Regram is running**, it notices new messages itself and posts them with the full text
  (or "Sent a reel", "Sent a photo", ...), respecting muted chats, message requests, restricted
  users and "send silently". Group messages show sender / group name / text.
- **Regram's own alerts** ("saw your message", "is typing…") are forwarded so they actually
  appear, and a tap opens that person's chat.
- **Pictures on notifications** while Regram runs in the background. With `inAppMessages`:
  `"post"` the notification arrives once, with the picture already on it; with `"log"` the
  picture is added a moment after the relayed notification. When Regram starts, recent photo
  notifications (1:1 and group chats) that arrived while it was closed get their picture too. Pictures appear only
  where Instagram's own notification has one: a DM photo, a video's cover, or the cover of a
  shared post, reel or story. Never for view-once or disappearing media.
- **Story Groups** (optional, separate dylib): pick a saved group of people to hide a story from
  before posting.

Every Instagram/Regram method it relies on is checked against your IPA by the patch script; if
one disappears after an update, only that feature switches itself off. Each dylib is loaded
*weakly* and has a crash guard (three crashes at launch in a row → it disables itself and leaves
`DISABLED_after_crashes.txt` in its folder; delete the file to re-enable).

## Important: bring your own IPA

This repository contains **only the add-on's own code**. It does **not** contain, and must not be
used to distribute, Regram, Instagram, or a patched IPA.

- Regram's terms (fouadraheb.com/terms-conditions, clause 1.2) forbid modifying the software and
  redistributing it. Patching your own copy is your decision and your responsibility. Never share
  a patched IPA.
- Instagram is a trademark of Meta. This project uses Instagram's private, undocumented classes;
  they can change with any app update.

## Requirements

- An iPhone with **iOS 16 or later**. Developed and tested on iOS 27.0.1. The iOS 27 Shortcuts
  layout is described below; older iOS puts the trigger under the Automation tab.
- A **Regram IPA** (tested: Regram 7.3 on Instagram 457.0.0) and a sideloading tool that keeps
  app extensions (tested: **SideStore** with a free Apple ID, choosing *Keep App Extensions*).
- The **official Instagram app** from the App Store, logged in to the same account.
- To build: **Theos** with an iOS SDK (16.x works) on Linux or WSL, plus Python 3. Patching
  needs only Python 3 (standard library) and runs on Windows, Linux or macOS.

## Build

```bash
# Linux / WSL (THEOS defaults to ~/theos)
tools/build.sh
# Windows, from Git Bash (runs the same script inside WSL, distro "Ubuntu" or $RGN_WSL_DISTRO)
tools/wslbuild.sh
```

Output in `build/`: `RegramNotifier.dylib`, `RegramNotifierIntents` (the extension executable),
`StoryGroups.dylib`.

## Patch your IPA

```bash
tools/patch_ipa.sh path/to/Regram.ipa out/Regram_Notifier.ipa --with-storygroups
```

- Leave out `--with-storygroups` if you don't want Story Groups. `--check` validates without
  writing anything.
- The script adds the extension, the intent definition and the dylib(s) with weak load
  commands, adds one entry to `Info.plist`, and drops Regram's other app extensions so that only
  one App ID is needed. Nothing is signed: your sideloading tool signs it.
- It stops without writing anything if the IPA doesn't look as expected (no Regram.dylib,
  encrypted executable, not enough header space, already patched, ...).
- Afterwards it checks every Instagram method the add-ons use against this IPA. A line that is
  not `ok` names the feature that will switch itself off.
- `tools/verify_ipa.sh` (WSL/Linux, needs Theos' `otool`) repeats the checks with real Mach-O
  tools.

## Install and set up

1. Install the patched IPA with SideStore (choose **Keep App Extensions**), then **restart the
   phone**. On a fresh install the Shortcuts action only appears after a restart.
2. Open Regram once and allow notifications.
3. **Settings > Notifications**: there are two apps called *Instagram*.
   - Regram's copy: notifications fully on.
   - The official app's copy: **Allow Notifications on and Notification Center on.** The
     Shortcuts trigger stops firing if it is off. Lock Screen, Banners, Sounds and Badges off.
   - To stop every message showing up twice, put the official app in a Scheduled Summary: see
     [Avoiding double notifications](#avoiding-double-notifications) below.
4. **Shortcuts**: make a new shortcut.
   - **Trigger**: *When I receive a notification from Instagram*. The picker shows two
     "Instagram" apps; choose **only the official one**. Turn **Automation on** and **Notify
     off**, and **don't add a filter**: an empty filter row disables the trigger.
   - **Action**: search for **Post Regram Notification**. Set Title → *Title*, Body → *Body*,
     and expand the action to set Subtitle → *Subtitle*.
   - Expand the action and turn **Show When Run off**. With it on, nothing appears while the
     phone is locked.
   - The shortcut's **Allow Running When Locked** must be on (it is by default).
5. **After every reinstall or restart, open the shortcut once** and check that Automation is
   still on, Show When Run is off, and there is no empty filter row.

Test it: run the action by hand with some text (the result should read **Posted**), then have
someone DM you with the phone locked.

Photos are not passed through by the Shortcuts trigger. While Regram runs in the background it
adds the picture to the notification itself (`photoPreviews`); with Regram closed, relayed
notifications are text-only.

## Avoiding double notifications

**The problem:** every Instagram message now arrives twice, once from the official Instagram app
and once relayed by Regram.

**What doesn't work:** switching the official app's notifications off. The Shortcuts trigger only
fires for notifications iOS actually delivers, so with them off nothing gets relayed at all.
Turning only *Notification Center* off has the same effect.

**What works: a Scheduled Summary.** iOS then holds the official app's notifications back and
shows them once a day as a summary. They never appear on their own, but they are still delivered,
so the trigger still fires and Regram's copy shows up straight away.

1. **Settings > Notifications > Scheduled Summary**: turn it on.
2. Add the **official Instagram** app to it. Two apps called "Instagram" are listed; pick the
   official one, not Regram.
3. When iOS asks whether direct messages should still be delivered immediately (time-sensitive /
   direct communication), choose **Turn Off**. Otherwise DMs skip the summary and you get doubles
   again.
4. Set the summary time to when you're asleep, e.g. **3 AM**. You'll find one summary of old
   Instagram notifications in the morning; just swipe it away.

Keep the official app's Notification Center switch **on** (step 3 of the setup above): the
trigger stops firing without it. Confirmed on iOS 27.0.1: with this setup the relay keeps working and only
Regram's notifications show up during the day.

## Files on the phone

Everything is in **Files > On My iPhone > Instagram** (Regram's container):

| Path | What it is |
|---|---|
| `RegramNotifier/log.txt` (+ `log.old.txt`) | What the add-on did. **Never contains message text**: only counts, lengths, kinds ("text", "photo"), and the last 4 digits of account ids. |
| `RegramNotifier/routes.json` | Your settings and routing rules (optional; `routes.default.json` is the built-in copy, rewritten at each launch). |
| `RegramNotifier/known_accounts.plist` | Ids of the accounts you're logged in to in Regram, used to recognise messages between your own accounts. Delete to forget them. |
| `RegramNotifier/NO_ROUTING`, `NO_REGRAM_FORWARD`, `INAPP_OFF`, `INAPP_POST` | Create an empty file or folder with one of these names to switch that feature off (or in-app posting on). |
| `StoryGroups/data.json`, `StoryGroups/log.txt` | Story Groups' saved groups and log. |

### Settings in `routes.json`

| Key | Default | Meaning |
|---|---|---|
| `routing` | `true` | Open the matching page on tap (otherwise the app just opens). |
| `badgeFromInstagram` | `true` | Mirror Instagram's own unread count on the icon. |
| `forwardRegramNotifications` | `true` | Forward Regram's own "saw your message" / "is typing" alerts. |
| `regramAlertTap` | `"chat"` | Tap on such an alert: `"chat"`, `"regram"` (Regram's own handling) or `"both"`. |
| `inAppMessages` | `"log"` | While Regram runs: `"post"` notifications for new messages itself, `"log"` only log them, `"off"`. |
| `inAppBetweenOwnAccounts` | `true` | Also notify for messages between two of your own accounts. |
| `photoPreviews` | `true` | While Regram runs, add the photo of a DM (or the cover of a video, shared post, reel or story) to its notification. |
| `groupThreadRoute` | `instagram://direct-thread?thread_id={threadId}` | Where a tap on a group notification goes. |
| `badgeEvidenceLog` | `false` | Diagnostic: log, per chat (as a 5-character code, never a name), why Instagram's count and the add-on's list differ, and write `badge_check.txt` (names, for you only). |
| `badgePreferLeavingOut` | `""` | Diagnostic tie-break; leave empty unless you know why you need it. |

## Known limits

- **The Shortcuts trigger itself** is Apple's. On iOS 27.0.1 it has been reported to miss some
  notifications. Nothing in this add-on can fix that.
- **Badge**: Instagram's number comes from its servers. It ignores chats with no activity for
  30+ days. Rarely it also skips a recent chat for reasons the phone can't see (seen once: a chat
  whose last message was a single emoji). In such cases the add-on doesn't use its own unread
  list, and the icon still shows Instagram's number. The only effect: while Regram is fully
  closed, a relayed message from an already-unread chat can add one extra.
- **Second accounts**: notifications are relayed, but a relayed notification does not say which
  account it is for, so a tap cannot switch accounts by itself. (Regram's own notifications for
  the account in front need no switch.)
- **Free Apple ID**: the 7-day re-sign by SideStore also re-signs the extension; check the
  shortcut afterwards (step 5).
- **New Regram/Instagram versions**: re-run the patch script; its checks tell you what changed.

## How it works (short)

- `src/RGNExtension.m` + `src/RGNCore.m`: the Intents extension. It posts a local notification
  through `UNUserNotificationCenter` under the app's real bundle id (Regram reports Instagram's).
  It talks to the running app through Darwin notify state (heartbeat, relay message, unread-chat
  slots), and stores the badge baseline in a hidden pending notification request.
- `src/RGNApp.m`: app side. Notification delegate hooks, tap handling, badge mirroring.
- `src/RGNRouting.m`: tap routing rules ([docs/ROUTING.md](docs/ROUTING.md)).
- `src/RGNUnread.m`: reads Instagram's inbox cache to know which chats make up its count.
- `src/RGNInApp.m`: notices new messages while Regram is running.
- `src/RGNForward.m`: forwards Regram's own alerts to the real notification centre.
- `storygroups/`: the Story Groups add-on.
- `tools/`: build, patch and static-check scripts. `routing/*.txt` lists every Instagram method
  and instance variable the code uses, so `check_hooks.py` / `check_ivars.py` can verify a new IPA.

## Watusi (WhatsApp): experimental

The same idea is being ported to a sideloaded Watusi. Tapping a notification opens the right
chat in tests on one phone; the relay from real WhatsApp notifications has not been tested yet.
See [watusi/README.md](watusi/README.md) if you want to try it and report back.

## License

MIT, see [LICENSE](LICENSE). This covers only the code in this repository.
