import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zuno/core/calls/notifications/call_notification_service.dart';
import 'package:zuno/core/calls/platform/incoming_call_presenter.dart';
import 'package:zuno/core/matrix/client/matrix_client_provider.dart';
import 'package:zuno/core/matrix/media/media_gallery_group.dart';
import 'package:zuno/core/notifications/messages/message_notification_provider.dart';
import 'package:zuno/core/notifications/messages/notification_avatar_cache.dart';
import 'package:zuno/core/notifications/messages/notification_ids.dart';
import 'package:zuno/core/notifications/messages/notification_room_cache.dart';
import 'package:zuno/core/notifications/messages/notification_thread_store.dart';
import 'package:zuno/core/notifications/messages/notified_events_store.dart';
import 'package:zuno/core/notifications/settings/notification_preview.dart';
import 'package:zuno/core/notifications/settings/notify_me.dart';
import 'package:zuno/core/platform/platform_capabilities.dart';
import 'package:zuno/core/push/nse/opaque_thread_ids.dart';
import 'package:zuno/core/settings/app_preferences_provider.dart';

import '../../../helpers/fake_calls_channel.dart';
import '../../../helpers/fake_encryption.dart';
import '../../../helpers/fake_local_notifications.dart';
import '../../../helpers/fake_matrix.dart';
import '../../../helpers/fixed_open_room.dart';
import '../../../helpers/hybrid_fake_async.dart';
import '../../../helpers/native_method_calls.dart';
import '../../../helpers/noop_incoming_call_presenter.dart';
import '../../../helpers/notifying_client.dart';
import '../../../helpers/platform_capabilities.dart';
import '../../../helpers/preferences_container.dart';

class _DecryptingClient extends NotifyingClient with TestDecryption {
  @override
  final FakeRoomDecryption decryption = FakeRoomDecryption(keepsKeys: true);

  @override
  PushruleEvaluator get pushruleEvaluator => PushruleEvaluator.fromRuleset(
    PushRuleSet(
      underride: [
        for (final type in [EventTypes.Message, EventTypes.Encrypted])
          PushRule(
            ruleId: type,
            default$: true,
            enabled: true,
            conditions: [
              PushCondition(kind: 'event_match', key: 'type', pattern: type),
            ],
            actions: ['notify'],
          ),
      ],
    ),
  );
}

class _ScriptedRing extends NoopIncomingCallPresenter {
  final rings = <RingingCallInfo?>[];

  @override
  Future<RingingCallInfo?> activeRing() async =>
      rings.length > 1 ? rings.removeAt(0) : rings.firstOrNull;
}

