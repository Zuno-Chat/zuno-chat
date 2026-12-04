import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zuno/core/matrix/client/matrix_client_provider.dart';
import 'package:zuno/core/notifications/messages/notification_thread_store.dart';
import 'package:zuno/core/notifications/room_invite_notification_provider.dart';

import '../../helpers/fake_local_notifications.dart';
import '../../helpers/fake_matrix.dart';
import '../../helpers/preferences_container.dart';

void main() {
  late Client client;
  late Room room;

  setUp(() async {
    client = buildTestClient(userId: '@me:example.org');
    room = buildTestRoom(client, membership: Membership.invite);
    await syncRoom(
      room,
      state: [
        User(
          const UserId('@alice:example.org'),
          membership: 'join',
          displayName: 'Alice',
          room: room,
        ),
      ],
    );
  });

  Event inviteEvent({
    String stateKey = '@me:example.org',
    String membership = 'invite',
    String senderId = '@alice:example.org',
    String type = EventTypes.RoomMember,
  }) {
    return Event(
      eventId: const EventId(r'$invite'),
      type: type,
      stateKey: stateKey,
      senderId: UserId(senderId),
      originServerTs: clock.now(),
      content: {'membership': membership},
      room: room,
    );
  }

  test('notifies for an invitation addressed to this user', () {
    final content = inviteNotificationFor(client, inviteEvent());

    expect(content, isNotNull);
    expect(content!.roomId, room.id);
    expect(content.title, 'Alice');
    expect(content.text, 'Invited you to chat');
    expect(content.kind, NotificationLineKind.notice);
    expect(content.isDirectChat, isFalse);
    expect(content.eventId, r'$invite');
  });

  test('names the group when the room has a name of its own', () async {
    await syncRoom(
      room,
      state: [
        roomState(room, EventTypes.RoomName, {
          'name': 'Weekend plans',
        }, senderId: '@alice:example.org'),
      ],
    );

    expect(
      inviteNotificationFor(client, inviteEvent())?.text,
      'Invited you to Weekend plans',
    );
  });

  for (final (name, event) in <(String, Event Function())>[
    (
      'ignores an invitation addressed to someone else',
      () => inviteEvent(stateKey: '@bob:example.org'),
    ),
    (
      'ignores a membership change that is not an invitation',
      () => inviteEvent(membership: 'join'),
    ),
    (
      'ignores an ordinary message event',
      () => inviteEvent(type: EventTypes.Message),
    ),
    (
      'ignores an invitation this user somehow sent themselves',
      () => inviteEvent(senderId: '@me:example.org'),
    ),
  ]) {
    test(name, () {
      expect(inviteNotificationFor(client, event()), isNull);
    });
  }

  test('the sync path\'s stand-in event id is no event id at all', () {
    final event = Event(
      eventId: EventId('invite_for_${room.id}'),
      type: EventTypes.RoomMember,
      stateKey: '@me:example.org',
      senderId: const UserId('@alice:example.org'),
      originServerTs: clock.now(),
      content: {'membership': 'invite'},
      room: room,
    );

    expect(inviteNotificationFor(client, event)?.eventId, isNull);
  });

  group('an invitation to a room you asked to join', () {
    setUp(
      () => SharedPreferences.setMockInitialValues({
        'communities.asked.@me:example.org': [room.id],
      }),
    );

    test('is never claimed, so no path announces the approval', () async {
      final claim = await claimInviteAnnouncement(
        room.id,
        userId: '@me:example.org',
      );

      expect(claim.won, isFalse);
      expect(claim.announcedAt, isNull);
    });

    test('is claimed for another account on this device', () async {
      final claim = await claimInviteAnnouncement(
        room.id,
        userId: '@other:example.org',
      );

      expect(claim.won, isTrue);
    });
  });

  group('announced once, whichever path is first', () {
    late RecordedNotifications notifications;

    setUp(() async {
      notifications = installFakeLocalNotifications();
      installSilentNotificationSideChannels();
      final container = await containerWithPreferences(
        {},
        overrides: [matrixClientProvider.overrideWithValue(client)],
      );
      container.read(roomInviteNotificationProvider);
    });

    Event fromSync() => Event(
      eventId: EventId('invite_for_${room.id}'),
      type: EventTypes.RoomMember,
      stateKey: '@me:example.org',
      senderId: const UserId('@alice:example.org'),
      originServerTs: clock.now(),
      content: {'membership': 'invite'},
      room: room,
    );

    Future<void> sync(SyncUpdate update) async {
      client.onSync.add(update);
      await pumpEventQueue();
    }

    Future<void> deliver() async {
      client.onNotification.add(fromSync());
      await pumpEventQueue();
    }

    Future<bool> claimed() async =>
        (await claimInviteAnnouncement(room.id, userId: client.userID)).won;

    test('an invitation the push already announced is not announced again '
        'from sync', () async {
      expect(await claimed(), isTrue);

      await deliver();

      expect(notifications.shown, isEmpty);
    });

    test('an invitation sync repeats is announced once', () async {
      await deliver();
      await deliver();

      expect(notifications.shown, hasLength(1));
      expect(await claimed(), isFalse);
    });

    test('once the invitation is settled, a new one to the same room is '
        'announced again', () async {
      await deliver();
      await sync(
        SyncUpdate(
          nextBatch: 's2',
          rooms: RoomsUpdate(join: {room.id: JoinedRoomUpdate()}),
        ),
      );

      await deliver();

      expect(notifications.shown, hasLength(2));
    });

    test('a declined invitation is settled too', () async {
      await deliver();
      await sync(
        SyncUpdate(
          nextBatch: 's2',
          rooms: RoomsUpdate(leave: {room.id: LeftRoomUpdate()}),
        ),
      );

      expect(await claimed(), isTrue);
    });

    test('joining from another device settles an invitation another path '
        'announced', () async {
      await claimed();
      await sync(
        SyncUpdate(
          nextBatch: 's2',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      type: EventTypes.RoomMember,
                      stateKey: '@me:example.org',
                      senderId: const UserId('@me:example.org'),
                      eventId: const EventId(r'$join'),
                      originServerTs: clock.now(),
                      content: {'membership': 'join'},
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );

      expect(await claimed(), isTrue);
    });

    test('a sync about other rooms settles nothing', () async {
      await deliver();
      await sync(
        SyncUpdate(
          nextBatch: 's2',
          rooms: RoomsUpdate(join: {'!other:example.org': JoinedRoomUpdate()}),
        ),
      );

      await deliver();

      expect(notifications.shown, hasLength(1));
    });
  });
}
