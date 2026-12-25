# Notifications

Android receives message pushes over one of three transports: FCM (the default), UnifiedPush, or an always-on background sync. iOS receives them over APNs, and a notification service extension (NSE) fetches and decrypts each message before it shows. An Android push waits briefly for a late message key, while the NSE never does. Android shows each room as a conversation. On both platforms, Reply and Mark as read run without opening Zuno.

This doc also owns the ring push transport (iOS VoIP, Android FCM), the `zuno_push` contract, the badge, notification settings and the push diagnostics hub. Related topics live elsewhere:

- Ring presentation, declines and the extension's fallback ring: `calls.md`.
- The client lease, `EngineHost`, the notify App Group, Keychain items and the `zuno/*` channel table: `app-foundation.md`.
- What a notification says for each event: `chats-messaging.md` (`event_display.dart`).
- Invitation announcements: `rooms-membership.md`. Join requests: `communities.md`. Which security alerts post a notification, and when: `security-verification.md`.
- Why calls ring from the server, and why iOS works this way: `../decisions/push-and-ring.md`.

## Architecture

### Push paths

```mermaid
flowchart LR
  pusher["Synapse pusher<br/>event_id_only"] --> sygnal["Sygnal"]
  pusher --> upgw["UnifiedPush gateway<br/>and distributor"] --> ups["ZunoPushService<br/>instant notice"]
  sygnal -- FCM --> fcm["PushNoticeReceiver, FcmService<br/>instant notice or instant ring"] --> router["FcmRouter"]
  router & ups --> runner["HeadlessPushRunner<br/>app engine or push engine"]
  sygnal -- APNs --> nse["Notification service extension"]
  nse -- "nse/fetch" --> module["zuno_push module"]
  module -- "VoIP push, via Sygnal" --> pushkit["PushKit and CallKit<br/>(calls.md)"]
  module -- "ring push, via Sygnal and FCM" --> fcm
```

Background sync has no push at all: a foreground service keeps `/sync` running.

### Delivery modes and settings

| Mode | Platform | Provider | Mechanism |
|---|---|---|---|
| `fcm` (default) | Android | `FcmDeliveryProvider` | FCM via Sygnal, received by app-owned Kotlin |
| `unifiedPush` | Android | `UnifiedPushDeliveryProvider` | The installed distributor |
| `backgroundService` | Android | `BackgroundSyncDeliveryProvider` | An always-on `/sync` foreground service |
| `apns` (only mode) | iOS | `ApnsDeliveryProvider` | APNs via Sygnal, then the NSE |

- **`NotificationDeliveryProvider` is the transport abstraction**, one per mode. `_AuthGate` starts the active provider on every relevant rebuild while notifications are allowed, so `start` and `stop` must be idempotent. Every provider also re-checks the permission itself, because some callers bypass `_AuthGate`.
- **The platform decides which modes exist** (`capabilities.deliveryModes`). A stored mode the platform does not offer resolves to the platform's default.
- **Registration heals itself.** Transient failures retry with backoff, and one shared check, at start and periodically, re-posts a pusher the homeserver dropped or holds at another address or format. Final failures, such as missing Play services, are not retried.
- **Pushers.** Every pusher uses format `event_id_only`, so no message content passes through Google or Apple and every push costs a fetch. FCM and APNs pushers point at Zuno's own gateway, `push.zuno.chat`, whatever the homeserver and in every build, as Element X uses matrix.org's, because only a Sygnal holding Zuno's FCM and APNs keys can push to Zuno; that Sygnal holds the development apps too. A UnifiedPush pusher points at the distributor server's own Matrix gateway when it advertises one over https, else at the public one, since Dart refuses http (`app-foundation.md`).
- **A failure becomes one `DeliveryFailure`**: a reason and one action, rendered in the screen's language, shown on the home banner and, on iOS, as a problem row on the Notifications page. While notifications are off, only the iOS calls failure still shows, since a VoIP ring needs no notification permission.
- **Auto-fallback.** When FCM cannot work (no Play services, or a build without Firebase config), the user never chose a mode and no FCM registration exists, the mode moves to UnifiedPush if a distributor is installed, else to background sync. A one-time notice says so.
- **Settings → Notifications** holds the permission, sounds, Notify me, Notification content (the preview level) and Diagnostics. Delivery gets its own page only on Android, where there is a mode choice.

### Push handling and posting (Dart)

