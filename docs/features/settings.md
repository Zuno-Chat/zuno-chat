# Settings

Settings is the app's one place for account and app preferences, opened from
a plain settings icon in the room list app bar. This doc owns the shell, its
categories and the settings no other feature owns. A feature's own settings
are documented with that feature.

| Category | Holds | Behavior documented in |
|---|---|---|
| Account (the profile card) | Picture, display name, username, language, change password, or Manage account on a server with its own account page; Sign out and Delete account last | here; language in `app-foundation.md`, password, account page, sign-out and deletion in `authentication.md` |
| Notifications | Enable, notify-for, sounds, content, Delivery (Android), Diagnostics hub | `notifications.md` |
| Chats & calls | Theme, typing indicator, Matrix experience, prevent accidental calls | here; accidental calls in `calls.md`, what Matrix experience shows in `rooms-membership.md` |
| Data & storage | Reduce media size, less data for calls, clear cache, clear media cache | here; `chats-messaging.md`, `calls.md` |
| Security | Status, recovery, devices, blocked people, on-device protections, Advanced | `security-verification.md`; blocked people in `rooms-membership.md`; on-device protections here |
| About | Versions, donate (Android), privacy policy, terms, source, licenses, crash and error reports, hidden messages | here; `crash-reporting.md`, `chats-messaging.md` |

The root opens with the profile card, which leads to Account. Below the
categories sits Send feedback (`crash-reporting.md`).

## Architecture

- **Pages** live in `lib/features/settings/presentation/`, one per category,
  each a `CardListView` of `CardGroup`s (`app-foundation.md`).
- **The profile card** (`own_profile.dart`) reads your name and picture from
  your own member state in memory, so it costs no request.
- **Device preferences** are Riverpod notifiers over `shared_preferences`
  (`app_preferences_provider.dart`), per device and never synced. A setting
  that should follow the account to every device goes in Matrix account data
  under an `im.zuno.*` key instead.
- **Links** go through `zuno_links.dart`. Google Play requires the privacy
  policy to be reachable inside the app.

## Decisions

- **Categories follow what people look for, not where the code lives.**
  Everything that costs bytes is in Data & storage, theme sits under Chats &
  calls, and a page that would hold only one or two rows is merged into
  another.
- **Sign out and Delete account sit at the end of Account, on every server**,
  with the account they act on, never in an app-bar menu, which would put the
  most destructive action one tap from every screen; an OAuth server keeps
  both, since its page's sign-out ends only the browser session and the
  stores require deletion to start in the app.
- **The sign-out dialog depends on recovery.** Without a recovery code,
  signing out loses every room key held only on this device, so the dialog
  says so and offers Set up recovery. The sign-out sequence itself is in
  `authentication.md`.
- **Avatars shrink before upload** (`prepareAvatarPhoto`, shared with room
  avatars): GPS EXIF is dropped and the image is scaled to avatar size. Any
  new avatar upload path must go through it too.
- **Matrix experience is the one place the app names Matrix**, for people
  who already know it. It is a device
  preference every screen reads from the app root, so turning it on redraws
  what is already open.
- **Privacy and data-saving settings start on**: prevent accidental calls,
  reduce media size, use less data for calls, incognito keyboard, and
  prevent screenshots. A default applies only while nothing is stored, so a
  choice someone made survives an update that changes the default.
- **Two cache actions, never merged**, because they cost different things.
  Clear cache drops stored messages and room state, gives the freed space
  back (`app-foundation.md`) and forces a full resync.
  Clear media cache drops the attachment, map tile and image caches, with no
  server call.
- **Donation is one static About row** that opens the site in the browser.
  It is never a prompt, badge or popup, and there is
  no in-app payment.
- **iOS has no Donate row**, because the App Store forbids linking out to
  pay the developer. The rule is one capability for the whole platform, not
  per storefront, so the iOS app is the same in every region.
- **Unbuilt settings ship as `ComingSoonTile` rows in their final place**,
  so future scope stays visible and every placeholder looks the same.
- **Enum settings follow `NotificationDeliveryMode`.** A stored value that is
  unknown, or that this platform does not offer, reads as the platform
  default without touching storage.

## Platform differences

Rows that exist on one platform only are gated on
`platformCapabilitiesProvider` (`app-foundation.md`), and a card with no
applicable rows disappears. The on-device protections this doc owns sit on
the "On this device" card in Security, and onboarding's privacy page shows
the same rows (`onboarding.md`). Confirmed people only belongs there too but
is not offered for now (`security-verification.md`).

| Row | Android | iOS |
|---|---|---|
| Incognito keyboard | Turns off the keyboard's personalized learning in every field, which `ZunoTextField` reads from the app root; secret fields never allow it | iOS cannot ask a keyboard not to learn, so it blocks third-party keyboards instead and only Apple's keyboard works in Zuno |
| Prevent screenshots | `FLAG_SECURE`: blocks screenshots and recording, blanks Zuno in Recents | Shown as Hide screen content |

On iOS, Dart tells native code the Incognito keyboard choice at startup and
on every change, and native code blocks third-party keyboards until told
otherwise, so a keyboard shown before Dart starts is still Apple's.

No iOS app can block a screenshot. Hide screen content instead covers Zuno
with the launch screen while the app is inactive and while the scene's
capture state says it is recorded, mirrored or shared (picture-in-picture
in `calls.md`).

A screen showing a secret (the recovery code, a sign-in code, a revealed
password) turns that protection on while it shows, whatever the setting
says, and on Android 12+ also hides other apps' overlay windows, so none can
draw over the secret. One ref-counted owner combines the setting with every
such screen, so closing one never turns protection off under another or
under the setting.

Copied messages and secrets go through the sensitive clipboard, which keeps
the copy on this device and clears it after 90 seconds, as its notice says.
iOS marks the copy local-only, so Universal Clipboard never carries it to
another device, and sets it to expire; Android marks it sensitive, which
hides it from the system's copy preview. On both, Zuno clears it when due if
the clipboard still holds that copy. Other copies, such as IDs, use the plain
clipboard.

On Android 14+ Zuno's window is always marked accessibility-data-sensitive,
so only accessibility services that declare themselves assistive tools can
read it; sign-in and registration lift the mark (`authentication.md`).

## Planned, not built

**Profile visibility** would let someone choose who sees their name and
picture. It needs a server module first, because Synapse's own profile
controls are server-wide and a client-only setting would enforce nothing.

## Gotchas

- **`readPreventScreenshots` and `readIncognitoKeyboard` are the one
  defaults** for both their providers and the cold-start calls in
  `main.dart`, so change them there only.
- **The licence notice names Famedly's Application Store Exception**,
  because the matrix SDK and the vodozemac bindings allow App Store copies
  only while the app says so, so the line stays even though Android shows it
  too.
- **About reads the library versions from `pubspec.lock`, bundled as an
  asset**, so an upgrade needs no edit, and dropping that asset leaves both
  rows reading Unknown.
- **`client.getUserProfile` serves a cached profile** that
  `setProfileField` does not invalidate, so Account re-reads with
  `maxCacheAge: Duration.zero` after a save.
- **Android 10 and later lets only the focused app read the clipboard**, so
  a sensitive copy's clear that comes due in the background waits for the
  next resume.
- **Riverpod 3 throws on `ref` once a page is gone**, so check `mounted`
  after an `await` before touching `ref`.
- **`expectEveryRowOnACard`** (`test/helpers/card_layout.dart`) fails a test
  for any row left outside a card.
