# Rooms & Membership

The chat list, room creation and access, room info and settings, the 4-tier
role model, invitations, the room media feed, and person-level moderation
(block, report). Zuno is built for a homeserver without federation, whichever
server that is, and that single fact shapes ID entry, permission defaults and what discovery can
mean. Screens call the `matrix` SDK directly, and live Matrix room state is
the only source of truth.

## Architecture

| Area | Components |
|---|---|
| Chat list | `RoomListPage` owns the new-chat flows, `showRoomActions` is the long-press sheet for both tabs and the community page, and `ChatListView` draws the list. The Chats and Communities tabs share one `arrangeHome` split per sync (`communities.md`). |
| Rows | Each visible room is read into a value-equal `ChatRowData`, and `RowMemo` hands back the identical `ChatRow` for an unchanged record (pattern: `app-foundation.md`). Incoming invitations sit above the rows, built lazily and memoized the same way. |
| Directory | `public_rooms_sheet.dart` searches the server directory. The chat list joins the chosen room and opens it once sync brings it. |
| Access | `room_access.dart` treats access as one concept over two server facts, the join rule and the directory listing (table under Decisions). |
| Room info | `lib/features/room_info/`: header, quick actions, members, settings, permissions and media. Which sections show depends on the kind of room (table below). |
| Person sheet | `person_sheet.dart`: one sheet per person, opened from a face next to a message in a room and from every members list, with their details, quick actions and moderation. `member_actions.dart` is the one owner of acting on a member. |
| Shared rules | `room_exit.dart` (the exit rule), `room_title.dart` (the one title every surface shows), `optimistic_room_state.dart`. |
| Roles | `room_roles.dart`: read-only `-1`, member `0`, moderator `50`, admin `100`, where any other level reads as the tier below it. It also decides who may manage and who may remove whom (`canManageMember`, `canRemoveMember`, `assignableRolesFor`). |
| Permissions | `room_permission.dart`: the permission catalog, where each entry is one field of `m.room.power_levels`, and the defaults for new rooms. `RoomPermissionsPage` shows it for rooms and communities. |
| Call gating | `roomCanCall` (`room_calls.dart`), used by every call button and the call-in-progress banner: the server offers calls (`calls.md`), and `call_member_state.dart` says we may publish call membership here and have someone to call. |
| Invitations | `room_invite.dart`: pure functions that decide how an invitation is displayed and notified, shared by the chat list, the chat header, `RoomInvitePage` and both notification paths. |
| Room media | `room_media_feed.dart` (the feed) and `room_media_page.dart` (the tabbed screen). |
| Moderation | `abuse_report.dart` and `report_sheet.dart` sit behind every report entry point, and `block_person.dart` behind every Block and Unblock entry point. Blocked people are listed under Settings → Security. |

Add to home screen is Android only: the `zuno/shortcuts` channel pins a
native shortcut, because no Flutter plugin covers Android's pinned-shortcut
API.

### Chat list updates

```mermaid
flowchart LR
  S["onSync + onRoomState"] --> A["arrangeHome"]
  A --> D["ChatRowData per visible room"]
  D --> M{"RowMemo: equal record?"}
  M -->|yes| K["same ChatRow, not rebuilt"]
  M -->|no| N["new ChatRow"]
```

### Room info

| Section | Direct chat | Group room |
|---|---|---|
| Members | Hidden | Shown |
| Settings | Hidden | Shown when you can change any setting |
| Permissions | Hidden | Admins edit, moderators read, others do not see it |
| Security (per-person trust) | Shown | Hidden |
| Advanced (room ID and address) | Owners and admins | Owners and admins |

Per-person trust shows only in direct chats, because encryption is universal
and trust belongs to the one-to-one relationship. The person sheet only reports
a confirmation already made, so a room never asks you to confirm everyone in it.

### Person sheet

```mermaid
flowchart LR
  F["face in a room / members list"] --> S["person sheet"]
  S -->|opens| L["rooms in common lookup"]
  S -->|action chosen| A["member_actions"]
  A --> R["role, remove, ban"]
  A --> B["block / unblock → chat list"]
  A --> M["message, report"]
```

