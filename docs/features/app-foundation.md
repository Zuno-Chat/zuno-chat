# App foundation

The layer every screen sits on: one Matrix client per process, startup, navigation, look and motion, the android/ios split, the iOS project and its single Flutter engine, encrypted storage, the sign-out wipe, connectivity, error handling and localization.

## Architecture

### Client and startup

**One `Client` for the app's lifetime.** `createMatrixClient()` (`matrix_client_provider.dart`) builds a `ZunoClient`, which is awaited before `runApp`. There is no repository or service layer: screens call SDK methods directly, and the SDK types (`Client`, `Room`, `Event`, `Timeline`) are the app state. Riverpod only exposes the client and the streams derived from it.

| Provider | What it gives |
|---|---|
| `matrixClientProvider` | The `Client`, overridden in `main.dart` with the started client. |
| `isLoggedInProvider` | Login state, seeded with `client.isLogged()` because `onLoginStateChanged` never replays its current value. |
| `firstSyncProvider` | Done once a first sync has finished, or at once for a restored session. Onboarding and the chat list's empty state wait on it, because `client.login` can give up waiting for that sync. |
| `connectionStatusProvider`, `isOfflineProvider` | Connectivity (below). |

**Late decryptions are announced app-wide** (`LateDecryptions`, one per client). The SDK re-decrypts a timeline event whose key arrives late but announces it only on a deprecated stream, so this watcher re-announces it for every reader outside a `Timeline`: the ring, call signals, the unread correction and the media feed read its stream (every timeline event, late ones included) instead of `onTimelineEvent`, and the in-app notifier reads its late ones. A reader can also hand it a locked event no sync carried, as reply quotes do, or have it try one once, as the chat list preview does (`security-verification.md`). It watches a locked timeline event for a bounded time and a handed-over one until its key arrives (within a cap on how many it holds), drops one deleted before its key arrived, and leaves a room's last message to the SDK, which mends it when the key arrives.

**The HTTP stack is Zuno's own native client** (`packages/zuno_http`). `appHttpClient` makes every HTTP client and `appWebSocket` every WebSocket, and the `direct_network_client` lint flags any other client in `lib/`.

| | Android | iOS |
|---|---|---|
| HTTP | Cronet, always the copy bundled in the app | URLSession |
| WebSocket (the LiveKit signal) | OkHttp | URLSession |

