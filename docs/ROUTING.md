# Tap routing: which page a relayed notification opens

**Status:** **confirmed on a real phone:** tapping a relayed 1:1 DM opens
that person's chat directly, and clears only that sender's notifications. **Not yet tried:**
every other row of the table, and taps from a cold start (Regram swiped out of the app switcher).

## How it decides

The add-on only sees a notification's Title and Body as text. Two rules are fixed in code:

1. **The title's shape decides first.** A title that looks like a username (letters, digits,
   dots, underscores, up to 30) means "direct message from that user", and a tap opens that chat.
   The message text is then never read, so nobody can steer your tap by what they write.
2. **Only for notifications that are not shaped like a DM** (no title, or the app's name as
   title) is the body matched, and only against Instagram's own sentence: username first, then
   at most "(Display Name)", ", other_user", "and 3 others", then the keyword.

Routes are handed to Instagram's own link handling inside Regram. Nothing is passed to iOS, so
the stock Instagram app can never open instead.

## The table

"Source": **sample** = a real notification seen on a test phone; **reported** = wording found in
captured Android push data or a blog template, not confirmed for iOS; **assumed** = common
English wording with no source found. English only for now. The open web has very few verbatim
iOS notification texts, so most rows need a real sample to be trusted. Samples are welcome as issues.

| Notification | Title | Body starts with | Real tap opens | We open | Rule | Source |
|---|---|---|---|---|---|---|
| 1:1 DM, text | sender's username | the message | that chat | that chat (**confirmed**) | `dm` | sample |
| 1:1 DM, photo | sender's username | "Sent a photo" | that chat | that chat | `dm` | sample |
| 1:1 DM: video, voice, reel share, reaction | sender's username | a generic line | that chat | that chat | `dm` | assumed |
| Missed audio call | `Missed audio call` (exact) | `From <caller's username>` | the chat with the caller | the chat with the caller | `missed_call` | **sample** |
| Missed video call | `Missed video call` | `From <caller's username>` | the chat with the caller | the chat with the caller | `missed_call` | assumed (by analogy) |
| Incoming call while it rings | (the system call screen, shown by Regram itself while it is still running; nothing reaches Shortcuts) | | the call, in Regram | not relayed | | **sample** |
| Story reply, story mention (they arrive as DMs) | sender's username | reply text / "Mentioned you in their story" | that chat | that chat | `dm` | assumed |
| Story reply or mention, if it has no title | none | `user replied to your story` / `user mentioned you in their story` | that chat | that chat | `story_reply`, `story_mention` | assumed |
| Story like | none | `user liked your story.` | your story's viewers | activity page | `story_like` | assumed |
| Post / reel like | none | `user liked your photo.` | the post | activity page | `post_like` | reported |
| Comment, reply to comment | none | `user commented: ...` | the post's comments | activity page | `comment` | reported |
| Comment like | none | `user liked your comment` | the comment | activity page | `comment_like` | assumed |
| Mention, tag | none | `user mentioned you in a comment.` / `tagged you` | the post | activity page | `mention_or_tag` | reported / assumed |
| New follower | none | `user started following you.` | activity page or their profile | their profile | `new_follower` | reported |
| Follow request | none | `user requested to follow you.` | follow requests | follow requests | `follow_request` | assumed |
| Request accepted | none | `user accepted your follow request.` | their profile | their profile | `follow_accepted` | assumed |
| Live started | none | `user started a live video.` | the live video | their profile | `live` | assumed |
| Message request | none | `user wants to send you a message.` | that pending chat | DM inbox | `message_request` | reported |
| "Posted for the first time in a while" | none | `user posted for the first time in a while.` | the post | their profile | `returning_poster` | reported |
| "Just shared a post" | none | `user just shared a post.` | the post | their profile | `new_post` | reported |
| First post | none | `See user's first post.` | their profile | their profile | `first_post` | reported |
| First story | none | `See user's first story` / `user posted their first story` | their story | their profile, opening the story | `first_story` | reported |
| Group chat | group name (not a username) | `sender: message` | that group chat | DM inbox | `group_or_other_chat` | assumed |
| Other suggestions, anything else | any | anything | varies | Regram just opens | none | |