- **Everyone but you opens a sheet**; actions follow the member rules, so someone who left or is only invited shows who they are and nothing else.
- **Rooms in common come from the server's mutual-rooms lookup** (Matrix 1.19, or Synapse's stable MSC2666 flag before it), asked only when the sheet opens, never while a room loads; a server that offers neither shows no row.
- **Only rooms count as in common**: chats and communities are dropped, since a shared community shows through its rooms.

### Room media feed

`room_media_feed.dart` is a paged feed per room over the SDK's
`Room.searchEvents`, which reads the local database first and then pages
through server history, decrypting as it goes. New media from sync, and
media whose key arrived late (`app-foundation.md`), is placed by date, and
a redaction removes its target. The feed is a keep-alive
provider per room, so it lasts the session. Room info previews the latest
thumbnails, `room_media_page.dart` shows photos and videos by month, and
files, and the media viewer pages through it (`chats-messaging.md`).

- **A failed or empty page stops automatic loading**, so a failing server
  is not asked in a loop; only a user's ask (Try again, Load older, a swipe
  at the viewer's oldest item) loads more.
- **It also remembers redactions of items it never held**, so a viewer
  opened on an item further back than the feed has loaded still drops it
  when it is deleted.
- **A gallery's photos and videos stay together, in the order they were
  picked**, at its newest item's place, because its items can land in any
  order (`chats-messaging.md`).

## Decisions

**Rooms and access**
- **One kind-aware exit, not Leave plus Delete.** Both make the row vanish, so a user cannot tell them apart. `exitRoom` forgets a direct chat, which has no history to come back to, but only leaves a group, which persists without you and may be rejoinable. Declining an invitation, from its card or its page, goes through the same rule.
- **The last admin leaving is warned to make someone else admin first**, because nobody can manage a room again once its last admin is gone.
- **Leaving, deleting or blocking ends that room's call first**, while the user is still a member, so the call's summary and membership clear still go out (`calls.md`).
- **Access is one of four choices**, and each maps to a join rule and a directory listing:

  | Access | Join rule | Listed | Offered for |
  |---|---|---|---|
  | Public | `public` | Yes | Rooms outside a community, and communities |
  | Community | `restricted` to the communities it is linked with both ways | No | Rooms inside a community (`communities.md`) |
  | Private (Ask to join outside a community) | `knock` | No | Rooms inside a community |
  | Private (Invite only inside a community) | `invite` | No | Everything; the default for a new room outside a community |

- **Inside a community, a `knock` room is called Private and an `invite` room Invite only**, because both are closed and differ only in whether community members see the room and can ask; outside a community nothing lists a `knock` room, so one made by another app keeps the name Ask to join.
- **Public means listed and open**, since one without the other leaves a room invisible or unjoinable. Going public lists first, so a refused listing changes nothing. Going private closes first, because stopping joins matters most. Changing access is admin-only and never offered in direct chats.
- **A new public room is one `createRoom` call**, so a server that refuses the listing creates nothing instead of leaving a private room behind an error.
- **Rooms are joined from the directory or an invitation, never by a typed ID.**
- **New rooms get Zuno's own power levels**, because homeserver presets set several of them to moderator and would contradict the permissions UI from the start:

  | Role | Permissions |
  |---|---|
  | Admin | Name, topic, photo, address, settings, history visibility, permissions, encryption |
  | Moderator | Remove, ban, delete others' messages, notify everyone |
  | Member | Invite, send messages, start or join calls, share live location |

  A public room differs only in calls and live location, which need a moderator. The table applies at creation only: making an existing room public leaves the permissions an admin may have set.
- **History visibility is never retroactive.** Each event stays readable under the setting it was sent with, so every room Zuno creates, direct chats included, starts at "from when they were invited" in its initial state, and the setting says a change applies from now on.
- **Encrypted rooms offer only history from the invite or the join.** The SDK shares message keys with joined and invited members only and never hands older keys to a newcomer, so "including history before they joined" and "Anyone" would show only locked messages; a room already set to one keeps it listed until changed.
- **Edits are optimistic.** Settings, access, role and member changes go to the SDK as a local sync once the server accepts them, because the SDK setters return only an event ID and a page would otherwise stay stale; only a room the client still holds as joined takes one, so a late edit never brings back a room just left.

