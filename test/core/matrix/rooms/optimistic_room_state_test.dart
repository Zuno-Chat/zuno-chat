import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';

import 'package:zuno/core/matrix/rooms/optimistic_room_state.dart';

import '../../../helpers/fake_matrix.dart';

void main() {
  late Client client;
  late Room room;

  setUp(() {
    client = buildTestClient(userId: '@me:example.org');
    room = buildTestRoom(client);
    client.rooms.add(room);
  });

  test(
    'makes the new content immediately readable via room.getState',
    () async {
      expect(room.getState(EventTypes.RoomTopic), isNull);

      await applyOptimisticRoomState(room, EventTypes.RoomTopic, {
        'topic': 'New topic',
      });

      expect(
        room.getState(EventTypes.RoomTopic)?.content['topic'],
        'New topic',
      );
      expect(room.topic, 'New topic');
    },
  );

  test('writes under the given state key, as the signed-in user', () async {
    await applyOptimisticRoomState(room, EventTypes.RoomMember, {
      'membership': 'invite',
    }, stateKey: '@bob:example.org');

    final member = room.getState(EventTypes.RoomMember, '@bob:example.org');
    expect(member?.content['membership'], 'invite');
    expect(member?.senderId, '@me:example.org');
    expect(room.getState(EventTypes.RoomMember), isNull);
  });

  test('keeps the event ID the server gave the change', () async {
    await applyOptimisticRoomState(room, EventTypes.RoomTopic, {
      'topic': 'New topic',
    }, eventId: EventId(r'$accepted'));

    expect(
      (room.getState(EventTypes.RoomTopic) as Event).eventId,
      r'$accepted',
    );
  });

  test('reaches listeners as a sync, like the server echo would', () async {
    final synced = client.onSync.stream.first;

    await applyOptimisticRoomState(room, EventTypes.RoomTopic, {
      'topic': 'New topic',
    });

    expect((await synced).rooms?.join?.keys, [room.id]);
  });

  test('never brings back a room the client already dropped, as a leave sync '
      'does', () async {
    final left = buildTestRoom(client, id: '!left:example.org');

    await applyOptimisticRoomState(left, EventTypes.RoomTopic, {
      'topic': 'New topic',
    });

    expect(client.getRoomById(left.id), isNull);
    expect(left.getState(EventTypes.RoomTopic), isNull);
  });

  test('leaves a room I am not joined to as it is', () async {
    final invited = buildTestRoom(
      client,
      id: '!invite:example.org',
      membership: Membership.invite,
    );
    client.rooms.add(invited);

    await applyOptimisticRoomState(invited, EventTypes.RoomTopic, {
      'topic': 'New topic',
    });

    expect(invited.getState(EventTypes.RoomTopic), isNull);
    expect(invited.membership, Membership.invite);
  });
}
