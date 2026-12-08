# Watusi Notifier (experimental)

The Regram Notifier idea for a sideloaded **Watusi** (WhatsApp): the official WhatsApp receives
the push, a Shortcuts automation hands it to an extension inside Watusi, Watusi shows it as its
own notification, and a tap opens that chat in Watusi.

**This is a test build. Only half of it has been tested.** Testers wanted: see
[What to report](#what-to-report).

| Part | State |
|---|---|
| A relayed notification shows under Watusi's icon | ✅ tested (posted by the app itself, on a jailbroken iPhone 13, iOS 16.2) |
| A tap opens the chat named in the title (1:1 and group), also from a cold start | ✅ tested there (Watusi 3 1.3.33 on WhatsApp 26.46.72) |
| The Shortcuts action inside Watusi on a stock phone (SideStore) | ❓ not tested |
| What a real WhatsApp notification hands to the Shortcuts trigger | ❓ not known: no real samples yet |
| Unsaved contacts, calls, picture previews, the icon badge | ❓ not tested / not done |

Unlike Instagram, a paid certificate does not give a sideloaded WhatsApp its notifications, so
this is meant for certificate users too.

This page is the whole guide: you do not need the main README to follow it.

## What you need

- An iPhone with the **official WhatsApp** from the App Store, signed in and receiving
  notifications.
- The **Watusi duplicate IPA** (`com.fouadraheb.watusi`) from the
  [Watusi project](https://github.com/FouadRaheb/Watusi-for-WhatsApp). Nothing of Watusi or
  WhatsApp is in this repository; never share a patched IPA.
- Watusi running as a **linked (companion) device** of the same account ([step 4](#4-link-watusi-to-your-account)).
  The add-on cannot help if Watusi is your only WhatsApp: something has to receive the real push.
- A sideloading tool that keeps app extensions (SideStore: *Keep App Extensions*). On a free
  Apple ID this uses **two App IDs** (Watusi and the extension).
- A **computer with Python 3** (Windows, macOS or Linux) to patch the IPA. Nothing else has to be
  installed.
- For linking: a **second screen** (another phone, a tablet, a computer) to show a QR code on.

## 1. Get the files (on the computer)

1. Download this repository: green **Code** button > **Download ZIP**, and unpack it (or
   `git clone`).
2. From the [Watusi test release](https://github.com/Skrrtin69/regram-notifier/releases/tag/watusi-0.4-test)
   download **`WatusiNotifier.dylib`** and **`RegramNotifierIntents`**.
3. Make a folder `build` inside the repository's `watusi` folder and put both files in it:
   `watusi/build/WatusiNotifier.dylib` and `watusi/build/RegramNotifierIntents`.

<details>
<summary>Building them yourself instead (Theos on Linux or WSL)</summary>

```bash
tools/build.sh            # the extension (and the Regram parts)
watusi/tools/build.sh     # WatusiNotifier.dylib -> watusi/build/
```

On Windows use `tools/wslbuild.sh` and `watusi/tools/wslbuild.sh` from Git Bash.
</details>

## 2. Patch your IPA

Open a terminal in the repository folder and run (on Windows write `python` instead of
`python3`):

```bash
python3 -I watusi/tools/patch_watusi.py path/to/Watusi.ipa out/Watusi_Notifier.ipa --files-access
```

- The result is `out/Watusi_Notifier.ipa`. Your original IPA is only read.
- It adds the extension, the intent definition and `WatusiNotifier.dylib` (loaded weakly: if it
  cannot load, Watusi starts without it). Nothing is signed: your sideloading tool signs it.
- `--files-access` makes the app's Documents folder visible in the Files app, which is where the
  log is. Use it for testing.
- The script stops without writing anything if the IPA does not look like a Watusi sideload IPA,
  or if it is already patched (always start from the original IPA).

## 3. Install

1. Send `out/Watusi_Notifier.ipa` to the phone and install it with SideStore, choosing
   **Keep App Extensions**. If Watusi is already installed with the same bundle, install over it
   (do not delete it first, so that it stays linked).
2. **Restart the phone.** On a fresh install the Shortcuts action only appears after a restart.
3. Open Watusi once and **allow notifications** when it asks.

## 4. Link Watusi to your account

Skip this if your Watusi is already linked.

**Never type your phone number into Watusi to register it:** that moves the account there and
signs the official app out. Use linking only.

The Watusi project describes it under
[Sideloading as linked device](https://github.com/FouadRaheb/Watusi-for-WhatsApp#sideloading-as-linked-device-push-notifictions--icloud-backup).
In short:

1. In Watusi, on the welcome screen, tap the picture three times, open the Watusi preferences and
   switch on **Enable Local Notifications** (Notifications section; Audio). This only keeps
   Watusi alive in the background while you link.
2. Back on the welcome screen: **Agree and Continue**, then **Link this device**. A QR code
   appears. Take a screenshot and send it to the second screen. Be quick: the code is valid for
   under a minute.
3. Open the **official** WhatsApp: **Settings > Linked Devices > Link a Device**, and scan the
   code from the second screen. Wait until Watusi has loaded your chats.
4. Switch **Enable Local Notifications off** again in Watusi's preferences. Left on, it is known
   to log the linked copy out. This add-on does not need it.

## 5. Notification settings

**Settings > Notifications** now lists two apps called *WhatsApp*.

- **Watusi's copy:** notifications fully on. (The Watusi guide suggests turning them off; with
  this add-on they have to be on, because this is the copy that shows the notifications.)
- **The official app's copy:** **Allow Notifications on and Notification Center on.** The
  Shortcuts trigger stops firing if either is off. Lock Screen, Banners, Sounds and Badges can be
  off.

## 6. The shortcut

In the **Shortcuts** app make a new shortcut with a notification trigger (this describes the
iOS 27 layout; older iOS puts the trigger under the Automation tab).

1. **Trigger:** *When I receive a notification from WhatsApp*. The picker shows two "WhatsApp"
   apps; choose **only the official one**, never both. If you cannot tell them apart, pick one:
   a wrong pick does no harm (real messages are simply not relayed, and the add-on refuses to
   relay its own notifications), so switch to the other if the test in step 7 fails.
2. Turn **Automation on** and **Notify off** (run immediately, no asking).
3. **Do not add a filter.** An empty filter row disables the trigger; delete it if one is there.
4. **Action:** search for **Post Regram Notification** and pick the one listed under WhatsApp
   (the action keeps that name for now; it comes from the Watusi copy).
5. Fill the action's fields from the trigger's notification: **Title → Title**,
   **Body → Body**, then expand the action (the small arrow) and set **Subtitle → Subtitle**.
6. Still in the expanded action, turn **Show When Run off**. With it on, nothing appears while
   the phone is locked.
7. The shortcut's **Allow Running When Locked** must be on (it is by default).

If "Post Regram Notification" is not in the list: restart the phone, open Watusi once, and look
again. If it is still missing, the extension was not installed (Keep App Extensions).

**After every reinstall or restart, open the shortcut once** and check that Automation is still
on, Show When Run is off, and there is no empty filter row.

## 7. Test it

1. In the shortcut, type any text as Title and Body and run the action by hand. The result should
   read **Posted** and a notification should appear under Watusi's icon.
2. Put the trigger's fields back (step 5 of the shortcut), lock the phone and have someone send you a WhatsApp
   message. You should get the official app's notification (if you left its banners on) and
   Watusi's copy.
3. Tap Watusi's copy: Watusi should open on that chat. Try a 1:1 chat, a group, and someone who
   is not in your contacts.

Then please send what you saw: [What to report](#what-to-report).

## Double notifications

Every message now arrives twice: once from the official WhatsApp, once from Watusi. For a first
test just leave it like that.

Switching the official app's notifications off does **not** work: the Shortcuts trigger only
fires for notifications iOS actually delivers. What works for Instagram is a **Scheduled
Summary**; it has **not been tested with WhatsApp yet**, so say in your report whether it does:

1. **Settings > Notifications > Scheduled Summary**: turn it on and add the **official**
   WhatsApp (not Watusi's copy).
2. If iOS asks whether direct messages or time-sensitive notifications should still be delivered
   immediately, choose **Turn Off**. Otherwise messages skip the summary.
3. Set the summary time to when you are asleep.
4. Keep the official app's Notification Center switch on.

## What to report

Open an issue (or tell whoever sent you here) with:

1. The action's result text from Shortcuts when you run it by hand.
2. Whether a real WhatsApp message produced a Watusi notification, and what happened on a tap:
   for a 1:1 chat, a group, and someone who is not in your contacts.
3. How the official WhatsApp notification is laid out for a group message: what is in the bold
   first line, what (if anything) in the second, and whether the text starts with a name.
   Describe it; do not send real names or messages.
4. `log.txt` from Files > On My iPhone > WhatsApp (the Watusi copy) > `RegramNotifier`.
   The log contains **no names, numbers or message text**: only counts, lengths and class names.
   On a tap that opens nothing it adds a line of "shapes" (for example "looks like a phone
   number") so the missing format can be added.
5. Your iOS version, and whether you sign with a free Apple ID or a certificate.

## If something goes wrong

- **Watusi does not start after patching:** three crashes at launch in a row switch the add-on
  off by itself, so open it a fourth time. Then send `log.txt`.
- **The action says something other than Posted:** send that text; it names what is missing
  (usually notification permission for Watusi's copy). The texts still say "Regram" and
  "Instagram": read them as Watusi and WhatsApp. "skipped: the same notification was posted a
  moment ago" means the trigger is set to Watusi's copy instead of the official app.
- **Running by hand works, real messages do not:** the trigger is on the wrong WhatsApp, has an
  empty filter row, Automation is off, or the official app's Notification Center is off.
- **A notification arrives but the tap only opens Watusi:** expected when the title is not a
  chat name the add-on can match (see below). The "shapes" line in `log.txt` says what it saw.

## How a tap finds the chat

The notification's subtitle and title are compared with the names of the chats WhatsApp knows
(archived ones included). One match opens that chat through Watusi's own helper
(`-[FRWhatsApp openChatWithJID:]`). If several chats share the name, the one with a message in the
last ten minutes is taken; if none is that fresh, nothing is guessed and Watusi just opens.
Nothing is asked of WhatsApp before an account is set up (WhatsApp aborts if it is).
Three crashes at launch in a row switch the add-on off (`DISABLED_after_crashes.txt` in its
folder; delete it to switch it back on).

## Warning for TrollStore and jailbreak users

Do **not** install a Watusi sideload IPA with TrollStore next to the official WhatsApp as it is.
The IPA's main binary still carries WhatsApp's own entitlements, including its app groups, and
TrollStore keeps them: the copy would open the official app's data. Re-sign it first with its own
identifier and without those app groups.