- **Every Android message push goes through `HeadlessPushRunner.deliver`** into `handleIncomingPushNotification`, which resolves the event and dispatches in a fixed order: ring, room invitation, verification request, message. A server ring push goes through `deliverRing`, which rings through the same `ringFromPush` (`calls.md`).
- **The runner owns the client a push uses.** In the app engine it uses the app's live client. In a push engine it opens a burst client under a background lease (`app-foundation.md`) and keeps it open across a burst, so a burst costs one catch-up sync rather than one per push. That client opens without waiting for its chats to load from the store, so the token refresh and catch-up sync start at once, and the runner starts a push only once they have loaded; every other background client opens fully loaded, because it acts on a chat at once.
- **The runner drops a push** while the app is resumed, syncing and really in front, and when the user is signed out or the lease is denied; a server ring in front goes to the app's own incoming-call flow instead. A locked keyguard never counts as in front, so a hang-up push still stops a ring shown over the lock screen.
- **Post first, refine later.** When the fetch is slow, a "New message" placeholder posts for the room, and the real content replaces it silently. Avatars and photo thumbnails refine the posted line afterwards, so the FCM ack never waits for them.
- **Zuno owns the push fetch** (`ZunoClient.getEventByPushNotification`): it decrypts once and never syncs or waits for a key, because the SDK's own fetch does both on an event it cannot decrypt, holding up every push queued behind it. It syncs for a room the client does not know yet only where the app's sync rules allow.
- **A push skips a cached mute-all rule** (`pushed: true`), because the server pushes only what its rules allow and the push client's cached rules can predate an unmute made elsewhere; the sync path keeps the full check, since its rules arrive with the same sync, so only a push sent just before muting can still show.
- **The fetch contract.** `null` means there is nothing to show, such as a message read on another device, and retracts any placeholder. Only a throw, meaning the fetch failed, keeps the placeholder.
- **A push that cannot decrypt waits for its key until a deadline counted from the push's arrival on the device**, so pushes queued behind one another never stack their waits: at most two syncs (the catch-up in flight, then one more) and one last decrypt, then "New message" and done. A client the push built starts those syncs itself, while the app's client only joins one already running, since the sync coordinator owns its syncs (`app-foundation.md`); a burst client stops waiting once the app asks for the client.
- **The app takes over every "New message" line still showing**, whichever engine posted it, when it starts, after its first server sync (a local one from the app's own edits doesn't count) and on every resume, and replaces each once its key arrives, because a push engine stops watching its line once it reports done.
- **A line whose instant notice the user already swiped away posts silently**, since the notice already alerted for that message.
- **A ring stands in for its caller's "New message" lines** on Android (CallKit's ring leaves them alone). It takes down the lines its caller's locked messages left in that chat, and both posters skip or take back such a line while that caller's ring shows, so either arrival order ends the same. In a one-to-one chat the native instant notice does the same before any Dart runs, while a group keeps its notice, because an `event_id_only` push cannot say who wrote. A line taken down this way never holds back the real message once it decrypts, and a thread the user swiped away stays gone.
- **Read elsewhere is Synapse's receipt rule, as on iOS.** The client catches up beside the fetch, and once that sync has reached the event, a room notification count of 0 means the message was read on another device, so it stays silent.
- **One poster for both producers.** The push handler and the sync path (`MessageNotificationNotifier`) both call `postMessageNotification`, never `showMessage`, with text from `event_display.dart`. Invitations, verification requests and join requests post through it too. The notified-events store makes each event notify once, whichever path posts first.
- **Names wait for the members that name the chat.** The SDK loads no members at startup, and a chat whose members are not loaded names itself from usernames, so every notification name is computed only after those members are loaded from local storage: Dart's lines and "New message" placeholders, the Android name cache the instant notice reads, and the iOS read model's title and partner. A one-to-one chat's partner is loaded even when the chat has its own name, because the partner names the sender and the ring.
- **The sync path clears a room read elsewhere only after that room's posts in flight**, and registers each post before any wait, so a post still loading names never lands after the clean-up of the same sync.
- **Mentions-only** posts other messages quietly, and not at all while Zuno is in front.
- **The sync path ignores the initial sync**, so a cache clear cannot replay old messages as new.
- **An event not yet decrypted posts a "New message" placeholder from sync.** The real line replaces it when the key arrives soon after (the late-decryption stream, `app-foundation.md`), and a decrypted event that needs no notification withdraws it.
- **The sync path also takes down a push's instant notice** for an event that needs no notification, but only for an event the server's push rules would push, since only those left one.
- **An invitation to a room the user asked to join is never announced**, since it answers their own request, on every path: sync, Android push and the iOS extension, which reads those rooms from the read model.

### Chat tones

A soft tone when a message arrives in the open chat, and a lighter one when the server accepts a message of yours, behind **Chat tones** in Settings → Notifications: on by default and independent of every notification sound setting, in Zuno or the phone.

- **The incoming tone replaces the notification the open chat skips.** The open-chat decision plays it only where that notification would have sounded, so a muted chat or a quiet mentions-only message stays silent, and only for a message sent after the chat came on screen, since one sent earlier already sounded as a notification.
- **The sent tone fires when one of your messages in the open chat reaches `EventStatus.sent`**, the local echo the SDK publishes once the server answers, so every send path counts while a failed send or a message from another device stays silent.
- **A message that arrives before its key plays the incoming tone on arrival**, and its later decryption plays none.
- **One tone per burst and per gallery**, with the message tone's 2-second spacing, because a gallery's items reach the server one upload apart; each tone keeps its own spacing, so a sent tone inside the incoming tone's window still plays.
- **Do Not Disturb and Focus are not a rule**, because iOS gives an app no way to follow Focus for its own sounds without a new permission prompt.
- **Native code keeps both tones quiet in silent or vibrate mode and on any call**, the phone's or another app's; Dart keeps them quiet while recording.
- **Both tones play at the media volume**, which the volume keys set in the app, because an iOS system sound follows the ringer volume and Android's notification stream its own slider. Android plays them through `SoundPool` on media usage, iOS through `AVAudioPlayer` in the audio session's tone profile (`chats-messaging.md`).