**Roles and permissions**
- **Read-only (`-1`) is a Zuno extension.** The SDK does not floor power levels at 0, so the existing power checks already refuse messages, edits, deletes and calls, and read-only needs no code of its own.
- **Gate on "can do X" through the SDK getter, never on "will the server accept".** Each catalog entry agrees with its getter (`canBan`, `canSendEvent` and so on), which already handle cases such as encrypted and tombstoned rooms. A new permission-gated surface gets a catalog entry, never a hand-rolled power-level check.
- **Some permissions are deliberately absent from the catalog.** Server ACLs are left out because Zuno has no federation, room upgrade because it needs its own design, and widgets because they are ruled out (`../decisions/excluded.md`).
- **Permission editing is admin-only**, stricter than the room's own level. Every value the page writes is at most 100, so Matrix's rule that the sender must outrank both the old and the new value holds by construction.
- **Member actions narrow the server's rule.** Only admins make admins, moderators can only move someone down, nobody edits themselves, and role changes need the power-levels permission (admin-only by default), so the UI never offers an action the server would refuse.
- **Removing someone is one rule for a room, a community and a call**: the remove permission plus a higher rank (`calls.md`).
- **A permission level that is not a number reads as unset**, as the SDK reads it, so a room whose power levels came from another client never breaks the permissions screen or a permission check.
- **The owner is the sender of the create event**, listed first and badged, but still an admin underneath. Ownership is a label, never a permission gate, because below room version 12 the creator can be demoted.
- **Calls need someone to call.** Call buttons require both the call permission and at least one other joined member, read from the room summary, so calls are never offered in pending or emptied rooms.

**Chat list**
- **Snapshot and memo, not per-room notifiers.** `room.onUpdate` is deprecated, and a missed signal would leave a stale row that nothing catches.
- **The time label lives in the record**, so 09:41 turns into Yesterday on the first sync after midnight without a timer.
- **No empty state before the first sync**, so a new sign-in never claims there are no chats while they are still on their way.
- **Only the rare unencrypted room is marked**, never every encrypted one (attention rules: `security-verification.md`).
- **An abandoned direct chat is read-only, not broken.** `roomTitle()` names the partner instead of the SDK's "Empty chat (was …)" on every surface, and `canPostInRoom()` removes everything that would communicate.
- **The official chat is known by its creator.** Its badge requires both the server-notice tag and `@notices:zuno.chat` as the creator, because anyone can tag a room but nobody can forge a creator. Room names containing "Zuno" are also refused, but only as a client-side courtesy.
- **Server isolation.** The server part of a Matrix ID is never asked for: lookups take a local username, and a pasted ID on your own server keeps only its username, while one on another server is never taken for someone on yours. The server the dialogs append is `ownServerName`, never `client.homeserver.host`, which is the delegated API host and would make every local invitation look federated.
- **Displays show `@user` unless Matrix experience is on.** With it on, a username, room address or room ID shown as itself keeps its server, and Room info, community pages and invitations show the address under the name for every member. A username standing in for a missing name, room titles and notifications stay short, because room titles also feed notifications and the system call screen.
- **Room info's Advanced section copies the room ID and address whole**, whatever it shows, since a copy without the server names no room. A room version 12 ID has no server part, so it reads the same either way.

**Invitations**
- **An invitation is nothing but `m.room.member` state**, with no separate entity behind it.
- **Sender and receiver views are deliberately asymmetric.** The sender sees no profile for an invitee who has not accepted, because the server hands over their member state before they have agreed to anything, so `roomTitle()` names an unnamed room by the typed username, or a count of invitees, until then, on every surface, search included. The receiver sees the inviter's name and avatar in full, because "who is this?" is the whole question.
- **One notification per invitation.** Two paths can announce it: the live path listens to `client.onNotification`, since an invitation is stripped state and not a timeline event, and the push path uses `inviteNotificationFor`, since the default push handler drops `m.room.member`. Each claims the room before posting, and a sync that shows the room joined or left releases the claim.
- **Sending an invitation looks the person up first**, because the SDK's invite silently skips anyone already joined or invited and reports nothing, so only the lookup can say "already a member" or "invitation already sent". Every invite path shares it, and a sent invitation shows the person as invited before sync confirms it.
- **An invitation to an encrypted room returns only once sync shows it**, because the SDK waits so the next message's keys reach the invitee; that wait has no timeout.
- **Tapping an invitation opens `RoomInvitePage`**, never the room, which has no timeline or composer yet.
- **Join opens the room only once sync shows it joined** (`room.join(waitForSync: true)`), so it never opens while still an invitation locally. Decline does not wait, because the SDK's wait has no timeout and a repeated leave creates no event to end it.

