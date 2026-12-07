import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:zuno/core/matrix/client/matrix_client_provider.dart';
import 'package:zuno/core/matrix/rooms/currently_open_room_provider.dart';
import 'package:zuno/core/notifications/messages/message_notification_provider.dart';
import 'package:zuno/core/notifications/messages/message_notifications.dart';
import 'package:zuno/core/notifications/room_invite_notification_provider.dart';
import 'package:zuno/core/notifications/settings/notification_preview.dart';
import 'package:zuno/core/platform/platform_capabilities.dart';
import 'package:zuno/core/push/nse/opaque_thread_ids.dart';
import 'package:zuno/core/settings/app_preferences_provider.dart';

import '../../../helpers/fake_calls_channel.dart';
import '../../../helpers/fake_local_notifications.dart';
import '../../../helpers/fake_matrix.dart';
import '../../../helpers/fake_notification_renderer.dart';
import '../../../helpers/notifying_client.dart';
import '../../../helpers/open_chat_route.dart';
import '../../../helpers/platform_capabilities.dart';
import '../../../helpers/preferences_container.dart';

void main() {
  final withExtension = capabilitiesLike(
    iosCapabilities,
    nseNotifications: true,
    voipRing: true,
  );
  late NotifyingClient client;
  late Room room;
  late RecordedNotifications notifications;
  late List<MethodCall> native;
  late ProviderContainer container;

  void inFront(bool front) =>
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
        front ? AppLifecycleState.resumed : AppLifecycleState.paused,
      );

  setUp(() async {
    ambientCapabilities = withExtension;
    notifications = installFakeLocalNotifications(platform: TargetPlatform.iOS);
    installSilentNotificationSideChannels();
    installFakeCallsChannel();
    native = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('zuno/nse'), (
          call,
        ) async {
          native.add(call);
          if (call.method == 'threadKey') {
            return 'tok-${(call.arguments as Map)['room_id']}';
          }
          return null;
        });
    addTearDown(OpaqueThreadIds.instance.reset);
    addTearDown(() => inFront(true));
    client = NotifyingClient()..userID = const UserId('@me:x');
    room = buildTestRoom(client);
    await syncRoom(
      room,
      state: [
        User(
          const UserId('@a:x'),
          membership: 'join',
          displayName: 'Alice',
          room: room,
        ),
      ],
    );
    container = await containerWithPreferences(
      {},
      overrides: [
        matrixClientProvider.overrideWithValue(client),
        platformCapabilitiesProvider.overrideWithValue(withExtension),
      ],
    );
    container.read(messageNotificationProvider);
    container.read(roomInviteNotificationProvider);
  });

  Future<void> deliver({String body = 'Lunch?'}) async {
    client.onTimelineEvent.add(
      buildTestEvent(
        room,
        eventId: r'$1',
        senderId: '@a:x',
        content: {'msgtype': MessageTypes.Text, 'body': body},
      ),
    );
    await pumpEventQueue();
  }

  Future<void> deliverInvite() async {
    client.onNotification.add(
      Event(
        eventId: EventId('invite_for_${room.id}'),
        type: EventTypes.RoomMember,
        stateKey: '@me:x',
        senderId: const UserId('@a:x'),
        originServerTs: clock.now(),
        content: {'membership': 'invite'},
        room: room,
      ),
    );
    await pumpEventQueue();
  }

  Iterable<MethodCall> sent(String method) =>
      native.where((call) => call.method == method);

  test(
    'in the background the extension presents, so Zuno posts nothing',
    () async {
      inFront(false);

      await deliver();

      expect(notifications.shown, isEmpty);
      expect(sent('writeShown'), isEmpty);
    },
  );

  test(
    'in front Zuno posts under the room token and tells the extension',
    () async {
      inFront(true);

      await deliver();

      expect(notifications.single.body, 'Alice: Lunch?');
      expect(
        notifications.lastPlatformSpecifics['threadIdentifier'],
        'tok-${room.id}',
      );
      expect(sent('writeShown').single.arguments, {
        'claims': [
          {'kind': 'event', 'id': r'$1'},
        ],
      });
    },
  );

  test('an inactive app posts like one in front, since the system hides the '
      'extension lines then', () async {
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.inactive,
    );

    await deliver();

    expect(notifications.single.body, 'Alice: Lunch?');
    expect(sent('writeShown').single.arguments, {
      'claims': [
        {'kind': 'event', 'id': r'$1'},
      ],
    });
  });

  test('Name only keeps the text off the screen', () async {
    inFront(true);
    await container
        .read(notificationPreviewProvider.notifier)
        .set(NotificationPreview.nameOnly);

    await deliver();

    expect(notifications.single.body, 'Alice: New message');
  });

  test('Nothing posts one generic line on a fixed thread', () async {
    inFront(true);
    await container
        .read(notificationPreviewProvider.notifier)
        .set(NotificationPreview.nothing);

    await deliver();

    expect(notifications.single.title, 'Zuno');
    expect(notifications.single.body, 'New message');
    expect(notifications.lastPlatformSpecifics['threadIdentifier'], 'zuno');
  });

  testWidgets('a message in the open room is handled without a post', (
    tester,
  ) async {
    inFront(true);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        navigatorObservers: [container.read(openChatObserverProvider)],
        home: const SizedBox(),
      ),
    );
    await openChatRoute(tester, navigator.currentState!, room.id);

    await tester.runAsync(deliver);

    expect(notifications.shown, isEmpty);
    expect(sent('writeShown'), hasLength(1));
    debugDefaultTargetPlatformOverride = null;
  });

  test('an invitation in the background is left to the extension', () async {
    inFront(false);
    await syncRoom(room, membership: Membership.invite);

    await deliverInvite();

    expect(notifications.shown, isEmpty);
    expect(
      (await claimInviteAnnouncement(room.id, userId: client.userID)).won,
      isTrue,
    );
  });

  test('an invitation shown in front is marked for the extension', () async {
    inFront(true);

    await deliverInvite();

    expect(notifications.shown, hasLength(1));
    expect(sent('writeShown').single.arguments, {
      'claims': [
        {'kind': 'invite', 'id': room.id},
      ],
    });
  });

  test(
    'an invitation arriving while inactive is shown like one in front',
    () async {
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.inactive,
      );

      await deliverInvite();

      expect(notifications.shown, hasLength(1));
      expect(sent('writeShown').single.arguments, {
        'claims': [
          {'kind': 'invite', 'id': room.id},
        ],
      });
    },
  );

  group('conversation shortcuts', () {
    test('are pushed only where notifications are conversations', () async {
      final conversations = installFakeConversationsChannel();
      const content = MessageNotificationContent(
        roomId: '!r:x',
        title: 'Alice',
        text: 'hi',
        eventId: r'$9',
      );

      await MessageNotifications(capabilities: withExtension).showMessage(
        content,
        preview: NotificationPreview.full,
        render: FakeNotificationRenderer(),
      );
      expect(conversations.named('pushConversationShortcut'), isEmpty);

      await MessageNotifications(
        capabilities: capabilitiesLike(
          iosCapabilities,
          conversationNotifications: true,
        ),
      ).showMessage(
        const MessageNotificationContent(
          roomId: '!s:x',
          title: 'Bob',
          text: 'hey',
          eventId: r'$10',
        ),
        preview: NotificationPreview.full,
        render: FakeNotificationRenderer(),
      );
      expect(conversations.named('pushConversationShortcut'), hasLength(1));
    });
  });

  test(
    'without the extension an iOS post keeps the room as its thread',
    () async {
      final service = MessageNotifications(
        capabilities: capabilitiesLike(
          iosCapabilities,
          nseNotifications: false,
        ),
        threadIds: OpaqueThreadIds(threadKey: (_) async => 'unused'),
      );

      await service.showMessage(
        const MessageNotificationContent(
          roomId: '!plain:x',
          title: 'Alice',
          text: 'hi',
          eventId: r'$11',
        ),
        preview: NotificationPreview.full,
        render: FakeNotificationRenderer(),
      );

      expect(
        notifications.lastPlatformSpecifics['threadIdentifier'],
        '!plain:x',
      );
    },
  );
}