### Preview levels

One level (`NotificationPreview`, default Name and message) applies on both platforms, with one rule per surface.

| Level | Message line | Reply, Mark as read | Call name |
|---|---|---|---|
| Name and message | Name and text | Yes | Caller or room |
| Name only | Name and "New message" | No | Caller or room |
| Nothing | "Zuno", "New message" | No | "Zuno call" |

- **The level governs every surface that can keep text**, because the OS keeps what a notification showed: the app's own posts, the iOS extension, the Android instant notice, the ring and the Android ongoing call (`calls.md`), and the Android live-location notice, which counts chats instead of naming them at Nothing (`location-sharing.md`).
- **A line's kind owns what each level shows**: Name only hides a message's text but keeps a notice's (an invitation, a join or verification request) and a call summary's, and Nothing hides every text, name and picture.
- **Below Name and message, Android shows no photo thumbnails.**
- **At Nothing, Android drops every avatar, the conversation style and the conversation shortcut, removes the shortcuts it already made and saves no sender's picture on the device**, since the Conversations section and the launcher would still show names and a saved picture would still say who wrote.
- **At Nothing a message still posts on its direct or group channel**, so per-channel sounds keep working.
- **With iOS Show Previews off, a message says "New message" instead of "Notification"**, because every message notification carries a category (with actions only at Name and message) whose hidden-preview placeholder says so; invitations, calls and system lines keep the system default.
- **On an iOS version that can keep a deleted notification's text, the preview choice suggests Name only**, in Settings and onboarding's privacy page alike.

### Stored lines

**A thread's posted lines live in one app file as bookkeeping only** (Application Support on iOS, the files directory on Android), never in preferences, which iOS backs up. Per line it holds the event, sender, kind, time, placeholder and quiet flags and a local image, and per thread the preview level it was posted at; it holds no text, names or pictures, so each post rebuilds them:

- **Android reads earlier lines back from the notification showing only when it was posted at the current level**, else rebuilds them from the encrypted database, decrypting without storing, so "New message" from a lower level never outlives raising the level.
- **iOS never rebuilds earlier lines**, because its notification shows only the latest one.
- **The store serializes its own writes, and each write drops the threads whose notification is gone**, so a dismissed conversation leaves no IDs behind; threads and the lines per thread are capped.

### Android presentation

- **One notification per room.** Its id is an FNV-1a hash of the room id, because Dart's `String.hashCode` is not Java's and native code must hit the same id.
- **Each join request gets its own notification**, apart from the room's conversation, and it clears once the request is answered.
- **Each room is a `MessagingStyle` conversation** above preview Nothing: a thread of its latest lines plus a long-lived conversation shortcut, which puts it in Android's Conversations section.
- **Shortcuts of rooms the user is no longer in are removed**, after the first sync and whenever a sync reports a room left.
- **Security alerts** (a new sign-in, a recovery code replaced on another device) post on the `security` channel, "Security alerts", which chat mute cannot silence. They post only while Zuno runs, since the app's own sync raises them, and a tap opens Your devices.
- **Reply and Mark as read** run in flutter_local_notifications' (FLN) action engine. They go to the running app first, through its live route (`calls.md`). With no live app, they open a one-shot client under a background lease.
- **`LocalNotifications` is the one FLN host**: it owns the channels and categories, every tap and action response, and the background action handler, while messages, security alerts and rings each post through it and read only their own taps.
- **Native code a notification action can reach lives in one real `FlutterPlugin`, `zuno_notifications`**, because FLN builds its action engine itself and only registered plugins reach it; a hand-attached channel exists only on the engine that attached it. On an engine without the handler, a call throws `MissingPluginException`, which best-effort callers swallow: no ring, no vibration, no error.

| Channel group | Channels |
|---|---|
| Chats | `direct_messages`, `group_messages`, `quiet_messages` (low importance) |
| Calls | `calls_ringing`, `calls_ringing_group`, `calls_ongoing` |
| Account | `security` (security alerts) |
| Background | `background_sync`, `uploads` |

### Android: FCM pipeline

FCM is app-owned Kotlin on the Firebase Android SDK, in the app module. Dart reaches it only through `FcmBridge` over `zuno/fcm`.

