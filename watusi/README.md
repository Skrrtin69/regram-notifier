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

## What you need

- The **official WhatsApp** from the App Store, signed in and receiving notifications.
- **Watusi sideloaded as a linked (companion) device** of that same account. The add-on cannot
  help if Watusi is your only WhatsApp: something has to receive the real push.
- A sideloading tool that keeps app extensions (SideStore: *Keep App Extensions*). On a free
  Apple ID this uses **two App IDs** (Watusi and the extension).
- The Shortcuts trigger "When I receive a notification from an app", as described in the main
  README (developed on iOS 27).
- Your own Watusi sideload IPA. Nothing of Watusi or WhatsApp is in this repository; never share
  a patched IPA.

## Build or download

Take `WatusiNotifier.dylib` and `RegramNotifierIntents` from the Watusi test release and put them
in `watusi/build/`, or build them:

```bash
tools/build.sh            # the extension (and the Regram parts)
watusi/tools/build.sh     # WatusiNotifier.dylib -> watusi/build/
```

On Windows use `tools/wslbuild.sh` and `watusi/tools/wslbuild.sh` from Git Bash.

## Patch your IPA

```bash
python3 -I watusi/tools/patch_watusi.py path/to/Watusi.ipa out/Watusi_Notifier.ipa --files-access
```

- Adds the extension, the intent definition and `WatusiNotifier.dylib` (loaded weakly: if it
  cannot load, Watusi starts without it). `--check` validates without writing anything.
- `--files-access` makes the app's Documents folder visible in the Files app, which is where the
  log is. Use it for testing; leave it out otherwise.
- The script stops without writing anything if the IPA does not look like a Watusi sideload IPA.

## Install and set up

Follow **Install and set up** and **Avoiding double notifications** in the main README, reading
"WhatsApp" for "Instagram" and "Watusi" for "Regram":

1. Install with SideStore (**Keep App Extensions**), restart the phone, open Watusi once and allow
   notifications.
2. Shortcut: trigger *When I receive a notification from WhatsApp* (the **official** one), action
   **Post Regram Notification** from the Watusi app (the action keeps that name for now), with
   Title → *Title*, Subtitle → *Subtitle*, Body → *Body*, Show When Run off.
3. Run the action once by hand: the result should read **Posted**.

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