Why some rows stop at the activity page or a profile: the text does not say *which* post or
comment, so the exact one cannot be opened.

Known limits:
- **If Instagram puts the actor's username in the title** for likes or follows (unknown until a
  real sample), it is indistinguishable from a DM and opens that person's chat. This is the price
  of rule 1.
- **A group chat named like a username** opens a chat with a user of that name instead of the inbox.
- **Second account:** with several accounts logged in, Instagram names the receiving account in
  square brackets at the start of the text (reported; exact punctuation and whether it sits in
  the title or the body are not confirmed). The rules skip such a prefix in either place and
  route as usual, but **in whichever account is active**. Switching accounts is not built: it
  would mean hooking Instagram's account switcher, which is neither cheap nor safe to do blind.
  One real sample of such a notification (its structure, not the message) is the next step.

## Routes used (all found in Instagram 457's own binary)

| Page | Route | Handed over through |
|---|---|---|
| Chat with a user | `https://ig.me/m/<username>` | the app delegate's web-link entry (`continueUserActivity`) |
| A profile | `instagram://user?username=<username>` | the app delegate's `openURL` |
| Activity page | `instagram://news` | `openURL` |
| Follow requests | `instagram://follow_requests` | `openURL` |
| DM inbox | `instagram://direct-inbox` | `openURL` |
| A profile, opening its story | `instagram://user?username=<username>&launch_reel=1` | `openURL` |

Checked: `IGAppDelegate` has both entry methods; `ig.me` appears in Instagram's web-link handling
code and Meta documents `ig.me/m/<username>` as opening that chat; each `instagram://` route
above is in Instagram 457's route list (`launch_reel=1` comes from captured push data, not from
the binary). **Not checked, because it cannot be
without running it:** that each route lands exactly where expected, and that the chat route works
for an account you have never messaged.

## Testing without real notifications

Use a throwaway shortcut with just **Post Regram Notification** (Show When Run off does not
matter for hand tests). Type the Title and Body, run it, then **tap the notification** and see
where Regram lands. Leave Title empty where the table says "none".

| # | Title | Body | Should open |
|---|---|---|---|
| 1 | a friend's real username | `hello` | your chat with them |
| 2 | the same username | `liked your story` | still that chat (text is ignored for DMs) |
| 3 | *(empty)* | `USERNAME started following you.` | USERNAME's profile |
| 4 | *(empty)* | `USERNAME requested to follow you.` | follow requests |
| 5 | *(empty)* | `USERNAME liked your story.` | activity page |
| 6 | *(empty)* | `USERNAME liked your photo.` | activity page |
| 7 | *(empty)* | `USERNAME commented: "nice"` | activity page |
| 8 | *(empty)* | `USERNAME mentioned you in their story.` | your chat with USERNAME |
| 9 | *(empty)* | `USERNAME started a live video.` | USERNAME's profile |
| 10 | `Weekend plans` | `USERNAME: who is in` | DM inbox |
| 11 | *(empty)* | `Something new for you` | Regram just opens |
| 13 | *(empty)* | `USERNAME just shared a post.` | USERNAME's profile |
| 14 | *(empty)* | `See USERNAME's first story` | USERNAME's profile, story opening if they have one |
| 15 | *(empty)* | `USERNAME commented: "x started following you"` | activity page (not a profile: quoted text is ignored) |
| 12 | Repeat 1 and 3 after swiping Regram out of the app switcher | | same pages, from a cold start |

Replace USERNAME with a real account's username. After each tap, the log
(Files > On My iPhone > Instagram > RegramNotifier > `log.txt`) gets two lines, without any
message text:

```
routing: title 8 chars, body 5 chars -> rule dm (built-in rules)
routing: rule dm -> https://ig.me/m/{title} via continueUserActivity (as a web link): Instagram answered YES
```