1. `PushNoticeReceiver`, beside Firebase's own receiver, drops duplicates and posts the instant notice for an event push. For a ring push, while Zuno is signed in and not in front, it opens the payload and rings at once (`calls.md`).
2. `FcmService` handles a badge push natively: an `unread` count of 0 clears the chat notifications and deletes the stored lines without booting an engine. It hands an event push, or a ring push's opened ring, to `FcmRouter` and waits for Dart's ack, so the process keeps service priority and Firebase's wake lock while Dart works. A ring push is judged once: the service takes the receiver's verdict rather than opening the payload again.
3. `FcmRouter`, over the pure, JUnit-tested `FcmRouting`, picks the engine:

| Situation | Result |
|---|---|
| The app engine is ready, or starting within its grace period | The app takes the push |
| No app engine takes pushes | A headless engine (`--fcm-bg`), booted if needed |
| An engine goes away with pushes in flight | The pushes are re-sent to another engine, and Dart dedupes them |
| A push has gone stale | It is finished, never replayed, so no stale ring |
| A headless engine is idle | It retires only once it answers that it is quiet, because an engine destroyed mid-write loses that write |

- **One classifier for every Android push** (`PushKind`, in `zuno_notifications`): test, message, badge, ring or ring end (data pushes carrying only a sealed ring payload, which get no instant notice; a ring end never starts Dart). FCM and UnifiedPush both switch on it, so a rule for one kind of push lives in one place.
- **The instant notice** is a "New message" line posted natively before any Dart runs, under the room's notification id and its cached name, or under "Zuno" with no conversation at preview Nothing. It posts only while the app is not in front, nothing shows for the room, and Notify me is not mentions-only. Dart later replaces it in place or retracts it.
- **The name cache holds no names at preview Nothing** and is rewritten whenever the level changes; iOS never writes it, since nothing there reads it.
- **Tokens.** FCM auto-init stays off until `getToken`, so a device on another mode never talks to Firebase. The deprecated token APIs stay, because their replacement needs Firebase's newer installation-ID registration, judged too new for the push path.
- **The ring registration follows FCM** (the `zuno_push` contract): every FCM token the app registers is registered for rings too, a resume re-registers when the module holds another token, and stopping FCM delivery removes the ring registration at once, so UnifiedPush and background sync get no server ring.

### Android: UnifiedPush, background sync and push engines

- **`ZunoPushService` replaces the UnifiedPush plugin's service**, because the connector's bound-service delivery holds no wake lock. It builds on the connector's own `PushService` and hands each event to the plugin itself, because the plugin's service builds an engine as it starts, which would hold up the instant notice. It posts the instant notice and takes the push wake lock as the message arrives, before handing it on, and holds it until Dart has handled the push, its key wait and any ring it holds included.
- **The service picks the delivery engine for every connector event, on the main thread**: the app engine, else a headless engine (`--unifiedpush-bg`) it boots or replaces. The connector calls in on a background thread, and engines start only on the main thread.
- **A headless engine is replaced only when an app engine attached after it booted**, because that engine's plugin took the pushes; an engine that merely registers the plugin, such as the notification-action engine, leaves it in place.
- **Push engines register an explicit plugin allowlist** (`PushEnginePlugins`), not the generated registrant, because some plugins carry process-wide state. flutter_webrtc, for one, repoints its process-wide singleton at the newest engine that registers it, which would send a live call's WebRTC events to a push engine.
- **A distributor that drops Zuno takes Zuno's pusher with it**, or the homeserver keeps pushing to the old address and a distributor still subscribed to it delivers every push twice; likewise a pusher post that comes back after its registration was dropped or replaced is not kept, and deletes what it posted unless the replacement has the same address.
- **Battery.** Every mode asks for Zuno's battery exemption (see Decisions), and UnifiedPush for the distributor's as well. Where a maker's autostart screen exists, Delivery shows an Autostart row and onboarding asks once (`onboarding.md`).
- **Background sync** is a foreground service keeping the app's `/sync` running, typed `specialUse` on Android 14+. In the background it uses the long long-poll and pauses while the device has no network (`app-foundation.md`).
- **The service keeps the Flutter engine alive while it runs**, so Back or a swipe from Recents never stops delivery. It is not sticky, so a service the system kills ends with its notification instead of returning with no engine to sync.
- **Designed, off: UnifiedPush over WebPush** through Zuno's gateway instead of a third-party Matrix gateway. It needs a WebPush pushkin in Sygnal first.

### iOS: APNs alerts