**Moderation**
- **Moderation tooling stays out of the app** (`../decisions/excluded.md`). Room admins act inside their rooms, and reports go to the operator for what admins cannot handle: chats and invitations, an abusive admin, illegal content and account-level action.
- **A report carries IDs and a reason, never content**, because everything is end-to-end encrypted. The reason has one filterable format, `category[: note] [(room <id>)]`, with the categories `spam`, `harassment`, `illegal` and `other` (which requires a note).
- **An invitation is reported by its sender**, with the room ID in the reason, because invite state has no event ID and invite-abuse limits key on the sender.
- **Unblocking asks first and stays locked until it is done**, like blocking, because both clear the local cache and take a moment.
- **Blocking is the SDK's `ignoreUser` with its defaults**: it leaves the direct chat, declines the person's invitations and clears the local cache so the server resends rooms without their messages. A kept chat would show only one side, so leaving is deliberate, and unblocking never brings the chat back.
- **Anyone can block anyone, whatever their role**, since Google Play requires it for direct messages. The exception is `@notices:zuno.chat`, which carries the shutdown notice the terms promise.

## Gotchas

- **A leave sync drops the room from the client but leaves its `Room` saying joined** (Zuno syncs without left rooms), so "still in this room" means the client still holds it as joined: an open community page closes on that, and edits and reloads check it.
- **Member state is not loaded at cold start**, so invitation checks after a restart read the `RoomSummary` counts and heroes, and `loadInviteMembers` restores the member state before an accept or decline.
- **A member event whose sender is its own subject is an SDK-made substitute**, since nobody invites themselves, so it is treated as not loaded rather than allowed to overwrite real invite data.
- **Never reload members right after changing one**, because `requestParticipants` would re-read the database and restore the old membership, so room info edits its list in place.
- **Mute shows as asked on every surface at once, and the next change waits, briefly at most, until sync delivers `m.push_rules`**, because `setPushRuleState` compares against a value only that sync updates; the asked state stays shown until it lands, and asking or dropping it rebuilds every `RoomChanges` that covers the room.
- **A field missing from `ChatRowData` is a stale row**: the record must hold everything the row or its preview shows.
- **The list delegate needs `findChildIndexCallback` keyed on the room ID**, or a chat jumping to the top remounts every row in between.
- **Every text line in a row is strut-locked** (`core/ui/line_strut.dart`), because the list is fixed-extent and fallback fonts would otherwise grow a row.
- **Synapse refuses directory publishing by default** (`room_list_publication_rules`), so Public fails until the server allows it: the app keeps the room private and says so in one message, never reporting it as an error.
- **The access label reads the join rule, not the directory listing**, which costs a request per room, so an invite-only room listed by other means reads as private, and a Community label names the first joined community the rule lets in.
- **Blocking and unblocking clear the local cache**, which makes every open `Room` stale, so every Block entry point, and every Unblock entry point outside Settings, returns to the chat list.
- **Blocked people show as usernames**, because servers refuse profile lookups for people you share no room with.
- **End-to-end encryption rules out server-side spam filtering**, so every available signal is metadata.

## Designed, not built

- **Message requests.** Invitations from someone you share no room with would land quietly in a Requests section. The open problem is the shared-room test at cold start, where it should fail quiet and treat the inviter as known. Check MSC4155 before building a bespoke schema.
- **An existence check before a direct chat**, so a mistyped username does not leave an orphan room, without reopening account enumeration.
- **Finding people** works only by exact username. Invite links are preferred over user-directory search, which would be another enumeration surface.
