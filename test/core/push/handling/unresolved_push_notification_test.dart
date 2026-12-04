import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:zuno/core/notifications/messages/message_notification_provider.dart';
import 'package:zuno/core/push/handling/incoming_push_handler.dart';

import '../../../helpers/fake_matrix.dart';

void main() {
  final client = buildTestClient();

  group('a push whose event could not be fetched', () {
    test('still says something, routed to the room it came from', () {
      expect(
        unresolvedPushNotification(
          client,
          const PushNotification(
            roomId: RoomId('!room:example.org'),
            eventId: EventId(r'$e'),
          ),
        ),
        const MessageNotificationContent(
          roomId: '!room:example.org',
          title: 'New message',
          text: 'New message',
          eventId: r'$e',
          senderName: 'New message',
        ),
      );
    });

    test('names the room when the gateway sent a name', () {
      expect(
        unresolvedPushNotification(
          client,
          const PushNotification(
            roomId: RoomId('!room:example.org'),
            roomName: 'Weeknight plans',
          ),
        )?.title,
        'Weeknight plans',
      );
    });

    test('falls back to the sender when there is no room name', () {
      expect(
        unresolvedPushNotification(
          client,
          const PushNotification(
            roomId: RoomId('!room:example.org'),
            senderDisplayName: 'Ada',
          ),
        )?.title,
        'Ada',
      );
    });
  });

  group('what it refuses to show', () {
    test('nothing at all without a room to open', () {
      expect(
        unresolvedPushNotification(client, const PushNotification()),
        isNull,
      );
    });
  });

  test(
    'names the room from the local cache when the gateway sent no name',
    () async {
      final local = buildTestClient();
      final room = buildTestRoom(local, id: '!known:example.org');
      await syncRoom(
        room,
        state: [
          roomState(room, EventTypes.RoomName, {
            'name': 'Team',
          }, senderId: '@a:x'),
        ],
      );

      final content = unresolvedPushNotification(
        local,
        const PushNotification(
          roomId: RoomId('!known:example.org'),
          eventId: EventId(r'$e'),
        ),
      );

      expect(content?.title, 'Team');
      expect(content?.text, 'New message');
    },
  );
}