- **The pusher's app id** (`im.zuno.chat.ios` or `.ios.dev`) follows the APNs environment, read from the signing profile at runtime, because a token sent to the wrong environment is rejected and its pusher deleted.
- **The pusher's `default_payload`** is a "New message" alert with `mutable-content: 1`, which runs the NSE. The static text shows only when the NSE cannot run. The payload names the message tone only while Message tone is on, so toggling the tone re-posts the pusher.
- **Dropped pushers are counted.** Sygnal deletes a pusher only after APNs rejected its token, so the app counts each drop before re-posting and shows the count in the banner and diagnostics. A quiet re-post would hide a wrong environment, topic or encoding.
- **The app presents in front, the NSE out of front.** In front, the app posts from sync and records what it showed, so no event shows twice, and a pushed or catch-up alert that arrives in front shows nothing.
- **The app holds back an event or invitation whose alert the extension already claimed**, so an alert the user dismissed never comes back when Zuno opens.
- **An extension alert hidden in front is posted by the app instead.** Native code records the hidden alert's claims (its event, and for an invitation the claim the extension stamps into it) in an app-written set, off the main thread, and only then signals Dart, which re-checks every held-back claim in one call and posts those whose alert was hidden.
- **Hidden alerts get their own set rather than releasing the extension's claim**, because a released claim would let a later catch-up or duplicate push re-show an event the app chose not to notify about.
- **The app refines its own "New message" placeholder even after it leaves the front**, because it already marked the event shown, so the extension never will.
- **The badge is computed on the device**, from rooms with unread messages or an invitation. The app sets it from sync, and the NSE with each line. The iOS Sygnal apps need `send_badge_counts: false`, or receipt-driven badge pushes overwrite it.
- **Alerts leave once read.** The app removes a read room's pushed alerts, and the NSE sweeps them on its next fetch.

### iOS: the notification service extension

The target is `ios/NotificationService/`, with its logic in `ios/NotifyShared/` (`NsePipeline`), Swift only. Every notification rule the app and the extension both apply, such as payload parsing, decoding each App Group file, the preview level, the claim keys (Dart passes typed claims) and which delivered lines a read clears, has one owner there, so the two sides never disagree.

1. With no read model (before first unlock, or signed out), Apple's static alert passes through.
2. A floor goes in first, the room's name and "New message", so a timeout still shows names. The event is then claimed, once across concurrent runs, so a second push for it is dropped, even on a timeout. At preview Nothing it stops there, with no network call.
3. `POST nse/fetch` returns the event only if it is recent, unread and notified this user, else `read` or `gone`.
4. An encrypted event decrypts with a Megolm session the app exported, through the app's own vodozemac.
5. `NseClassifier`, a Swift twin of the Dart decisions, picks the line. Catch-up and the badge follow.

| Outcome | Shows |
|---|---|
| Message, invitation, verification request | The line at the preview level. Under mentions-only, other messages show passively, with mentions in encrypted events matched on the device |
| Call invite, recent by the server clock | Dropped once CallKit rang, else the fallback ring (`calls.md`) |
| Read, duplicate, `gone`, or nothing to show (edits, reactions, own events) | Dropped |
| Rate limited | A quiet floor |
| Undecryptable, no credential, route failure | A loud floor |

- **Only a definite answer drops a push**, which Apple's filtering entitlement allows: a failed or rate-limited fetch still shows a floor, because it never proved there was nothing to show.
- **A dropped push sets the badge through the notification center**, because an empty notification cannot carry one.
- **A one-to-one chat's sender is named after the stored partner** when the fetch brings no name, the same rule the ring uses, and after the username only when neither exists.
- **Catch-up.** Each fetch reply also carries `missed` events and `read_rooms`, so the extension posts what it missed and takes down alerts for rooms read elsewhere. It exists because APNs keeps only one pending push per app for an offline device.
- **Catch-up claims stay pending until their line is posted**, an invitation's room claim included, and the next run releases the pending claims of a run that died, so an event a killed run claimed but never posted can still show.
- **A catch-up invitation is marked for the app only once its line is posted**, because the app reads the mark as "already announced" and holds back its own alert, so a refused post would leave the invitation shown by no one.
- **Trimmed session export.** Per room, the app exports only recent sessions, each starting just past what it had already decrypted, so the extension can decrypt new messages but never history. Muted rooms, idle rooms, preview Nothing and notifications off export none, and neither do rooms the account left, once a sync has said which rooms it is in.
- **Sessions are ranked and aged by the time of their newest decrypted message**, never by when the key arrived, so an old key restored or forwarded today never reads as recent.
- **An export never starts earlier than the last export of that session did**, so a session whose decrypt record was reset never hands the extension history.
- **A forwarded or backup-restored session is exported only once something decrypts with it**, because its arrival says nothing about new messages and exporting it would hand history to the extension. A backup copy that replaces a session already exported stays exported, from where that export started.
- **The iOS sign-out wipe forgets the exporter's records**, because the process outlives the account and a same-session sign-in must start clean (`app-foundation.md`).
- **The extension's credential** is minted by the app (`POST nse/credential`) and re-minted well inside its expiry, so the extension never holds a Matrix token.

**The read model** (`zuno-nse/` in the notify App Group) is written by the app over `zuno/nse` and read by the extension. `ReadModelPublisher` writes it after syncs and at pause, and `NseServices` keeps the credential, the badge and the extension's outcomes.

| File | Written by | Holds |
|---|---|---|
| `meta` | App | The account, settings, unread rooms, mention rules and rooms the user asked to join |
| `rooms/<t>` | App | Title, DM partner and exported sessions |
| `ledger` | App | Recent CallKit calls (`calls.md`) |
| `shown.app`, `shown.nse` | Each side | Events already shown, or claimed by the extension, so nothing shows twice |
| `hidden.app` | App | Claims of extension alerts the app hid in front |
| `nse.marks` | Extension | What the app must act on, such as call summaries and invitations |