"Instagram answered YES" means Instagram accepted the link, not that it showed the right page.
If a row lands somewhere else, please open an issue with the row number and where it landed.

## Incoming calls: what was seen, and why

Seen on a test phone:
- While Regram's process is still alive, an incoming call shows the system call screen, and it
  comes from **Regram**. Sliding to answer opens the call in Regram.
- When Regram is fully closed, no call screen appears. Only the "Missed audio call" notification
  arrives afterwards (received by the stock app, relayed to Regram).
- The official app did not ring on that phone. Why is not known.
- Nothing reaches the Shortcuts trigger while a call rings, so the relay cannot help at ring time.

From Instagram 457's binary: it has both ways of learning about a call. It registers for
call pushes (`PKPushRegistry`, type VoIP, with the matching receive handler), which is how a
closed app is woken to ring, and it reports calls to the system call screen itself (`CXProvider`,
`reportNewIncomingCallWithUUID:`), which also works for a call learned over its live connection
while running. A free-signed app gets no push service at all, so Regram can only ring by the
second route, while it is running. That matches what was seen. It does not explain the stock app
staying silent: that one has the push route. Possible reasons, none checked: its notification or
call settings on that phone, the call push going to only one registered copy of the app, or the
stock app's registration having gone stale because it is never opened.

## Missed calls

Title `Missed audio call` or `Missed video call` (exact) with Body `From USERNAME`
opens the chat with USERNAME, and the notification belongs to that person's stack.

## Group chats

A group message is relayed as Title = sender, Subtitle = the group's label (`Group chat` when the
group has no name), Body = text. A username-shaped title **with** a subtitle is therefore a group
message, and it never opens the sender's 1:1 chat:

| Situation | Rule in the log | Opens |
|---|---|---|
| The notification carries Instagram's thread id (Regram was running and posted it itself; the relay was merged into it) | `group_thread_by_id` | that group: `instagram://direct-thread?thread_id=...` (confirmed on a phone) |
| No thread id (Regram was not running) | `group_inbox` | the inbox: `instagram://direct-inbox` |

Both routes can be changed in `routes.json` (`groupThreadRoute`, `groupFallbackRoute`). (`?id=` instead of `?thread_id=` opens an empty chat.)

## Regram's own Activity Alerts

"USERNAME / saw your message" and "USERNAME / is typing…" are posted by Regram itself and
forwarded. They are not relayed notifications: own stack, no badge. A tap opens the chat with USERNAME through the
`dm` route; `"regramAlertTap"` in `routes.json` can be `"chat"` (default), `"regram"` or `"both"`.

## Changing it without reinstalling

In Files > On My iPhone > Instagram > RegramNotifier:

- **Turn routing off:** make a folder (or file) named `NO_ROUTING`. Taps then just open Regram.
  Delete it to turn routing back on.
- **Change or add rules:** the add-on writes `routes.default.json` there at every launch. A copy
  named `routes.json` replaces the built-in rules; it is read at every tap. If it is broken, the
  built-in rules are used and the log says so. Fields: `name`, `title` (`username`, `nonuser`,
  `other`, `empty`, `appname`, `any`), `body` (a pattern; ignored for DM-shaped titles), `route`.
  `coldStartDelay` and `warmDelay` (seconds) set how long it waits for Instagram to be ready.
- Before putting a `routes.json` on the phone, check it on the PC:
  `python tools/test_routes.py path\to\routes.json`
  (samples are in `routing/samples.tsv`; add your real ones there).

## If a route misbehaves

| What you see | Likely reason | What to do |
|---|---|---|
| Lands on the wrong page or nothing happens, log says YES | Instagram ignored or reinterpreted the link | Change the route in `routes.json`, or open an issue. |
| Works when Regram was open, not from a cold start | Fired before Instagram was ready | Raise `coldStartDelay` in `routes.json` (try 4). |
| Log says "not ready within 20 seconds" | Regram never became active | Open an issue with the log lines. |
| Anything alarming | | Create `NO_ROUTING`; everything else keeps working. |