- **Native, because `dart:io` reads proxies only from environment variables phones never set, never starts iOS VPN On Demand, and speaks only HTTP/1.1.** Both native stacks follow the phone's proxy, PAC file and VPN, and add HTTP/2 and HTTP/3.
- **Android never uses another Cronet**: not the platform's HttpEngine (years behind), not Play Services' (never ready in a fresh push process), not the Java fallback (no HTTP/2 or HTTP/3). The engine is a hard dependency, like SQLCipher: one that fails to start is a startup error, with no fallback.
- **Nothing reaches the disk or Google**: neither platform keeps an HTTP cache, cookies or credentials, and a manifest opt-out stops Cronet reading remote flags or sending telemetry.
- **No 0-RTT early data on either platform** (Cronet's default is switched off), because it would save one round trip after an idle connection but send the access token without forward secrecy and open to replay; turning it on takes both apps' switches and Cloudflare's 0-RTT setting.
- **iOS 26.6 and later run URLSession's newer loader**, the only one that can send early data, so turning it on stays one switch; earlier iPhones keep the classic loader, since Safari before 26.6 failed requests when a server refused its 0-RTT.
- **Every exchange starts in Dart, and every native request reaches an end.** Native never messages Dart first: Dart pulls each head, response chunk and upload buffer, and a request ends succeeded, failed or cancelled, which frees it natively. A request that never ends is the leak in `cronet_http` (dart-lang/http#1919) that made us build our own. A deadline, an abort, a cancelled or unread body, `close()` and an Android engine detach all cancel natively, and an upload's source stream is always released.
- **Dart owns every deadline, and the native stacks set none**: a connect limit, a limit on waiting for the answer and one on silence between chunks, set per client kind (a Matrix client keeps only the SDK's own) or per request. Only Android reports a connect phase, so iOS has no separate connect limit, and iOS's own request timer is pushed past any deadline because it kept running while Dart paused a body.
- **Redirects are followed in Dart, the way `dart:io` did**, because neither stack may follow them itself: sensitive headers survive only a same-origin hop, and a redirect to http is refused.
- **Dart refuses cleartext HTTP.** The client refuses anything but https and wss before it goes native, and the process-wide `HttpOverrides` (`app_http_overrides.dart`) refuse it for any `dart:io` a plugin still uses and set the User-Agent the native client also sends. Android's network security config and iOS ATS are only backstops, since ATS exempts IP-address hosts. A refused connection throws its own exception, so callers can tell it from an unreachable server.
- **One native engine per process**, shared by every Flutter engine, because an engine per client exhausted Android's broadcast receivers (dart-lang/http#1308).
- **Known limits, set by the platforms:**
  - iOS ATS demands TLS 1.2, forward secrecy and Certificate Transparency, so a homeserver with weak TLS works on Android and fails on iOS.
  - Cronet allows an HTTP/1.1-only server six connections, so there a long poll and five downloads make a send wait.
  - No HTTP/3 through a proxy, and no proxy that asks for a login.
  - Android makes no HTTPS-record DNS lookups, so its first request to a server is never HTTP/3.
  - iOS HTTP/3 can stall for seconds behind some home routers on a request sent a minute or two after the last (Apple FB16097749).
- The SDK refreshes an expiring token only inside its sync loop, so `FreshTokenHttpClient` holds any request carrying the current token until one shared refresh has run, and drops it if that refresh ended the session. Without it, requests racing the first sync at cold start would go out with an expired token.
- **The SDK's request timeout covers only the response body, never the wait for an answer**, so a connection that dies after its last byte waits forever. `UploadHttpClient` therefore aborts every upload, and every other request made inside a send (a `SendScope` zone value set by the room's sender), after 30 s without progress, which still falls inside the SDK's one-minute send window, so the SDK retries once on a fresh connection. Progress counts per small piece of the body, so uploads sharing a slow link each still count as moving. Other requests keep their own layers' rules, since a scoped request reaches them as a plain `http.Request`.

**Cold start** runs independent steps concurrently and joins them only where a real dependency exists:

```mermaid
flowchart TD
  A["main()"] --> B["boot splash, preferences, error handlers"]
  B --> C["notifications init"]
  B --> D["createMatrixClient()"]
  D --> E["take the app lease"]
  E --> F["vodozemac init"]
  E --> G["database key, open zuno.db"]
  F --> H["restoreSession()"]
  G --> H
  C --> I["runApp(ZunoApp)"]
  H --> I
  I --> J["_AuthGate runs the launch checks"]
  J --> K["RoomListPage, repainted when the first sync lands"]
```

- `restoreSession()` does not wait for the first sync (`waitForFirstSync: false`). The room list loads from the database and repaints from `onSync` when the sync lands.
- **A failed start** is retried automatically, then `StartupFailurePage` offers Try again or a confirmed Start over that discards the key and the database. The SDK clears the whole store on an unexpected init error, so `ZunoClient` skips that clear during session restore.
- `main()` also serves Android's headless push engines, which build a background client and never call `runApp`. On iOS, a ring or notification-action wake runs the normal `main()` in the app's one engine (below).

### One Matrix client per process (`client_lease.dart`)

**At most one Matrix client is live per process, and the app's always wins.** The matrix SDK writes the Olm account, each Olm session map and each user's device keys as whole values from its own cache, so two live clients on one store silently lose each other's crypto writes.

- The app takes its lease before opening the store and keeps it for the life of the process. A background holder is asked to yield, and after a short grace period the app is granted anyway, so the two can overlap briefly, as the app's and a push client can within one engine; token refreshes stay one at a time across them (`authentication.md`).
- A background client (`createMatrixClient(appClient: false)`) is denied while the app holds the lease. Each denied path falls back on something already in place: a push keeps its instant notice (`notifications.md`), and a decline or notification action hands off to the app's live route (`calls.md`).
- **Background clients never clear the store or mint a database key.** The SDK's own `clear()` on a failed init or refresh would otherwise wipe the shared database from a push engine, so a background clear only drops that client's session in memory, and a push engine stops using a session the server ended.
- Native code arbitrates across engines: `ClientLeases` in `zuno_notifications` on Android, `ClientLeasePlugin` on iOS.
- A new background entry point (engine or isolate) opens its client only through `createMatrixClient(appClient: false)`, or `createPushClient()` for a push engine (`notifications.md`), and handles `ClientLeaseDenied`. It runs inside the device-log floor (Errors) and calls `installAppHttpOverrides()` first, because both are set per isolate, the https-only rule included.

### Navigation

**`_AuthGate` (`lib/app.dart`) is the only routing decision.** It swaps the root between `SignedOutEntry` and `RoomListPage`, and keeps the signed-out screens while a sign-in is in flight. Everything else is `Navigator.push`, and code without a `BuildContext` uses `globalNavigatorKey` and `globalScaffoldMessengerKey`. `_AuthGate` also runs the launch checks, starts and stops notification delivery, owns the sign-out wipe, keeps every app-wide service running (rings, notifications, security alerts, push upkeep; the account-bound ones only while signed in) and answers incoming verification requests, so none of them depends on which screen is up.

**The open chat is read from the navigator**, never set by a screen: it is the topmost chat route while the app is in front, so a page pushed over the chat keeps it open, and every push, pop, replace or trip to the background updates it. Notifications skip that chat, and a send that fails there shows only its retry tile.

**A chat is never open twice.** Every way into a chat (a notification, shortcut or share, Start a chat, a community, the chat list, an accepted invitation, Back from a call) goes through `openChat` next to `RoomPage`, which goes back to the chat when it is already in the stack, closing the pages above it, and pushes it only otherwise.

**Going back to a chat never closes a page that refuses Back** (the ring screen, a block in progress), since closing one ends what it holds; the chat then opens on top instead. The call screen is marked as closable, because closing it only minimizes the call.

**Launch targets hold the splash.** On a logged-in cold start, `_AuthGate` keeps the splash while it runs every launch check concurrently under a time cap: a pending ring, a launch shortcut, a notification tap, a call action and a launch share. The root swaps to `RoomListPage` only afterwards, so a target is already on top and the room list never flashes alone.

**A launch target is taken once.** Android hands a relaunch from Recents the original launch intent again, so `MainActivity` swaps it for a bare `ACTION_MAIN` before the plugins attach, and a share or notification tap never repeats. A share or room open that arrives before anyone listens is held, latest only.

**The call sits above the Navigator.** `CallLayer`, in `MaterialApp.builder`, shows a minimized call and Android picture-in-picture over every route. `showCallScreen` owns the call screen's route: it opens it once, and closes it when the call ends. `_AuthGate`'s outside entries (a notification, shortcut or share) replace the call screen instead of covering it (`calls.md`).

**Every launch reaches the one running activity on Android.** Each intent Zuno builds to open the app (notifications, shortcuts, the ring, inbound share) carries `NEW_TASK | CLEAR_TOP | SINGLE_TOP` from one builder, so a tap reaches the running `MainActivity` even with a picker on top of it. A second `MainActivity` that still starts (from the launcher or a plugin's notification) never runs Dart: it hands a real target to the running one, once, and closes, taking with it any task it started.

**Signing out pops to root from one place.** `_AuthGate` swaps only the root route's content, so a pushed screen (Settings, where Sign out lives) would otherwise stay up. The pop runs from `onLoginStateChanged`, which also covers a remote sign-out, and only on a real logged-in to logged-out transition.

### Look and motion (`lib/core/ui/`)

Colors, type, shape and transitions are set here and nowhere else, and screens read `Theme.of(context)`. The direction is quiet: warm paper surfaces, amber only where it means something, and depth from surface steps rather than shadows.

| File | Holds |
|---|---|
| `zuno_theme.dart` | The light and dark themes: a seeded `ColorScheme` with the key roles pinned, Roboto at weights 400, 500 and 700 only (older Android has no 600 and snaps to bold), and the component themes. Also the black theme the media viewer wears in either mode. |
| `zuno_colors.dart` | The brand colors, the over-media colors and the `ZunoColors` extension for what Material has no slot for, such as the outgoing bubble. Anything drawn over a photo, video, camera or call takes the over-media colors (backdrop, scrim, frosted surfaces and what sits on them), never the theme's, because media is dark in both modes. |
| `zuno_motion.dart` | `ZunoDurations`, the Android slide transition, `ForwardExitPageRoute`, and the media viewer's route and photo flight (`MediaViewerRoute`, `MediaHero`). |
| `zuno_splash.dart` | `ZunoSplash`, matched to the OS launch screen (Decisions). |

Motion:
- **Android** slides every `MaterialPageRoute` through a builder registered in the theme: movement only, no fade, on one `fastOutSlowIn` curve.
- **iOS** keeps the Cupertino transition, and with it the edge swipe back.
- **`ForwardExitPageRoute`** (onboarding) can `popForward`, which exits toward the leading edge like a pager step. Any other pop is the normal reverse.
- **`MediaViewerRoute`** (the media viewer, `chats-messaging.md`) fades in while the photo flies from its thumbnail. It stays opaque except while dragged to close, so the screen below is not repainted with every frame of a playing video.
- Reduced motion drops the slides, the viewer's fade and its flight, and right-to-left mirrors the slides.

Shared pieces:

| Piece | Used for |
|---|---|
| `CardListView`, `CardGroup`, `CircleIcon` | The grouped-card look of Settings, room info and the pages under them. `SliverCardGroup` is the same card built lazily in a scroll view, with an optional tappable heading: the Communities tab and invitations. |
| `TrailingActionRow` | A row's button beside its content, dropping below only when the content would get less room than the button, so large text and long translations never push it off screen. |
| `StepLayout`, `StepHero` | One-question screens, with the actions pinned at the bottom above the keyboard. |
| `TimelinePill` | The pill of the timeline's date labels and room updates. |
| `RowMemo` | Returns the identical widget for an equal record from the same SDK object, so a list row rebuilds only when its value-equal record changes, and never keeps a `Room` the SDK has replaced. |
| `RouteSettled` | `onRouteSettled()` fires once the push slide has finished, for work that would otherwise land mid-slide. |
| `AlertBanner` | Every in-screen warning banner: the security alerts and the delivery failure. An attention or notice tone, at most one action and an optional ✕. |
| `InfoStrip` | A notice strip at the top of a chat or the chat list: a call in progress, your live share, an invitation still awaiting acceptance. At most one action. |
| `MediaPill` | Short labels on a scrim over media and call tiles, such as a video's length, a photo's time and a call's status, in two sizes. |
| `FailureNotice` | A message that something did not load, with Try again when it can be retried; Retry is only for compact controls such as tiles and list rows. |
| `FrostedSurface` | Controls floating over media: a translucent dark fill over a blurred backdrop, so they read on a white photo and on black. |
| `hideSystemBars`, `showSystemBars` | Hiding the status and navigation bars, and bringing them back edge to edge. |
| `TopBannerFrame` | App-wide top banners (the call bar, the offline notice). They stack and slide in and out, and the content keeps its own status-bar inset, moving only by what that inset cannot hide. The slide re-lays out the content each frame, as the keyboard does: the one exception to animating position only. |
| `KeepClearArea`, `showSheet` | Bottom chrome the floating call window keeps clear of: the composer, the home bar, caption bars. Every bottom sheet opens through `showSheet`, which marks the whole sheet and keeps its content above the system navigation bar, since Flutter's sheets run under it even with `useSafeArea`. A card on a sheet takes the next surface up by itself. |

**Text fields are a filled, rounded box ringed in amber while typing, and a field alone under a title that already names it shows a hint instead of a label**, while forms with several fields keep labels, because a hint disappears as you type.

**Every yes/no question is one dialog, and its confirm button is red for a destructive answer** (delete, remove, ban, block, sign out, start over, sending what looks like the recovery code), so a destructive choice looks the same on every screen.

**Performance rules**, binding on every screen. The floor is a mid-range phone from about 2021.

| Rule | Why |
|---|---|
| No blur, shader masks or soft shadows, except `FrostedSurface` and the small shadow under a map marker | They stall mid-range GPUs. Controls over media must read on any photo, so frosted surfaces keep both and share one backdrop read per frame (`BackdropGroup`), and a marker must stand out on any map tile. |
| No `Opacity` around list rows; dim with color instead | `Opacity` renders the row off-screen, then blends it. |
| Animate position, never size or padding | Size and padding changes re-lay-out every frame. |
| Fixed-height rows where the design allows | The list skips measuring while it scrolls. |
| Decode images at display size | An avatar never holds a full-size bitmap. |
| A sync rebuilds only the rows that changed, without animation | Wholesale rebuilds and reorder animations stutter on every sync. |
| A screen hears that a room changed from one owner, which passes only that room's state changes (and the account's direct-chat list), folds a burst into one rebuild, and holds it while a page covers the screen or the app is in the background, then rebuilds once | Synapse attaches an empty summary to every room a sync mentions, loading members fires a state event per member, and a covered screen's rebuilds are never seen. |

**Request rules**:
1. Draw from what the SDK holds in memory; never fetch inside `build`.
2. One fetch per immutable key, deduplicated while in flight.
3. No request until the screen's slide has finished, so a screen the user backed out of costs nothing.
4. No polling from screens; sync is the only live channel.

### Platform split (`lib/core/platform/`)

Every platform difference is a capability. Why the split is shaped this way: `../decisions/platform-flavors.md`.

- `app_platform.dart` is the only file that reads `Platform.isIOS`, so `flutter test` runs as android. The pure `capabilitiesFor(AppPlatform)` returns a const `PlatformCapabilities` whose fields are all required.
- Consumers watch `platformCapabilitiesProvider`, or take a `PlatformCapabilities` parameter that defaults to `ambientCapabilities`, which only tests assign.
- Where iOS reimplements rather than skips, the difference is a seam in `lib/core/calls/platform/`, built by a `*For(capabilities)` factory (`calls.md`).
- A `zuno/*` call both platforms handle is made directly; a call one platform lacks is gated by a flag, and with it off is a no-op that returns a neutral default. A flag never stays `true` on both platforms, since its off branch would run only in tests.

Each flag is one of these kinds:

| Kind | Examples |
|---|---|
| Awaiting an iOS handler | `deviceSafetyChecks` |
| Off on iOS by design (`../decisions/push-and-ring.md`) | `notificationImages`, `notificationAvatars` |
| Android concept, iOS `false` for good | `batteryExemption`, `fullScreenIntent`, `homeScreenShortcuts`, `systemBackButton` |
| Android-only behavior | `atomicDatabaseBatches`, `nativeRefreshLock`, `instantPushNotices`, `conversationNotifications`, `nativeFileShare`, `nativeLogFloor`, `overlayHiding`, `accessibilitySensitivity` |
| iOS-only behavior | `voipRing`, `nseNotifications`, `signOutWipeKeepsProcess`, `nativeSensitiveFileExport`, `recorderNeedsAudioSession`, `tonesNeedAudioSession`, `thirdPartyKeyboardBlocking`, `notificationRetentionCheck` |
| Call seam selector | `callKit` picks the CallKit or the Android half of every call seam but the push ring bridge, which `voipRing` picks |
| Apple limitation | `recorderWritesOgg` (Apple cannot write Ogg), `screenshotBlocking` (no app can block a screenshot) |
| Per-platform value | `mapsApp` (a `geo:` intent on Android, Apple Maps on iOS), `deliveryModes` (a transport exists where it is listed, so APNs and the background service carry no flag of their own; the first is the default) |

The `zuno/*` channels:

| Area | Both platforms | Android | iOS |
|---|---|---|---|
| Calls (`calls.md`) | `zuno/calls`: call presentation, call audio and its routes, ringback; `zuno/ring`: the server ring's key and registration (`notifications.md`) | `zuno/call_style` | |
| Privacy (`settings.md`) | `zuno/privacy`: screen security, the sensitive clipboard and, on iOS, the third-party keyboard policy | | |
| Push and notifications (`notifications.md`) | `zuno/push_wakelock`, `zuno/push_diag` | `zuno/fcm`, `zuno/background_sync`, `zuno/conversations`, `zuno/vibration` | `zuno/apns`, `zuno/nse`, `zuno/notification_actions` |
| Media and uploads | `zuno/image`, `zuno/video`, `zuno/upload_service` | | |
| Live location (`location-sharing.md`) | `zuno/live_location`, with its fix stream `zuno/live_location/fixes` | | |
| Files and sharing (`chats-messaging.md`) | `zuno/files` (saving a file; the recovery code's export is iOS only), `zuno/share` (inbound) | `zuno/share_out` (outbound) | |
| App | `zuno/app_data` (the sign-out wipe), `zuno/client_lease`, `zuno/errors` (the native error journal, `crash-reporting.md`), `zuno/network`, `zuno/shortcuts`, `zuno/wake_lock` | `zuno/device_safety`, `zuno/background_restrictions` (battery exemption, background data, autostart), `zuno/session_refresh` (the token-refresh lock across engines, `authentication.md`) | `zuno/launch` (the wake reason) |

### iOS project

| Path | Holds |
|---|---|
| `ios/Runner/` | The app target and its `zuno/*` plugins |
| `ios/ShareExtension/` | The share extension (`chats-messaging.md`) |
| `ios/NotificationService/` | The notification service extension (`notifications.md`) |
| `ios/Shared/` | Swift compiled into the app and the share extension; the error journal also goes into the notification extension |
| `ios/NotifyShared/` | Swift compiled into the app and the notification extension, such as the read model and the ring decisions |
| `ios/RunnerTests/` | XCTests through `@testable import Runner`, which compiles both shared folders |

- An extension's version must match its app's, so each extension takes Flutter's build name and number through its own xcconfig.
- **App Groups are team-scoped**, because a group registered on a Personal Team may stay stuck there. Code never spells a group name: it reads `ZunoAppGroup` or `ZunoNotifyGroup` from its own Info.plist.

  | Group | Members | Holds |
  |---|---|---|
  | `group.im.zuno.chat.$(DEVELOPMENT_TEAM)` | App, share extension | The share inbox, and the share extension's error journal |
  | `group.im.zuno.chat.notify.$(DEVELOPMENT_TEAM)` | App, notification extension (never the share extension) | The notification read model, the notify Keychain item, and the app's and the notification extension's error journals |

- **Keychain items** are all `AfterFirstUnlockThisDeviceOnly` and never synchronized. They outlive an uninstall, so a reinstall's first launch deletes the notify and VoIP items (`NotifySweep`), never the database key. The sign-out wipe deletes the same two.

  | Service | Access | Holds |
  |---|---|---|
  | flutter_secure_storage's default | App only | The database key |
  | `im.zuno.chat.notify` | Notify group | The read-model keys and the extension's credential |
  | `im.zuno.chat.voip` | App only | The VoIP key |

- **Info.plist** sets `FlutterDeepLinkingEnabled` to `false`, so an opened URL never becomes a route; plugins claim URLs through `addSceneDelegate`. It has no storyboard keys, because `Main.storyboard`'s `FlutterViewController` would create Flutter's implicit engine.
- Each target has a privacy manifest, and a new required-reason API in any target needs its entry.
- **`Package.resolved` pins the Sentry iOS SDK at the exact version sentry_flutter's `Package.swift` names**, and since Dependabot's sentry_flutter bumps never move it and Flutter's build re-resolves silently, the Swift checks fail whenever a build changes a `Package.resolved`.

### One Flutter engine on iOS (`EngineHost.swift`)

**iOS runs one app-owned engine, not Flutter's implicit one.** The implicit engine needs a scene, which a ring or a notification action in the background lacks, and two engines cannot share a `Client`, the lease or WebRTC objects. The full `main()` runs however the engine starts.

| Trigger | What happens |
|---|---|
| A scene connects | The engine starts or is reused, and `SceneDelegate` builds its window around a `FlutterViewController` on it |
| A VoIP ring | The engine starts headless with `--zuno-wake=ring`, after CallKit has the call |
| Reply or Mark as read | The engine starts headless with `--zuno-wake=action` |

- **No engine starts before first unlock**, because the database key and the app's files are unreadable until then. A ring stays native until then (`calls.md`).
- **The engine's launch deletes the loose files earlier processes left at the top of the temporary folder, and abandoned file exports**, because plugins drop plaintext copies there and iOS empties it only when it needs space.
- **Plugins register once, in `EngineHost.registerPlugins`.** A new plugin goes there, and its Dart wrapper is a no-op behind a capability flag.
- **Native events are pulled, not pushed.** A native-to-Dart call made before Dart's handler exists is dropped, so native code queues events and Dart takes them.

### Storage

**One SQLCipher database, `zuno.db`**, in Application Support, holds everything the SDK tracks: the access token, the Olm account, Megolm sessions and cached room and event state. There is no app-level database beside it. Push engines and notification actions open the same file from their own engines, one client at a time.
- It always opens with its key, and a plaintext `zuno.db` fails to open rather than being read unencrypted.
- On iOS the app's database also exports inbound Megolm sessions to the notification read model (`notifications.md`).
- Files still being sent are never written beside it: both app database classes hold them in memory as the SDK's file store until they are sent (`chats-messaging.md`).

**Only the app mints a database key.** A `zuno.db` whose key is gone can never open, so `obtainDatabaseCipher` deletes it before generating a key, and the device starts signed out instead of failing at launch. That happens when the key store loses the key while the file survives, such as a Keychain item stranded by a Team ID change (Gotchas); backups cannot cause it, since they carry neither. An unreadable key (a locked Keychain) throws instead, so a background client can never replace the app's store.

**Nothing discards the key on a read error** (`secret_store.dart`). flutter_secure_storage's Android default deletes every secret after one Keystore read error, which would lose the key and with it the database. Only Start over discards.

**SQLCipher's derived key is cached** in secure storage, tagged with the file's salt, because the passphrase is already a random key and SQLCipher's key stretching on every cold process buys nothing.

**The app's client compacts `zuno.db` each time it opens it**, because SQLite never hands freed pages back to the disk on its own. The file runs in incremental auto-vacuum, and each open frees a bounded number of free pages, so a large backlog drains over several launches instead of stalling one.
- A store not yet incremental is switched at open, with one full `VACUUM`, only while it is small; a large one waits for the next cache clear.
- Every cache clear is followed by a full rewrite, owned by the database layer (a mixin on both app database classes overriding `clearCache`), so Clear cache and the SDK's own clears inside migrations both give the space back.
- It runs before the key cache reads the file, so that read never meets a file mid-rewrite.
- Background clients never compact at open, since a push wake has no time for a rewrite; an SDK migration that clears the cache still rewrites the file in whichever client runs it, a background one included.

**On Android, every SDK write transaction is one native batch** (`AtomicBatchDatabase`). sqflite_sqlcipher shares one native connection per path across every engine in the process, and a Dart-side transaction spans several channel round trips. An engine that dies inside one would leave the shared connection mid-transaction, and every later write in the process would be silently discarded. The wrapper therefore replays each commit as `BEGIN IMMEDIATE … COMMIT` in one native call. For the same reason, an open that meets another engine's abandoned transaction rolls it back rather than failing (`shared_database_open.dart`). iOS opens a connection per engine and stays unwrapped.

**App data stays out of device backups.** Android sets `allowBackup="false"`, and iOS excludes Application Support, Documents and the App Group folders. `Library/Preferences` still backs up, so a restore brings back the signed-in marker without a database, and the sign-out wipe clears it on first launch.

### Sign-out wipe (`sign_out_wipe.dart`)

**Every sign-out ends in a full app-data wipe**, so sign-out paths clean nothing local themselves. `_AuthGate` hands each login state to `SignOutWipe`:

```mermaid
flowchart TD
  A["login state"] --> B{"signed in?"}
  B -- yes --> C["set the signed-in marker"]
  B -- no --> D{"marker set?"}
  D -- no --> E["nothing to do"]
  D -- yes --> F["stop push delivery"]
  F --> G["Android: clear app data, the process dies"]
  F --> H["iOS: forget account state in memory, VACUUM"]
  H --> I["native: sign the push session out, remove notifications, empty everything but the open database"]
  I --> J{"every step done?"}
  J -- yes --> K["clear the marker"]
  J -- no --> L["keep the marker, retry at next launch"]
```

- **The splash covers the wipe**, so no sign-in can start on a device that is still being wiped.
- The marker separates a sign-out from a device that never signed in, and it catches a remote sign-out at the next launch. A wipe that fails keeps the marker, so the next sign-out or launch retries.
- **Android** drops files, preferences, keys, notifications, channels, shortcuts and permissions, so the next launch is a fresh install.
- **iOS keeps the process, so it keeps the open database** (`signOutWipeKeepsProcess`). An iOS app cannot quit itself, and deleting the live SQLCipher file or its key would strand a same-session sign-in. The SDK has already emptied the database, so Dart `VACUUM`s it, the native wipe empties everything else the app owns, and Dart reloads `SharedPreferences`.
- **On iOS, Dart first forgets the decrypted media and the session export records it holds in memory and waits for the notification posts in flight**, because the process outlives the account: downloads still in flight are dropped when they land, and no post lands after the wipe.
- **The native wipe signs the push session out before it deletes files**: the read model is marked signed out, then it, the notify and VoIP Keychain items and every delivered and pending notification go (`notifications.md`), so nothing reads or recreates the read model while it goes and a signed-out account leaves no notification.
- **Every step runs even when one fails**, and a failed `VACUUM`, file or Keychain delete keeps the marker, so the next launch retries the whole wipe.
- **A same-session sign-in must start clean**, so a provider that keeps session state in memory watches `isLoggedInProvider`.

### Connectivity and background sync

`connectionStatusProvider` gives `online`, `noInternet` or `unreachable` from the pure `ConnectionMonitor`, which is fed by two signals. `isOfflineProvider` is anything but `online`.

| Signal | Source | Drives |
|---|---|---|
| Device network | `zuno/network`: Android's default-network callback, iOS `NWPathMonitor` | `noInternet`, once the network has stayed gone briefly |
| Homeserver | Sync failures, confirmed by probing `/_matrix/client/versions` | `unreachable` |

```mermaid
stateDiagram-v2
  [*] --> online
  online --> unreachable: sync failure, then a failed probe
  online --> noInternet: network gone
  unreachable --> noInternet: network gone
  unreachable --> online: probe answers, or a sync finishes
  noInternet --> online: network back and the probe answers
  noInternet --> unreachable: network back, probe fails
```

- A sync connection failure is never trusted alone, only probed, because a cancelled request and network handoffs throw stray errors. A finished sync clears to `online`.
- **The banner** sits above the `Navigator`, so it shows over every screen and dialog, and it stays exactly as long as the problem.
- Core Matrix traffic stays ungated offline, since the SDK queues and retries it. Only doomed extras are gated: history requests and starting a call. Sign-out is refused offline too (`authentication.md`).

**`SyncCoordinator` is the only owner of the app client's `/sync`.** It runs the loop itself, one `oneShotSync` per round, from the reasons it holds and the device network; the SDK's own loop never runs.

| Reasons held | Device network | Sync |
|---|---|---|
| The app in front, a call or a ring | any | short long-poll |
| Only a live share or background-service delivery | up | long long-poll |
| Only a live share or background-service delivery | down | off |
| None | any | off |

- A call learns of the other side leaving, and a ring of an answer elsewhere, only through sync, so a ring or a call that starts in the background turns sync on, on both platforms.
- A live share needs sync for watches and membership changes (`location-sharing.md`), and background-service delivery for every notification (`notifications.md`).
- Background-only sync uses a longer long-poll, because an idle long-poll costs a radio wake-up per round and returns as soon as anything arrives. A long-poll cut after a long wait means something between the device and the server cuts long requests, so the session falls back to the short length.
- Turning sync off never cancels anything: the request in flight finishes and is processed.
- Only a sync the server answered counts as fresh for a push catch-up: a local one (the app's accepted edits, the SDK's own mends) carries no next batch, and counting it would skip the catch-up.
- Every sync asks for the room state at the end of its timeline (`state_after`, Matrix v1.16, Synapse 1.164 or later) and hands it to the SDK as the room's `state`, because the state at the start of the timeline lets two events sent at once roll room state back, which kept a hung-up caller's call listed until its membership expired. Older servers ignore the request and keep the old behaviour.
- Coming back to the front, or the network coming back, cancels a request still waiting for its response and sends a fresh one, because a request sent before the app froze or the network dropped can hang until it times out.
- A cancel closes the connection (an abortable `/sync` request in the HTTP chain); `abortSync()` only orphans the request until the server answers.
- Background-only sync backs off after repeated failures, until a new reason, the network or the front ends the wait. In front, in a call or during a ring, it keeps the SDK's quick retry.
- A cache clear, which a block or an unblock also runs, waits for sync to go idle and then sends one initial sync. Sign-out cancels the request in flight.
- There is no pull-to-refresh: a running long-poll already returns as soon as the server has anything new.
- Attachment sends survive backgrounding: an in-flight send holds a foreground service or background task (`chats-messaging.md`).

### Localization (`lib/l10n/`, `lib/core/l10n/`, `tool/l10n/`, `tool/zuno_lints/`)

Every user-facing string, Dart and native, lives in `lib/l10n/app_en.arb` (`gen-l10n`), the template every other language translates. Supported: English, Greek (formal register), French, German, Spanish, Italian, Polish, Albanian, Danish, Swedish, Dutch, Norwegian (Bokmål), and Portuguese for Brazil (the base file) and Portugal.

- **Adding a left-to-right language** is a complete `app_xx.arb` and `dart run tool/l10n/generate_native.dart`. Right-to-left needs a layout pass first, since layouts are left-to-right.
- **A language spoken in several regions** is a complete base `app_xx.arb` that names its region (`"@@x-region"`), plus a complete `app_xx_YY.arb` per other region. The generator fails without the region, because the base's native tag needs it (`pt-BR`, never a bare `pt` beside `pt-PT`).
- **The base is the region CLDR means by the bare language** (`pt` is Brazil), because Dart and iOS take plural rules from the file's tag: European Portuguese under `pt` would put 0 in the singular.
- **Every language must be complete**: a test fails when a translation misses a key or placeholder of the English template, so a new string ships with every language.
- **A plural `count` that only picks the form has no `format`**, or gen-l10n emits an unused `countString` and root analyze fails.
- **Layouts are checked per language**: the layout-matrix widget tests also run each translated language on the smallest phone with larger text, to catch longer text overflowing.
- **The platform owns the language and Zuno stores nothing.** Settings → Account → Language is the only picker, and each language file names itself (`languageNativeName`), so adding a language needs no code change.
- **The platform also picks which language file Zuno uses.** The generator puts a marker naming each file into its native resources, and Dart reads the one the platform resolved over `zuno/locale` at every engine start and locale change. Dart screens and native text therefore always agree, parent regions included (a phone in pt-AO gets pt-PT). If the read fails, Flutter's own resolution is used and the failure is reported.

| Platform | Behavior |
|---|---|
| Android 13+ | An in-app list, built from Android's own list of the app's languages, sets the system per-app language through `zuno/locale`, the same setting as Android Settings, and the app switches live. A tag Android stores that no row has (`el-GR`) ticks the row of the language it resolves to. |
| Android 8-12 | No per-app language exists: the row is hidden and Zuno follows the device. |
| iOS | No API sets an app's language, so the row opens Zuno's iOS Settings page. |

- **iOS shows "Language" there only with 2+ preferred languages**, so with one the row first shows a two-step guide sheet.
- **A language change re-registers Android notification channel names** (Dart and Kotlin) so they follow at once; IDs never change, so channel settings survive. The Language row re-reads the language on every locale change, since system settings can change it too.
- English is the fallback, pinned first by `preferred-supported-locales`.
- **Reading strings**:

| Code | How it gets strings |
|---|---|
| Widgets | From context |
| Non-widget text builders | Take the strings as a parameter; the caller picks the language |
| Headless paths (push engine, notifications, channel names) | Use the language the platform picked at engine start |

- **Stays English**: Matrix event bodies and fallbacks (other clients display them), logs, Sentry and the brand name. The shared push diagnostics report is always English, because support reads it; the screen is localized.
- **Dates and times format in one place.** They follow the phone's region when its language matches the app language, and the phone's 12/24-hour setting wins.
- **Native strings** are ARB keys tagged `x-native` (the Android modules `app`, `zuno_notifications` and/or `ios`) or `x-ios-infoplist`. The generator writes:

| Platform | Output |
|---|---|
| Android | `values*/strings_l10n.xml` per module, `locales_config.xml` |
| iOS | `Localizable.xcstrings`, `InfoPlist.xcstrings`, a typed Swift accessor, the Info.plist usage values and `CFBundleLocalizations` |

- **Untranslated native keys fall back to English** (Android `values/`, the iOS English bundle).
- **Generated native files are never hand-edited**: the generator overwrites them and a test fails when they are stale.
- **The Swift accessor is generated already in swift-format's layout**, and a key whose accessor would pass 100 columns is refused, since the formatter would otherwise rewrap the file out of sync with the generator.
- **`flutter analyze` cannot show analyzer-plugin diagnostics**, so CI and the commit routine run root `dart analyze --fatal-infos`, which enforces the zuno_lints rules: `hardcoded_user_text` and the fake-time rules under Testing.
- **Kotlin and Swift decision code returns kinds** and only presentation reads strings, so JVM tests stay resource-free.
- **Android notification channel names are re-registered at each start**, so they follow the language.

### Errors

- `main()` runs in `runZonedGuarded`, and the global handlers chain onto `FlutterError.onError` and `PlatformDispatcher.onError`. Unhandled errors go to crash reporting (`crash-reporting.md`) and, in debug builds only, to an error SnackBar.
- **Release builds write nothing below warning to the device log**, because bug reports and debugging tools can read it, and the SDK and plugins log IDs and content. Every Dart entry point and every background isolate (the app's and the SDK's, all started through `runInBackground`) run in a zone that drops `print`, and on Android the process also raises the native log floor for every library in it.
- A caught failure goes to `reportCaught` (`core/errors/caught_errors.dart`) with its stack, and an expected outcome narrows its catch instead; `crash-reporting.md` has what is sent.
- A caught error the user sees gets a plain sentence, never the exception's text. The one deliberate exception is the push diagnostics page, which shows the last pusher error as is (`notifications.md`).
- `isConnectionError` is the one test for a network failure, native ones from the error journal included.
- **A failed action's notice says only what failed, and one formatter adds the ending**: "Check your connection and try again." for a network failure, "Try again." for anything else, so every failure reads alike and no translation repeats the retry wording.

### Update notice (`lib/core/updates/`)

**Zuno asks the place it was installed from whether a newer version is out, never the release schedule**, because each channel gets a release at a different time (Play and the App Store after review, the website at once), and a popup sent on "a release happened" would point to a store that doesn't have it yet.

| Installed from | Asks | "Update" opens |
|---|---|---|
| Google Play | the Play Store app, through Google's app-update library on `zuno/app_update` | Zuno's Play listing |
| App Store | Apple's lookup by bundle ID, skipped when the new version needs a newer iOS | the listing from that answer |
| Anything else on Android (website, adb, other stores) | the website's `android/latest.json` (`releases.md`) | the download page |
| iOS outside the App Store (TestFlight, Xcode, simulator) | nothing | — |

- **Which sources each platform offers is a platform capability**, so "anything else" means the website on Android and nothing on iOS without a platform check.
- **Every other Android installer counts as the website**, since the website APK shares Play's signing key and updates any install in place, and listing every browser and file manager isn't possible.
- **Release builds only**: it checks at start and on return to the app, at most every six hours per process, a figure the privacy policy states, so changing it changes the policy.
- **One popup per version**: either answer records that version across restarts, and only a higher one asks again.
- **The popup waits for a calm moment**: the chat list on top, no call, onboarding settled and no other chat-list prompt open (it queues with the recovery prompt); a result found elsewhere shows as soon as those hold.
- **Every failure is silent** and retried at the next check, never reported as an error.
- **Apple's lookup sends no country**, so it answers for the US store, which matches everywhere because iOS releases go live in every storefront at once.
- **Play's "Update" opens the listing, not Play's in-app download**, which would stack Play's own sheet and a restart prompt on top of ours.
- **Own checker, not an update package**: all-in-one packages scrape Play's web page, blind to which version this device can get, and know no website source; `in_app_update` re-registered its activity callbacks on every check and replied twice without an activity, so the Play check is a few lines of own Kotlin.

## Decisions

- **Single `Client`, no repository layer**: one source of truth, and no app-level model drifting from the SDK's own.
- **Minimum OS Android 8.0 (API 26), iOS 18.0.** The floors remove older-OS fallbacks and drop OS versions without security patches; neither buys speed. They are pinned in several places (every `packages/*` plugin, every Xcode target, the Podfile), so raise them together.
- **A failed start asks before deleting anything.** A full disk or a flaky Keystore must not cost someone their encryption keys, and a client that cannot start gets a screen instead of an endless splash.
- **Cold start never waits on the network, or on independent steps run in sequence.** Sequential setup was a measured cost with no correctness benefit.
- **Device network and homeserver are separate signals.** The sync stream alone cannot tell "your internet is down" from "the server is down", and the banner must not blame the wrong one.
- **`/sync` pauses in the background**: a long-poll with no screen wastes battery when push carries the wake-up.
- **The app runs the sync loop, not the SDK**: the SDK's loop multiplies after an abort during a request, and its long-poll length is fixed.
- **One app-owned iOS engine, not Flutter's `LaunchEngine` or a second headless engine.** `LaunchEngine` starts an engine at every launch and crashes when mixed with implicit-engine registration, and a separate ring engine would strand an answered call's WebRTC objects where the UI cannot reach them.
- **The boot splash matches the OS launch screen pixel for pixel.** A cold start paints the mark twice, from two independent layers, and any mismatch reads as two loading screens. Holding launch targets behind it costs a plain cold start about a second, the price of no room-list flash under a ring.
- **gzip only**: zstd saved little on real sync payloads, where IDs, keys and ciphertext do not compress, and it cost a dependency.
- **Native strings are generated from the one ARB, not kept in each platform's own files.** A word shared by Dart and native is translated once, and a translator reads one file per language.
- **The platform, not Dart, decides which language file is used.** A Dart copy of that choice drifts from native text on parent regions and on each OS version's locale data; one owner keeps them identical.
- **Compaction is the app's own, not the SDK's `SQfLiteEncryptionHelper.applyPragmaKey(ensureIncrementalAutoVacuum:)`**, because that helper also applies the key, and Zuno keys `zuno.db` through sqflite_sqlcipher's own open.
- **Atomic batches, not a forked plugin.** A batch failing after `BEGIN` can still roll back another engine's write in that window, but only on a full disk, an I/O error or corruption. Owning a fork of the crypto database plugin was judged the bigger risk.
- **Tests use the real disk through synchronous calls, not `package:file`'s in-memory file system**, because the in-memory one throws a plain `FileSystemException` where `dart:io` throws `PathNotFoundException` (dart-lang/tools#668), and the app relies on that difference.

## Gotchas

**Theme and layout**
- **Two ambers.** Brand amber is too faint as text, so `primary` is a darker amber for text, icons and lines, and `primaryContainer` is brand amber as a fill. A soft tint uses `secondaryContainer`, because a tonal button on `primaryContainer` disappears.
- **A theme edit restyles screens its diff never touches**, through call sites that override only part of a themed component (a local `InputDecoration.border` loses to the themed state borders), so sweep them.
- **The field ring is an outline border that reports itself as not an outline**, because Flutter's outline puts the floating label on the top edge and cuts a gap there for every labelled field.
- **Only a field with an icon centres its text**, because Flutter top-aligns filled fields, leaving an icon field's hint high, and centring a field without an icon counts Flutter's own minimum-height centring twice.
- **Flutter drops a hint from screen readers once the field has text**, so `ZunoTextField` and `SecretTextField` give a field with only a hint that hint as its spoken name while it has text.
- **A `ListView` with explicit `padding` stops handling the system insets**, so its last row sits under the navigation bar; `CardListView` handles them, and any other nested scrollable takes `padding: EdgeInsets.zero`.
- **The push curve must start gently**, because a push spends its first frames building the new screen and whatever the curve covers then is never seen (`zuno_motion_test.dart` pins it).
- **Bringing the system bars back names both bars before going edge to edge**, because the engine ignores edge-to-edge below Android 10 and the bars would stay hidden.

**Client, SDK and Riverpod**
- **`vod.init()` throws on a second call in the same isolate**, so always use `ensureVodozemacInitialized()`.
- **The SDK's `BoxCollection.transaction` has no `try/finally`**, so after a throwing action, later direct writes land in a batch nobody commits while the cache already shows them.
- **`Client.importantStateEvents` must list every state type a feature needs live**, or the SDK silently drops its live updates in rooms that are not fully loaded (`m.call.member` and `im.zuno.live_location` are there for this, set by `ZunoClient`).
- **The SDK's room and event setters are internal (matrix 18)**, so the app changes room state only through a sync update the SDK handles, which stores it and reaches every sync listener as a local sync.
- **Matrix IDs are typed (`UserId`, `RoomId`, `EventId`, `DeviceId`, `RoomAlias`)**, so the app carries the typed ID wherever an ID reaches the SDK and converts a plain string only where it enters: payloads, platform channels, stored data and what the SDK still leaves untyped (state keys, the device-key maps, generated models such as `Device`). Input from outside is checked with `tryParse`.
- **A typed ID's `localpart` is never null, even for an invalid ID**, unlike the older `String.localpart`, so a missing or invalid ID is checked with `isValid`.
- **The SDK's in-memory log buffer grows without bound** and could hold anything the SDK logs, so the client keeps no history of it.
- **The SDK's own sync loop must stay off for the app client**, because only the coordinator drives its `/sync`: `ZunoClient` refuses `backgroundSync = true`, and the SDK's `clear()` turns it back on behind the setter, so the coordinator turns it off at every login change.
- **`oneShotSync` joins the request in flight instead of starting one**, so a push catch-up or an SDK flow never adds a request. Nothing but the coordinator drives the app client's sync, and a test enforces it.
- **`softLoggedOut` is a token refresh in flight, not a sign-out**: only `loggedOut` reads as signed out.
- **dart:io hands a custom `connectionFactory` the raw URI a WebSocket builds, whose port is 0 for a `wss://` URL without one**, so the app's https-only factory maps port 0 to 443.
- **Cronet's `ByteBuffer` must be flipped and cleared through `java.nio.Buffer`**, because called on `ByteBuffer` they bind to overloads that don't exist before Android 14 and throw `NoSuchMethodError`.
- **A Cronet upload with a known length never marks its last chunk final**: Cronet throws without answering the read, and the request then hangs forever.
- **Uploads always carry `Content-Length`, never chunked**, because Synapse answers 400 without it, and a body with no `Content-Type` gets `application/octet-stream`, since Cronet throws without one and URLSession would add form-urlencoded.
- **iOS sends bodies with `dataTask` and `httpBodyStream`, never `uploadTask`**, which adds draft `Upload-*` headers.
- **Either stack may ask for a body again on its own retry**: an in-memory body restarts from byte 0 (its progress may restart), a streamed one fails as "connection lost".
- **An unread or paused body holds the HTTP/2 or HTTP/3 flow-control window and stalls every request on that connection, `/sync` included**, and on iOS suspending one task stalls its whole QUIC connection, so suspend is only a last-resort valve.
- **A network-bound Cronet engine or request goes direct, ignoring the proxy**, so nothing binds to a network.
- **OkHttp keeps the `ProxySelector` it was built with while Android swaps the default on a PAC change**, so the WebSocket's selector asks `getDefault()` on every connect.
- **The Cronet engine is built on a background thread when the plugin attaches**, overlapping Dart's startup in a push wake; never on main, never shut down.
- **QUIC migration is on as in Chrome**, so a session whose writes fail on a broken Wi-Fi may use mobile data for up to 128 s while Wi-Fi is still the default; behind Cloudflare (`disable_active_migration`) there is none, so a network switch fails in-flight HTTP/3 as "connection lost" and it is retried.
- **`.ephemeral` alone isn't enough on iOS**: it still caches in memory and stores and resends cookies, so cache, cookies and credentials are nil, while `.default` and `URLSession.shared` write `Cache.db` and an Alt-Svc store naming the homeserver.
- **`contentLength` is null whenever `Content-Encoding` is present**, since both stacks decompress but keep the compressed length.
- **A bundled-Cronet security fix reaches users only through a Zuno release**, arriving as Dependabot's weekly Gradle PR on `packages/*/android`.
- **Riverpod 3 retries a failed provider on its own**, so a `FutureProvider` whose error must reach the UI passes `retry: (_, _) => null`.
- **`_AuthGate`'s `ref.listenManual` subscriptions must not become `build()`-driven**, because `_AuthGate` sits under every route and Flutter defers rebuilding an element under a covered route.
- **A SnackBar or provider change made from `FlutterError.onError` or `dispose()` defers with `scheduleMicrotask`**, since both can run while the build pipeline finalizes, and `addPostFrameCallback` fires only if another frame comes.
- **The `sqlite3` package (pulled in by the SDK) is not bundled.** Nothing imports it, so `pubspec.yaml` points its build hook at the system library (`hooks: user_defines: sqlite3: source: system`) to drop an unused SQLite from both apps, and Android has no system copy an app can load. The day anything imports `package:sqlite3`, remove that user define first: `sqlite3_unbundled_test.dart` fails until then. Never open `zuno.db` through it either, since two SQLite copies on one file in one process break each other's locks.

**Storage and iOS**
- **Never give flutter_secure_storage a `groupId` or change its `accessibility` without migrating first**: the database key then reads as absent, and `obtainDatabaseCipher` deletes `zuno.db`.
- **Never give `zuno.db` a plaintext header**, because the key cache and the shared open read the salt from its first bytes. Those reads also drop the process's POSIX locks on the file, one more reason the database never moves to an App Group (`../decisions/push-and-ring.md`).
- **SQLCipher 5 cannot open a 4.x database with its defaults**, so a bump needs compatibility settings or a migration.
- **The SDK keeps every encrypted to-device payload for replay and queues failed sends**, so the app's database keeps ephemeral payloads (call keys, live location positions and watches) out of both, or keys and coordinates would reach the disk and stale ones would replay later.
- **App Group files are written through a temp file and a rename, never in the purged `Library/Caches`**, because a file lock held at suspension gets the process killed (`0xdead10cc`). The write takes the temp file's protection class, so set it on the temp file.
- **File work at iOS launch waits for protected data** (`ProtectedDataGate`), because a launch before first unlock, such as a VoIP ring, can neither read nor change the app's files.
- **Darwin notifications between the app and its extensions are system-wide**, so they only ever mean "go re-read" and never carry data or authority.
- **Changing the Team ID strands the App Group containers and the Keychain items**, because their identifiers carry it.
- **Never call the AppDelegate's `registrar(forPlugin:)`, `hasPlugin` or `valuePublishedByPlugin`**, including a plugin README's `GeneratedPluginRegistrant.register(with: self)`: they silently start Flutter's `LaunchEngine`, a second engine with a second Matrix client.
- **A headless engine's display links do not tick in the background**, so a ring or action wake must not wait on frames.
- **Edit `project.pbxproj` only with CocoaPods' bundled xcodeproj gem** (`tool/xcode/add_sources.rb`, `remove_sources.rb`), because Xcode 27 saves it at an `objectVersion` CocoaPods cannot read; `add_sources.rb` puts `.caf` and `.xcstrings` files in the resources build phase. Keep "Embed Foundation Extensions" above "Run Script" in Runner, or Thin Binary forms a build cycle.
- **Every target compiles in Swift 6 mode**, so a channel handler copies the `@MainActor` shape of those in `ios/Runner/`, and one run off the main thread crashes instead of racing.
- **A missing usage-description key crashes on first use**, and permission_handler compiles out any permission whose key it cannot find, so builds from Xcode.app need `PERMISSION_HANDLER_INFO_PLIST` in launchd's environment, which a reboot clears.

**Android activity**
- **An intent that opens the app without `CLEAR_TOP` starts a second `MainActivity` and engine** whenever another activity sits on Zuno's task, so every one comes from the shared launch-intent builder.
- **`MainActivity` keeps the app's task affinity and `ShareActivity` has an empty one**, because Recents merges Zuno's tasks into one card only by affinity or an identical intent, and a share trampoline with the app's affinity could start Zuno inside a task hidden from Recents.

**Capability flags and assets**
- **`canUseFullScreenIntent()` answers `true` wherever `fullScreenIntent` is off**, which onboarding relies on to skip the Android page, so an iOS row must not read it.
- **Flipping a flag re-shows the UI it gates**, so its copy must hold on iOS first.
- **The adaptive-icon safe zone is a circle**, so a square mark is sized to the safe-zone diameter / √2.
- **`values-night` outranks `values-v31`**, so a dark Android 12+ splash override goes in `values-night-v31/`.
- **Notification small icons are alpha masks**, so they need a dedicated single-color drawable.
- **The iOS app icon** is one opaque 1024 px image per appearance, since App Store validation rejects transparency.

## Testing

- **Tests run in fake time, so nothing they wait on may run on the real clock or the real event loop.** App code reads time through `clock`, the disk through `fileSystem` and isolates through `runInBackground`, and zuno_lints enforces all three plus a ban on real-time waits in tests, because guessing how long real work takes failed under full-suite load.
- **Spans use `startStopwatch()`**, a monotonic stopwatch in the app and the test clock's under fake time, because `clock.stopwatch()` reads the wall clock and a device time correction would move it.
- **The test config swaps in an instant file system and an inline isolate runner**: the real disk through synchronous calls, and work run in place after the same can-it-reach-an-isolate check `Isolate.run` makes.
- **Test HTTP goes through `FakeHttpClient`**, because `MockClient` serves bodies whose cancel returns a root-zone future, so SDK responses never finished in fake time.
- **An error from a request body's source never arrives in fake time**, because after an error the stream iterator behind the upload reader answers with a root-zone future, so such tests run on the real event loop.
- **Anything left unanswered completes outside fake time**: a test answers every platform channel its path calls, and app code awaits a subscription cancel only when the next step needs it, since a broadcast cancel returns the same root-zone future.
- **Work that is real by nature is waited on by condition**: engine image decoding, flutter_map's tile cache and plugin stream cancels. `test/helpers/pump_until.dart` is the one test file allowed real time, including the device clock for values a library compares with its own (just_audio's playback position).
- **Singleton state resets per test in the test config**, never by moving a test clock past it.
- `buildTestClient` never syncs, so a test that reaches `firstSyncProvider` overrides it.
- **Tests put room state in through a sync (`syncRoom`), as the server does**, since the SDK's setters are internal; `buildTestRoom` is a loaded room, and a test of a stored, not yet loaded room asks for `partial: true`, because only then does the SDK read members from the database.
- **The real-library tests load the vodozemac release library**, fetched and checksum-checked by `tool/ci/vodozemac_library.dart` (CI runs it; locally once per vodozemac version), because `flutter_vodozemac` no longer keeps a built library in its package.
- A logged-in `ZunoApp` test mocks `zuno/shortcuts` and `zuno/share`, or the launch checks never finish (`test/app_auth_gate_test.dart`).
- A test that posts a notification under iOS capabilities fakes `zuno/calls`, because the notification service's first setup resets CallKit over it, and the real engine's reply lands on wall-clock time and races a fixed `pumpEventQueue` wait.
- A new layout passes `expectSurvivesLayoutMatrix` (`test/helpers/layout_matrix.dart`), and a does-it-fit assertion loads the real font with `loadRealRoboto`, since the test font is about twice as wide.