Files are sealed under the notify Keychain item and named by HMAC tokens, and thread ids, `userInfo` and the CallKit handle carry only tokens. Dart never sees the key.

### iOS: taps and actions

- **Runner is the `UNUserNotificationCenter` delegate** and completes every response exactly once. FLN completes its own notifications synchronously, so a response still open after FLN is a pushed alert or extension line, and a tap on one opens its room.
- **Reply and Mark as read run in the app's own Dart.** Native code queues the action under a background task, `EngineHost` starts the app headless if needed, and the app's client runs it. A Reply that fails leaves a "not sent" line in its thread.
- **Wake locks are background tasks on iOS.** Sends hold one until the SDK returns, so a message sent just before leaving Zuno finishes its key share and the recipients' extensions can decrypt it.

### `zuno_push` contract

`zuno_push` is a Synapse module in its own repo, at `/_synapse/client/zuno/push/v1/`. This repo implements only the client side. iOS needs the module for rings and message content. Android uses it for server rings, `health` and `test`, and without it still rings from the call's message push.

| Endpoint | Caller, auth | Purpose |
|---|---|---|
| `PUT voip`, `DELETE voip` | App, Matrix bearer | Register or clear this device's ring registration: app id, push token and payload key |
| `DELETE device` | App, bearer | At sign-out, forget everything held for this device |
| `GET health` | App, bearer | Pusher, ring and credential health |
| `POST test` | App, bearer | A test alert through Synapse's own pusher |
| `POST nse/credential` | App, bearer | Mint the extension's credential (30-day expiry) |
| `POST nse/fetch` | Extension, `ZunoNotify` credential | The pushed event, `read` or `gone`, plus catch-up |
| `POST ring/status` | Extension, credential | Whether the module rang this device for a call (`calls.md`) |

What the app relies on:

- **Every module reply carries `X-Zuno-Push: 1`.** A reply without it, such as a proxy page or Synapse's own 404, is a route failure, never an answer. The extension shows a loud floor for it, so a misrouted proxy never silences notifications.
- **Reply shapes.** Errors are Matrix-shaped, with `retry_after_ms` on a rate limit. Every 200 carries `server_ts`, which serves as the server clock. Clients ignore unknown fields, so the module can add fields without breaking older apps.
- **The fetch scope.** `ok` means the event notified this user, is still unread by Synapse's own thread-aware receipt rule, and is recent. `gone` is deliberately uniform, so the endpoint never confirms that an event exists.
- **Credential rotation.** Minting replaces the credential, and the previous one stays valid for 10 minutes, so an extension in the middle of a push never fails on a rotation.
- **Failures.** Route, network, startup (`IM.ZUNO.STARTING`), 5xx and rate-limit failures back off quietly, while a refusal such as `IM.ZUNO.PUSH_DISABLED` surfaces to the user. Starting has its own code so a module still running its startup checks never reads as disabled. `DELETE voip` and `DELETE device` are never held back by startup, so sign-out always reaches the module.
- **Server routing.** Message pushes go from Synapse's pusher to Zuno's gateway, which must accept requests from any homeserver; while it can't be reached every alert push is dropped and Delivery still looks healthy. The module posts rings to Sygnal directly, so rings and message pushes can fail independently, and `GET health` shows which.
- **Ring push transport.** The module watches `m.call.member` and sends one ring push per target device through Sygnal, at least once, and the device drops repeats by call:

  | Platform | Sygnal app | Push |
  |---|---|---|
  | iOS | The VoIP apps (`im.zuno.chat.ios.voip`, `.ios.dev.voip`) | A PushKit VoIP push |
  | Android 9+ on FCM | The FCM app (`im.zuno.chat.android`) | A high-priority data push whose `default_payload` carries only the blob, as `z`, with no event id, room id or content |

  The blob is one sealed, fixed-size format on both platforms: ChaCha20-Poly1305 under the device's own key, with the key id and expiry as associated data.