void main() {
  late _DecryptingClient client;
  late Room room;
  late ProviderContainer container;
  late RecordedNotifications notifications;
  late _ScriptedRing ring;
  String? openRoomId;

  Future<void> startNotifier({Map<String, Object> stored = const {}}) async {
    container = await containerWithPreferences(
      stored,
      overrides: [
        matrixClientProvider.overrideWithValue(client),
        incomingCallPresenterProvider.overrideWithValue(ring),
        fixedOpenRoom(openRoomId),
      ],
    );
    container.read(messageNotificationProvider);
  }

  setUp(() async {
    openRoomId = null;
    notifications = installFakeLocalNotifications();
    installSilentNotificationSideChannels();
    client = _DecryptingClient();
    client.userID = const UserId('@me:x');
    room = buildTestRoom(client);
    await syncRoom(
      room,
      state: [
        for (final (userId, name) in [('@a:x', 'Alice'), ('@me:x', 'Me')])
          User(
            UserId(userId),
            membership: 'join',
            displayName: name,
            room: room,
          ),
      ],
    );
    ring = _ScriptedRing();
    await startNotifier();
  });

  void roomShowing() => notifications.active = [
    {
      'id': messageNotificationIdFor(room.id),
      'channelId': 'direct_messages',
      'payload': '',
    },
  ];

  Future<void> deliver(Event event) async {
    client.onTimelineEvent.add(event);
    await pumpEventQueue();
  }

  Event textEvent({
    String senderId = '@a:x',
    String body = 'hi',
    String type = EventTypes.Message,
    DateTime? originServerTs,
  }) => buildTestEvent(
    room,
    eventId: r'$1',
    senderId: senderId,
    type: type,
    originServerTs: originServerTs,
    content: {'msgtype': MessageTypes.Text, 'body': body},
  );

  group('the instant notice a push left for an event', () {
    Event invite() => buildTestEvent(
      room,
      eventId: r'$invite',
      senderId: '@a:x',
      content: {
        'msgtype': 'im.zuno.call_invite',
        'call_id': 'call1',
        'kind': 'voice',
      },
    );

    test('is taken down once the app finds the event needs no notification, '
        'like a call invite', () async {
      installFakeConversationsChannel(noticed: {room.id: r'$invite'});

      await deliver(invite());

      expect(notifications.cancelled, [messageNotificationIdFor(room.id)]);
    });

    test('of another event in the chat stays', () async {
      installFakeConversationsChannel(noticed: {room.id: r'$message'});

      await deliver(invite());

      expect(notifications.cancelled, isEmpty);
    });
  });

  group('in the open chat', () {
    late RecordedMethodCalls tones;
    late DateTime now;

    setUp(() async {
      openRoomId = room.id;
      tones = recordMethodChannel('zuno/conversation_tones');
      now = clock.now();
      container.dispose();
      await withClock(Clock(() => now), startNotifier);
    });

    test('a message plays the incoming tone and posts nothing', () async {
      await deliver(textEvent());

      expect(tones.argsOf('play'), [
        {'tone': 'incoming'},
      ]);
      expect(notifications.shown, isEmpty);
    });

    test('a message sent before the chat came on screen plays no tone, since '
        'its notification already sounded', () async {
      await deliver(
        textEvent(originServerTs: now.subtract(const Duration(minutes: 1))),
      );

      expect(tones.calls, isEmpty);
    });

    test('your own message plays no incoming tone', () async {
      await deliver(textEvent(senderId: '@me:x'));

      expect(tones.calls, isEmpty);
    });

    test('two messages landing together play one tone', () async {
      client.onTimelineEvent
        ..add(textEvent())
        ..add(
          buildTestEvent(
            room,
            eventId: r'$2',
            senderId: '@a:x',
            content: {'msgtype': MessageTypes.Text, 'body': 'and again'},
          ),
        );
      await pumpEventQueue();

      expect(tones.count('play'), 1);
    });

    test(
      'a locked message plays one tone, and its late key plays none',
      () async {
        await deliver(lockedTestEvent(room, eventId: r'$1', senderId: '@a:x'));
        now = now.add(const Duration(seconds: 3));
        client.decryption.keyArrives(
          room,
          opens: textEvent(),
          sessionId: 'session',
        );
        await pumpEventQueue();

        expect(tones.count('play'), 1);
      },
    );

    test('a gallery arriving slowly plays one tone', () async {
      for (final index in [0, 1]) {
        await deliver(
          buildTestEvent(
            room,
            eventId: '\$$index',
            senderId: '@a:x',
            content: {
              'msgtype': MessageTypes.Image,
              'body': 'photo.jpg',
              ...galleryGroupContent(id: 'g', index: index, count: 2),
            },
          ),
        );
        now = now.add(const Duration(seconds: 3));
      }

      expect(tones.count('play'), 1);
    });
  });

  test('posts a notification for someone else\'s message', () async {
    await deliver(textEvent(body: 'are you around?'));

    expect(notifications.shown.single.body, contains('are you around?'));
  });

  test('Name only keeps the text of a message off its line', () async {
    await container
        .read(notificationPreviewProvider.notifier)
        .set(NotificationPreview.nameOnly);

    await deliver(textEvent(body: 'secret plans'));

    final shown = notifications.shown.single;
    expect(shown.body, 'Alice: New message');
    expect(jsonEncode(shown.android), isNot(contains('secret plans')));
  });

  test('Nothing posts the generic line', () async {
    await container
        .read(notificationPreviewProvider.notifier)
        .set(NotificationPreview.nothing);

    await deliver(textEvent(body: 'secret plans'));

    expect(notifications.shown.single.title, 'Zuno');
    expect(notifications.shown.single.body, 'New message');
  });

  group('the room directory', () {
    Future<String?> syncedDirectory() async {
      client.onSync.add(SyncUpdate(nextBatch: 's1'));
      await pumpEventQueue();
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(notificationRoomCacheKey);
    }

    test('is written for the instant notice', () async {
      expect(await syncedDirectory(), contains(room.id));
    });

    test('at Nothing keeps each room and its kind but no name, and gets the '
        'names back once the level comes up again', () async {
      final level = container.read(notificationPreviewProvider.notifier);
      await level.set(NotificationPreview.nothing);

      expect(await syncedDirectory(), '${room.id}\tg\t');

      await level.set(NotificationPreview.nameOnly);
      await pumpEventQueue();

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString(notificationRoomCacheKey),
        '${room.id}\tg\tEmpty chat',
      );
    });

    test('switching to Nothing while a slow write with names is still '
        'running leaves no names behind', () async {
      final db = client.database as StoredMembersFakeDatabaseApi;
      final lookups = Completer<void>();
      db.heldLookups = lookups.future;
      room.partial = true;
      await syncRoom(
        room,
        summary: RoomSummary.fromJson({
          'm.heroes': ['@c:x'],
        }),
      );
      await pumpEventQueue();

      await container
          .read(notificationPreviewProvider.notifier)
          .set(NotificationPreview.nothing);
      expect(db.lookups, ['@c:x']);
      lookups.complete();
      await pumpEventQueue();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(notificationRoomCacheKey), '${room.id}\tg\t');
    });

    test('switching level before any write still writes the room '
        'directory at that level', () async {
      await container
          .read(notificationPreviewProvider.notifier)
          .set(NotificationPreview.nothing);
      await pumpEventQueue();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(notificationRoomCacheKey), '${room.id}\tg\t');
    });

    test('is never written on an iPhone, where nothing reads it', () async {
      ambientCapabilities = iosCapabilities;

      expect(await syncedDirectory(), isNull);
    });
  });

  test('a message read elsewhere in the same sync is taken down after it '
      'posts, never before', () async {
    client.onSync.add(SyncUpdate(nextBatch: 's1'));
    await pumpEventQueue();
    notifications.active = [
      {
        'id': messageNotificationIdFor(room.id),
        'channelId': 'direct_messages',
        'payload': '',
      },
    ];

    client.onTimelineEvent.add(textEvent(body: 'read on the laptop'));
    client.onSync.add(
      SyncUpdate(
        nextBatch: 's2',
        rooms: RoomsUpdate(
          join: {
            room.id: JoinedRoomUpdate(
              unreadNotifications: UnreadNotificationCounts(
                notificationCount: 0,
              ),
            ),
          },
        ),
      ),
    );
    await pumpEventQueue();

    final methods = notifications.methods;
    expect(methods, contains('show'));
    expect(
      methods.lastIndexOf('cancel'),
      greaterThan(methods.lastIndexOf('show')),
    );
  });

  group('with mentions only', () {
    setUp(() async {
      await container
          .read(notifyMeProvider.notifier)
          .set(NotifyMe.mentionsOnly);
    });

    tearDown(
      () => TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );

    test('the app in front leaves other messages alone', () async {
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );

      await deliver(textEvent());

      expect(notifications.shown, isEmpty);
    });

    test('an app in the background shows other messages quietly, as a push '
        'would', () async {
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.paused,
      );

      await deliver(textEvent());

      expect(notifications.single.android['channelId'], 'quiet_messages');
    });

    test('an inactive app is no more in front than a background one', () async {
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.inactive,
      );

      await deliver(textEvent());

      expect(notifications.single.android['channelId'], 'quiet_messages');
    });
  });

  test('stays silent for a message you sent yourself', () async {
    await deliver(textEvent(senderId: '@me:x'));

    expect(notifications.shown, isEmpty);
  });

  test('ignores what the initial sync replays (no prevBatch yet), so a '
      'cache clear cannot notify weeks-old messages', () async {
    client.prevBatch = null;

    await deliver(textEvent(body: 'from weeks ago'));

    expect(notifications.shown, isEmpty);
  });

  test('skips an event a push already notified, so opening the app does '
      'not alert twice for the same message', () async {
    final prefs = await SharedPreferences.getInstance();
    await markEventNotifiedOnDisk(prefs, r'$1');

    await deliver(textEvent(body: 'already pushed'));

    expect(notifications.shown, isEmpty);
  });

  Event photoEvent({String caption = 'a cat'}) => buildTestEvent(
    room,
    eventId: r'$1',
    senderId: '@a:x',
    content: {
      'msgtype': MessageTypes.Image,
      'body': caption,
      'filename': 'cat.jpg',
      'url': 'mxc://x/cat',
    },
  );

  test(
    'posts a photo message by its caption, as a conversation line',
    () async {
      await deliver(photoEvent());

      final shown = notifications.single;
      expect(shown.body, contains('a cat'));
      expect(shown.android['style'], AndroidNotificationStyle.messaging.index);
    },
  );

  group('a "New message" line another engine left', () {
    Event locked() => lockedTestEvent(room, eventId: r'$1', senderId: '@a:x');

    Future<void> anotherEngineLeavesALine([
      List<String> eventIds = const [r'$1'],
    ]) => NotificationThreadStore.instance.write(
      StoredNotificationThread(
        roomId: room.id,
        isGroupChat: false,
        lines: [
          for (final eventId in eventIds)
            StoredNotificationLine(
              eventId: eventId,
              senderId: '@a:x',
              timestamp: DateTime(2026, 10, 30, 17, 34),
              placeholder: true,
            ),
        ],
      ),
      showing: () async => null,
    );

    Future<void> appStartsWithNoLine() async {
      (client.database as StoredMembersFakeDatabaseApi).events.add(locked());
      container.dispose();
      await startNotifier();
      await pumpEventQueue();
    }

    Future<void> appStarts() async {
      (client.database as StoredMembersFakeDatabaseApi).events.add(locked());
      container.dispose();
      await anotherEngineLeavesALine();
      await startNotifier();
      await pumpEventQueue();
    }

    Future<void> keyArrives(Event opens) async {
      client.decryption.keyArrives(room, opens: opens);
      await pumpEventQueue();
    }

    test('turns into the message once its key arrives in the app', () async {
      roomShowing();
      await appStarts();
      expect(notifications.shown, isEmpty);

      await keyArrives(textEvent(body: 'are you around?'));

      expect(notifications.shown.last.lineTexts, ['are you around?']);
      expect(notifications.shown.last.android['onlyAlertOnce'], isTrue);
    });

    test('whose key came while the app was closed turns into the message as '
        'the app starts', () async {
      roomShowing();
      client.decryption.decrypted.add(textEvent(body: 'are you around?'));

      await appStarts();

      expect(notifications.shown.last.lineTexts, ['are you around?']);
    });

    test('one another engine leaves after the app started is taken over '
        'once the app has synced', () async {
      roomShowing();
      await appStartsWithNoLine();
      await anotherEngineLeavesALine();
      client.decryption.decrypted.add(textEvent(body: 'are you around?'));

      client.onSync.add(SyncUpdate(nextBatch: 's1'));
      await pumpEventQueue();

      expect(notifications.shown.last.lineTexts, ['are you around?']);
    });

    test('a local update before the first sync leaves the take-over to that '
        'sync', () async {
      roomShowing();
      await appStartsWithNoLine();
      client.onSync.add(SyncUpdate(nextBatch: ''));
      await pumpEventQueue();
      await anotherEngineLeavesALine();
      client.decryption.decrypted.add(textEvent(body: 'are you around?'));

      client.onSync.add(SyncUpdate(nextBatch: 's1'));
      await pumpEventQueue();

      expect(notifications.shown, isNotEmpty);
      expect(notifications.shown.last.lineTexts, ['are you around?']);
    });

    test('one another engine leaves after the app started is taken over '
        'once the app comes back to the front', () async {
      final binding = TestWidgetsFlutterBinding.instance;
      void moveThrough(List<AppLifecycleState> states) {
        for (final state in states) {
          binding.handleAppLifecycleStateChanged(state);
        }
      }

      moveThrough([AppLifecycleState.resumed]);
      roomShowing();
      await appStartsWithNoLine();
      moveThrough([
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      await anotherEngineLeavesALine();
      client.decryption.decrypted.add(textEvent(body: 'are you around?'));

      moveThrough([
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      await pumpEventQueue();

      expect(notifications.shown.last.lineTexts, ['are you around?']);
    });

    test('several lines whose keys came are upgraded a quarter second apart, '
        'so Android drops none of the updates', () async {
      roomShowing();
      final database = client.database as StoredMembersFakeDatabaseApi;
      for (final eventId in [r'$1', r'$2', r'$3']) {
        database.events.add(
          lockedTestEvent(room, eventId: eventId, senderId: '@a:x'),
        );
        client.decryption.decrypted.add(
          buildTestEvent(
            room,
            eventId: eventId,
            senderId: '@a:x',
            content: {'msgtype': MessageTypes.Text, 'body': 'line $eventId'},
          ),
        );
      }
      container.dispose();
      await anotherEngineLeavesALine([r'$1', r'$2', r'$3']);
      final time = FakeAsync();
      time.run((_) => unawaited(startNotifier()));

      await time.advance(const Duration(milliseconds: 1));
      final first = notifications.shown.length;
      expect(first, greaterThan(0));
      await time.advance(const Duration(milliseconds: 248));
      expect(notifications.shown, hasLength(first));
      await time.advance(const Duration(milliseconds: 2));
      expect(notifications.shown, hasLength(first + 1));
      await time.advance(const Duration(milliseconds: 250));

      expect(notifications.shown, hasLength(first + 2));
      expect(notifications.shown.last.lineTexts, [
        r'line $1',
        r'line $2',
        r'line $3',
      ]);
    });

    test(
      'the user swiped away stays gone, even once its key arrives',
      () async {
        await appStarts();

        await keyArrives(textEvent(body: 'are you around?'));

        expect(notifications.shown, isEmpty);
      },
    );

    test('whose message needs no notification is taken back once it '
        'opens', () async {
      roomShowing();
      await appStarts();

      await keyArrives(textEvent(senderId: '@me:x'));

      expect(
        notifications.cancelled,
        contains(messageNotificationIdFor(room.id)),
      );
    });
  });

  group('a message whose key has not arrived yet', () {
    Event locked({String senderId = '@a:x'}) =>
        lockedTestEvent(room, eventId: r'$1', senderId: senderId);

    Future<void> keyArrives({
      Event? opens,
      String sessionId = 'session',
    }) async {
      client.decryption.keyArrives(room, opens: opens, sessionId: sessionId);
      await pumpEventQueue();
    }

    Room joinedDm() {
      final dm = buildTestRoom(client, id: '!dm:x', partial: true);
      client.rooms.add(dm);
      client.accountData['m.direct'] = BasicEvent(
        type: 'm.direct',
        content: {
          '@test2:x': ['!dm:x'],
        },
      );
      return dm;
    }

    Event edit() => buildTestEvent(
      room,
      eventId: r'$1',
      senderId: '@a:x',
      content: {
        'msgtype': MessageTypes.Text,
        'body': '* fixed',
        'm.relates_to': {'rel_type': 'm.replace', 'event_id': r'$0'},
      },
    );

    test('in a chat, is named after the partner as stored, not their '
        'username', () async {
      final dm = joinedDm();
      (client.database as StoredMembersFakeDatabaseApi)
              .displayNames['@test2:x'] =
          'George';

      await deliver(lockedTestEvent(dm, eventId: r'$dm', senderId: '@test2:x'));

      expect(notifications.single.title, 'George');
      expect(notifications.single.lineTexts, ['New message']);
    });

    test('a key that lands while its line is still being prepared still '
        'turns that line into the message', () async {
      final dm = joinedDm();
      final lookup = Completer<void>();
      (client.database as StoredMembersFakeDatabaseApi).heldLookups =
          lookup.future;
      notifications.active = [
        {
          'id': messageNotificationIdFor(dm.id),
          'channelId': 'direct_messages',
          'payload': '',
        },
      ];
      await deliver(lockedTestEvent(dm, eventId: r'$dm', senderId: '@test2:x'));

      client.decryption.keyArrives(
        dm,
        opens: buildTestEvent(
          dm,
          eventId: r'$dm',
          senderId: '@test2:x',
          content: {'msgtype': MessageTypes.Text, 'body': 'are you around?'},
        ),
      );
      await pumpEventQueue();
      lookup.complete();
      await pumpEventQueue();

      expect(notifications.shown.last.lineTexts, ['are you around?']);
    });

    test('a key that lands while another line in its chat posts survives a '
        'sync landing meanwhile', () async {
      final dm = joinedDm();
      notifications.active = [
        {
          'id': messageNotificationIdFor(dm.id),
          'channelId': 'direct_messages',
          'payload': '',
        },
      ];
      await deliver(lockedTestEvent(dm, eventId: r'$1', senderId: '@test2:x'));
      final lookup = Completer<void>();
      (client.database as StoredMembersFakeDatabaseApi).heldLookups =
          lookup.future;
      await deliver(
        lockedTestEvent(
          dm,
          eventId: r'$2',
          senderId: '@test2:x',
          sessionId: 'another',
        ),
      );

      client.decryption.keyArrives(
        dm,
        opens: buildTestEvent(
          dm,
          eventId: r'$1',
          senderId: '@test2:x',
          content: {'msgtype': MessageTypes.Text, 'body': 'are you around?'},
        ),
      );
      await pumpEventQueue();
      client.onSync.add(SyncUpdate(nextBatch: 's2'));
      await pumpEventQueue();
      lookup.complete();
      await pumpEventQueue();

      expect(notifications.shown.last.lineTexts, contains('are you around?'));
    });

    test('a key that lands before its line is ready survives a sync landing '
        'while that line posts', () async {
      final dm = joinedDm();
      notifications.active = [
        {
          'id': messageNotificationIdFor(dm.id),
          'channelId': 'direct_messages',
          'payload': '',
        },
      ];
      final lookup = Completer<void>();
      final shows = Completer<void>();
      (client.database as StoredMembersFakeDatabaseApi).heldLookups =
          lookup.future;
      await deliver(lockedTestEvent(dm, eventId: r'$1', senderId: '@test2:x'));

      client.decryption.keyArrives(
        dm,
        opens: buildTestEvent(
          dm,
          eventId: r'$1',
          senderId: '@test2:x',
          content: {'msgtype': MessageTypes.Text, 'body': 'are you around?'},
        ),
      );
      await pumpEventQueue();
      notifications.heldShows = shows.future;
      lookup.complete();
      await pumpEventQueue();
      client.onSync.add(SyncUpdate(nextBatch: 's2'));
      await pumpEventQueue();
      notifications.heldShows = null;
      shows.complete();
      await pumpEventQueue(times: 200);

      expect(notifications.shown.last.lineTexts, ['are you around?']);
    });

    test('still shows, as "New message" in its room', () async {
      await deliver(locked());

      expect(notifications.single.lineTexts, ['New message']);
    });

    test('once its key arrives, the message takes that line\'s place without '
        'alerting again', () async {
      await deliver(locked());
      notifications.active = [
        {
          'id': messageNotificationIdFor(room.id),
          'channelId': 'direct_messages',
          'payload': '',
        },
      ];
      await keyArrives(opens: textEvent(body: 'are you around?'));

      final refined = notifications.shown.last;
      expect(refined.id, messageNotificationIdFor(room.id));
      expect(refined.lineTexts, ['are you around?']);
      expect(refined.android['onlyAlertOnce'], isTrue);
    });

    test('a key for another conversation leaves it waiting', () async {
      await deliver(locked());

      await keyArrives(
        opens: textEvent(body: 'are you around?'),
        sessionId: 'another',
      );

      expect(client.decryption.decrypted, hasLength(1));
      expect(notifications.shown, hasLength(1));
    });

    test('a message that turns out to need no notification takes the line '
        'down', () async {
      await deliver(locked());
      roomShowing();
      await keyArrives(opens: edit());

      expect(notifications.cancelled, [messageNotificationIdFor(room.id)]);
    });

    test('is not waited on once its room is read', () async {
      await deliver(locked());
      client.onSync.add(
        SyncUpdate(
          nextBatch: 's2',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                unreadNotifications: UnreadNotificationCounts(
                  notificationCount: 0,
                ),
              ),
            },
          ),
        ),
      );
      await pumpEventQueue();

      await keyArrives(opens: textEvent(body: 'are you around?'));

      expect(notifications.shown, hasLength(1));
    });

    group('while a call rings in its room', () {
      RingingCallInfo ringFrom(UserId callerId) => (
        roomId: room.id,
        callId: 'call1',
        callerId: callerId,
        isVideo: false,
      );

      test(
        'from the caller, shows no "New message": the ring says it',
        () async {
          ring.rings.add(ringFrom(const UserId('@a:x')));

          await deliver(locked());

          expect(notifications.shown, isEmpty);
        },
      );

      test('from someone else, still shows "New message"', () async {
        ring.rings.add(ringFrom(const UserId('@b:x')));

        await deliver(locked());

        expect(notifications.single.lineTexts, ['New message']);
      });

      test(
        'a ring that starts while the line posts takes the line back',
        () async {
          ring.rings.addAll([null, ringFrom(const UserId('@a:x'))]);
          roomShowing();

          await deliver(locked());

          expect(notifications.cancelled, [messageNotificationIdFor(room.id)]);
        },
      );

      test(
        'from the caller, still notifies once its key shows a message',
        () async {
          ring.rings.add(ringFrom(const UserId('@a:x')));
          await deliver(locked());

          await keyArrives(opens: textEvent(body: 'are you around?'));

          expect(notifications.single.lineTexts, ['are you around?']);
        },
      );
    });

    test('is not shown when you sent it yourself', () async {
      await deliver(locked(senderId: '@me:x'));

      await keyArrives(opens: textEvent(senderId: '@me:x'));

      expect(notifications.shown, isEmpty);
    });

    group('on an iPhone, where the extension presents out of front', () {
      void inFront(bool front) =>
          TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
            front ? AppLifecycleState.resumed : AppLifecycleState.paused,
          );

      void stillShowing() => notifications.active = [
        {'id': messageNotificationIdFor(room.id), 'payload': ''},
      ];

      setUp(() {
        ambientCapabilities = iosCapabilities;
        notifications = installFakeLocalNotifications(
          platform: TargetPlatform.iOS,
        );
        installFakeCallsChannel();
        recordMethodChannel(
          'zuno/nse',
          reply: (call) => call.method == 'threadKey' ? 'tok' : null,
        );
        addTearDown(OpaqueThreadIds.instance.reset);
        addTearDown(() => inFront(true));
      });

      test('a line Zuno posted in front takes the message silently when the '
          'key arrives after Zuno left the front', () async {
        inFront(true);
        await deliver(locked());
        stillShowing();
        inFront(false);

        await keyArrives(opens: textEvent(body: 'are you around?'));

        expect(notifications.shown, hasLength(2));
        final refined = notifications.shown.last;
        expect(refined.id, messageNotificationIdFor(room.id));
        expect(refined.body, contains('are you around?'));
        expect(refined.android['presentAlert'], isFalse);
        expect(notifications.cancelled, isEmpty);
      });

      test('a message that turns out to need no notification still takes '
          'that line down', () async {
        inFront(true);
        await deliver(locked());
        stillShowing();
        inFront(false);
        await keyArrives(opens: edit());

        expect(notifications.shown, hasLength(1));
        expect(notifications.cancelled, [messageNotificationIdFor(room.id)]);
      });

      test('a line the user already cleared is not brought back', () async {
        inFront(true);
        await deliver(locked());
        inFront(false);
        await keyArrives(opens: textEvent(body: 'are you around?'));

        expect(notifications.shown, hasLength(1));
      });

      test('a message the extension already showed is not shown again when '
          'Zuno comes to the front', () async {
        recordMethodChannel(
          'zuno/nse',
          reply: (call) => switch (call.method) {
            'threadKey' => 'tok',
            'shownByExtension' => [true],
            _ => null,
          },
        );
        inFront(true);

        await deliver(textEvent(body: 'are you around?'));

        expect(notifications.shown, isEmpty);
      });

      test('a message the extension claimed is shown once Zuno learns it hid '
          'that alert in front', () async {
        var claimed = true;
        recordMethodChannel(
          'zuno/nse',
          reply: (call) => switch (call.method) {
            'threadKey' => 'tok',
            'shownByExtension' => [claimed],
            _ => null,
          },
        );
        inFront(true);
        await deliver(textEvent(body: 'are you around?'));
        expect(notifications.shown, isEmpty);

        claimed = false;
        await callFromNative(
          const MethodChannel('zuno/nse'),
          'alertHiddenInFront',
        );
        await pumpEventQueue();

        expect(notifications.shown, hasLength(1));
        expect(notifications.shown.single.body, contains('are you around?'));
      });

      test('a message the extension did not show is shown in front', () async {
        inFront(true);

        await deliver(textEvent(body: 'are you around?'));

        expect(notifications.shown, hasLength(1));
      });

      test('a message that arrived out of front is left to the extension when '
          'its key arrives', () async {
        inFront(false);
        await deliver(locked());
        await keyArrives(opens: textEvent(body: 'are you around?'));

        expect(notifications.shown, isEmpty);
      });
    });
  });

  group('read elsewhere', () {
    late int roomNotificationId;

    setUp(() => roomNotificationId = messageNotificationIdFor(room.id));

    Future<void> syncWithCount(int count) async {
      client.onSync.add(
        SyncUpdate(
          nextBatch: 's2',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                unreadNotifications: UnreadNotificationCounts(
                  notificationCount: count,
                ),
              ),
            },
          ),
        ),
      );
      await pumpEventQueue();
    }

    void showRoomNotification() {
      notifications.active = [
        {
          'id': roomNotificationId,
          'channelId': 'direct_messages',
          'payload': '',
        },
      ];
    }

    test('takes the room notification down once a sync says nothing is '
        'unread there', () async {
      await deliver(textEvent(body: 'hi'));
      showRoomNotification();

      await syncWithCount(0);

      expect(notifications.cancelled, contains(roomNotificationId));
    });

    test('leaves the room alone while it still has unread messages', () async {
      await deliver(textEvent(body: 'hi'));
      showRoomNotification();

      await syncWithCount(2);

      expect(notifications.cancelled, isEmpty);
    });

    test('a room read elsewhere is taken down after the post of that same '
        'sync lands, never before it', () async {
      final gate = Completer<void>();
      NotificationAvatarCache.instance = NotificationAvatarCache(
        directory: () async {
          await gate.future;
          throw const FileSystemException('held');
        },
      );
      addTearDown(
        () => NotificationAvatarCache.instance = NotificationAvatarCache(),
      );
      await syncRoom(
        room,
        state: [
          User(
            const UserId('@a:x'),
            membership: 'join',
            displayName: 'Alice',
            avatarUrl: 'mxc://x/alice',
            room: room,
          ),
        ],
      );
      showRoomNotification();

      client.onTimelineEvent.add(textEvent(body: 'read on the laptop'));
      await syncWithCount(0);
      gate.complete();
      await pumpEventQueue();

      final methods = notifications.methods;
      expect(methods, contains('show'));
      expect(
        methods.lastIndexOf('cancel'),
        greaterThan(methods.lastIndexOf('show')),
      );
    });

    group('with Apple push', () {
      const channel = MethodChannel('zuno/apns');
      TestDefaultBinaryMessenger messenger() =>
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      late List<MethodCall> apnsCalls;
      late List<int> cancelledWhenAppleWasAsked;

      setUp(() {
        apnsCalls = [];
        cancelledWhenAppleWasAsked = [];
        messenger().setMockMethodCallHandler(channel, (call) async {
          apnsCalls.add(call);
          cancelledWhenAppleWasAsked = [...notifications.cancelled];
          return 1;
        });
        addTearDown(() => messenger().setMockMethodCallHandler(channel, null));
      });

      test(
        'a read room also loses the alerts Apple delivered for it',
        () async {
          ambientCapabilities = iosCapabilities;

          await syncWithCount(0);

          expect(apnsCalls.single.method, 'removeDelivered');
          expect(apnsCalls.single.arguments, {
            'roomIds': [room.id],
          });
        },
      );

      test('a room with unread messages keeps its alerts', () async {
        ambientCapabilities = iosCapabilities;

        await syncWithCount(2);

        expect(apnsCalls, isEmpty);
      });

      test('Android never asks for Apple alerts to be removed', () async {
        ambientCapabilities = androidCapabilities;

        await syncWithCount(0);

        expect(apnsCalls, isEmpty);
      });

      test('the local notification comes down after Apple was asked, never '
          'before', () async {
        ambientCapabilities = iosCapabilities;
        showRoomNotification();

        await syncWithCount(0);

        expect(apnsCalls.single.method, 'removeDelivered');
        expect(notifications.cancelled, contains(roomNotificationId));
        expect(cancelledWhenAppleWasAsked, isEmpty);
      });

      test('the local notification still comes down when Apple cannot remove '
          'its alerts', () async {
        ambientCapabilities = iosCapabilities;
        messenger().setMockMethodCallHandler(channel, (call) async {
          apnsCalls.add(call);
          throw PlatformException(code: 'unavailable');
        });
        showRoomNotification();

        await syncWithCount(0);

        expect(apnsCalls.single.method, 'removeDelivered');
        expect(notifications.cancelled, contains(roomNotificationId));
      });
    });

    test('does nothing for a room with no notification showing', () async {
      notifications.active = const [];

      await syncWithCount(0);

      expect(notifications.cancelled, isEmpty);
    });
  });
}