- **Ring end push (Android only).** When the caller hangs up, another of the user's devices answers, or the call's last membership goes, the module sends each Android device it rang a normal-priority data push carrying only a sealed blob as `ze`, with `"kind": "end"` inside. Native code stops the ring and marks the call resolved before any Dart runs, so a ring never waits on the summary push or its key. It is normal priority because it shows nothing (see Decisions), a blob under `ze` without `"kind": "end"` counts as forged, so a captured ring cannot be replayed as an end, and an end applies however late it arrives, since call ids are never reused. iOS gets none, since every PushKit push must report a new call.
- **Ring registration.** The app sends `PUT voip` with the ring app id (a VoIP app on iOS, the FCM app on Android), its push token (PushKit or FCM) and its payload key at sign-in, and again when any of them changes or the registration has aged; the module keeps one registration per device, replaced on each PUT. It never depends on notification permission. The key is new for each session and token, and the previous key still opens blobs for a grace period. Only a signed-out device turns its rings off, so a locked Keychain or a missing read model never silences later calls. Start and registration do nothing while signed out, so one racing a sign-out never registers the device again.
- **The Android ring key** is random, wrapped by an Android Keystore key, since the Keystore cannot hold ChaCha keys. A key the Keystore cannot read fails that push and is never replaced there; the app replaces it when it next asks for its key and registers right after, because only a registration tells the module the new key.
- **Shared vectors** in `test/fixtures/push/` (the ring blob, opaque ids, sealed files, the extension's decisions) run in Dart and Swift tests, the ring blob in Kotlin's too, the ring end blob in Kotlin's alone, and the module must pass the same files.

### Push diagnostics hub

Settings → Notifications → Diagnostics, on both platforms. `push_diagnostics_report.dart` builds its sections from a native snapshot (`zuno/push_diag`) and server checks, chosen by the data present and the capability flags, never by a platform check.

Both platforms show the permission, this device's registration and the module's health. iOS adds the VoIP registration and recent rings, the extension's recent runs, and MetricKit exit and crash summaries, where exits count only kills that point at a defect (`crash-reporting.md`).

- **Every native read is best-effort.** A failed read shows as unknown, never as a denial.
- **A missing or disabled module** is informational on Android, which still rings from the call's message without it, and a problem on iOS.
- **A refused VoIP registration** shows the module's answer under Calls until a registration goes through or the user signs out, since the home banner cannot say why calls will not ring.
- **Send a test notification** goes through the module and Synapse's pusher, so it is unavailable without the module or under background sync. It shows even in front. On Android a test push never reaches Dart (`PushKind.TEST`), so Dart never fetches its fake event.
- **Recent pushes** merges the FCM delivery log, the extension and app logs and the call ledger into one list, never with text or names. Android shows it only under FCM, the one mode where app code sees every push.
- **Push target** shows this device's pusher details and last error, and lets the user remove other registrations; the last error is raw exception text on purpose, since this is the technical diagnostics page.
- **Share diagnostics** redacts Matrix ids, URLs and long tokens, and is always English because support reads it, while the screen follows the phone's language.

## Decisions

- **FCM is app-owned Kotlin, not the Flutter Firebase plugins.** `firebase_messaging` builds its own background engine, so the app could not route a push to the running app, choose that engine's plugins or hold the service while Dart works. A Flutter plugin would also compile Firebase into iOS.
- **UnifiedPush comes from its Android implementation package, not the `unifiedpush` umbrella**, because the umbrella also brings its Linux implementation, whose WebPush crypto library then builds into both mobile apps.
- **Pushes go to the running app first.** While the app holds the client lease, a push engine cannot open a client at all, and the app's warm client skips an engine boot.
- **FCM first, then UnifiedPush, then background sync.** Only a high-priority FCM message earns a temporary power allowlist, while the fallbacks depend on battery exemptions.
- **Every Android mode asks for the battery exemption, FCM included**, because some makers cut a background app's network soon after the screen goes off, even inside FCM's temporary allowlist, which leaves the push unable to fetch and stuck on "New message".
- **An instant notice whenever the app is not in front.** A cold push takes seconds to reach the screen, while the notice lands at process start.
- **No foreground service on the cold push path.** Its gain is unmeasured and Play's foreground-service policy would apply, so the cold path stays in the background CPU class.
- **Every high-priority push ends in a notification**, because FCM deprioritizes an app whose high-priority messages repeatedly show nothing. Only a message already read elsewhere, a declined call summary and a ring push that must not ring stay silent, and the module keeps the last rare by never sending a ring it knows is stale.
- **The app maintains server push rules** (`server_push_rules.dart`). Override rules stop `m.annotation` and `m.reference` relations from pushing, since those stay cleartext in encrypted events, so encrypted reactions, call declines and verification follow-ups never push. `.m.rule.message` gets a `sound` tweak, because Synapse otherwise sends an unencrypted event at normal priority, which Doze holds. The cost is that other clients on the account play a sound too. An event that must never notify gets a cleartext relation, not a new push rule.
- **Notification actions stay in Dart.** On Android a native renderer would re-implement `MessagingStyle` and `RemoteInput`. On iOS a second engine would mean a second client, so native code only queues the action.
- **No explicit group summary.** Native Mark as read cancels a chat notification before Dart runs and would leave a childless summary, which Android shows as an ordinary notification. Android bundles four or more chats by itself.

## Gotchas

- **The APNs pushkey is the token bytes in base64, never hex**, because Sygnal base64-decodes it and hex decodes to junk that APNs rejects, deleting the pusher with no symptom.
- **`stopAllNotificationDelivery` is every sign-out's push teardown**, run while the token still works (`authentication.md`): it stops every mode, and wherever the ring registration ran, tells the module to forget the device and turns rings off. The read model and the notify and VoIP Keychain items go with the sign-out wipe (`app-foundation.md`), whose failure is retried at the next launch.
- **The read model mints no keys while signed out until the publisher reopens it at its next start**, so a write racing sign-out never recreates the notify Keychain item.
- **A notification-permission revoke kills the process**, so both push providers' `stop` fall back to the persisted registration, or the pusher would stay on the homeserver.
- **A pusher delete is skipped once signed out, and an unknown or missing token counts as done**, because the homeserver drops a device's pushers with the device.
- **Sygnal omits falsy counts and drops the empty badge push**, so an `unread` 0 clear may never arrive and the next sync cleans up instead.
- **Background audio hardening mutes app-process sound** once no activity is visible, so one-shot sounds play as a channel's own sound, which the system plays.
- **Release builds strip any resource only Dart names**, so `res/raw/keep.xml` keeps every one (the message tone and the notification icon), and a test fails if a sound or drawable Dart names is missing from it; without it the channel's tone fails to load and only Zuno's own vibration fires, and a notification without its icon is refused.
- **The chat-tone player lives in the app module, not `zuno_notifications`**, because the tones are the app's own `res/raw` files, which a plugin can't reach; native code names them through `R.raw`, so resource shrinking keeps them with no `keep.xml` entry.
- **Every tone comes from `tool/generate_tones.py` in the smallest format that keeps a pure tone clean**: Ogg Vorbis for Android's players, 16-bit PCM WAV for call tones, which Android decodes itself into call audio, and 16-bit PCM CAF for iOS alert and CallKit sounds, because µ-law and IMA4 (iOS's only compressed alert format) lay audible hiss over a sine; Android-only tones are limited to Android in `pubspec.yaml`, so the iPhone app doesn't ship them.
- **An Android tone must be a file type the build stores uncompressed** (`.ogg` or `.wav`, never `.flac`), because the channel sound and the ringtone open it by file descriptor, which fails on a compressed file.
- **Changing a channel's sound or importance takes a new id, and a deleted id never comes back**, because Android keeps a channel's settings once it exists and restores them when a deleted id is created again.
- **The instant notice never creates a channel**, so a missing channel means no notice.
- **Message vibration is done by hand with notification usage**, because message channels have vibration off and Android 12+ drops background vibrations of other usages.
- **A call or invitation push first gets the instant notice**, since `event_id_only` carries no event type, and Dart then replaces or retracts it.
- **On Android, a room's first pushed message shows an unread count of 2**, because the system counts every changed repost unless the previous post was alert-once, so the notice's replacement counts and the next message does not; an exact count would need a silent repost that drops a live heads-up, so it is left as is.
- **The FCM ack must not wait on a ring hold**, because the service handles one message at a time and the hang-up push would queue behind the hold.
- **FCM and UnifiedPush share one push wake lock with a hold per push**: each hold needs its own release, matched by its push, and a release that matches no hold never lets go, because a redelivered event or a release replayed to a new engine would otherwise cut the lock mid-push.
- **The push wake lock outlasts each release by a moment**, because some makers start a notification's sound only after a delay and hold no wake lock meanwhile, so a phone that sleeps first plays it only once woken.
- **A plugin a push engine calls must be in `PushEnginePlugins`**, or its `MissingPluginException` is silently swallowed.
- **FLN stores the background action handler by function name and file** (`local_notifications.dart`), so renaming or moving it leaves Reply, Mark as read and Decline dead on every notification posted before the update, until the app or a push next starts.
- **Every Dart setting and record native Android code reads or writes is a raw SharedPreferences key**, or the stored lines' file, because headless engines have no provider scope and the instant notice and instant ring read them before any Dart runs. Native code declares them all in one object (`FlutterStore`), and Dart and Kotlin tests both check it against one fixture (`test/fixtures/push/flutter_store_v1.json`), so a renamed key or changed record fails a test instead of going quietly unread.
- **A long-lived push engine's SharedPreferences cache goes stale**, so each push re-reads Notify me and the preview level from storage, and all of its posts share that one read.
- **Each maker's autostart package must be listed in the manifest's `<queries>`**, or Android 11+ hides it and the Autostart row never appears.
- **Background sync must not be `dataSync` on Android 14+**, because Android 15 caps that type at 6 h a day and crashes the app past it.
- **FLN on iOS must never prompt and gets no categories**, because its prompt would stall cold start and its categories would replace the set native code registers.
- **On iOS, the app's claim check and the hidden-alert signal can land in either order**, so a signal that arrives during a check makes Dart re-check right after holding back, or that alert never posts.
- **On iOS, Runner handles any response FLN did not complete synchronously**, so an FLN upgrade that completes asynchronously would open a tapped room twice.
- **iOS reports a Keychain unavailable before first unlock under more than one error, and each counts as locked**, so the extension passes Apple's alert through and a ring stays generic, never reading as signed out.
- **The extension needs `flutter_vodozemac`'s `ios_decrypt_event` and `ios_free_result`**, and an upgrade that drops them turns every encrypted push into a floor, which `VodozemacMegolmTests` catches.
