import 'dart:async';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart' hide CallSession;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zuno/core/calls/active_call_provider.dart';
import 'package:zuno/core/calls/matrixrtc/call_session.dart';
import 'package:zuno/core/calls/matrixrtc/call_summary_message.dart';
import 'package:zuno/core/calls/matrixrtc/incoming_call_provider.dart';
import 'package:zuno/core/calls/matrixrtc/resolved_call_ids_provider.dart';
import 'package:zuno/core/calls/matrixrtc/resolved_call_ids_store.dart';
import 'package:zuno/core/calls/models/call_kind.dart';
import 'package:zuno/core/calls/notifications/call_notification_service.dart';
import 'package:zuno/core/calls/notifications/ringing_call_store.dart';
import 'package:zuno/core/calls/platform/incoming_call_presenter.dart';
import 'package:zuno/core/calls/platform/system_ring.dart';
import 'package:zuno/core/matrix/client/matrix_client_provider.dart';
import 'package:zuno/core/matrix/client/zuno_client.dart';
import 'package:zuno/core/matrix/http/sync_request_canceller.dart';
import 'package:zuno/core/matrix/sync/sync_coordinator.dart';
import 'package:zuno/core/notifications/messages/notification_ids.dart';
import 'package:zuno/core/notifications/messages/notification_thread_store.dart';
import 'package:zuno/core/notifications/messages/notified_events_store.dart';
import 'package:zuno/core/notifications/room_invite_notification_provider.dart';
import 'package:zuno/core/notifications/settings/notification_preview.dart';
import 'package:zuno/core/notifications/settings/notify_me.dart';
import 'package:zuno/core/push/handling/incoming_push_handler.dart';
import 'package:zuno/core/settings/app_preferences_provider.dart';

import '../../../helpers/caught_reports.dart';
import '../../../helpers/fake_call_connection.dart';
import '../../../helpers/fake_call_style_channel.dart';
import '../../../helpers/fake_encryption.dart';
import '../../../helpers/fake_local_notifications.dart';
import '../../../helpers/fake_matrix.dart';
import '../../../helpers/hybrid_fake_async.dart';
import '../../../helpers/noop_incoming_call_presenter.dart';
import '../../../helpers/notifying_client.dart';

class _ScriptedClient extends ZunoClient with TestDecryption {
  _ScriptedClient() : super('test', database: StoredMembersFakeDatabaseApi());

  Event? resolved;
  final events = <String, Event>{};
  Object? throws;
  Completer<Event?>? delayed;
  int resolveCalls = 0;

  int pushRuleChecks = 0;
  PushruleEvaluator evaluator = notifyOnMessagesEvaluator();

  bool syncing = false;
  final steps = <String>[];
  final catchUps = <Duration?>[];
  final stores = <bool>[];
  Future<void>? catchUpGate;
  FutureOr<void> Function()? onCaughtUp;
  @override
  FakeRoomDecryption? decryption;

  @override
  bool get syncPending => syncing;

  @override
  Future<void> oneShotSync({Duration? timeout}) async {
    steps.add('sync');
    catchUps.add(timeout);
    await catchUpGate;
    await onCaughtUp?.call();
  }

  @override
  PushruleEvaluator get pushruleEvaluator {
    pushRuleChecks++;
    return evaluator;
  }

  @override
  Future<Event?> getEventByPushNotification(
    PushNotification notification, {
    bool storeInDatabase = true,
    Duration timeoutForServerRequests = const Duration(seconds: 8),
    bool returnNullIfSeen = true,
  }) async {
    resolveCalls++;
    steps.add('fetch');
    stores.add(storeInDatabase);
    final scripted = events[notification.eventId];
    if (scripted != null) return scripted;
    final pending = delayed;
    if (pending != null) return pending.future;
    final failure = throws;
    if (failure != null) throw failure;
    return resolved;
  }
}

Future<void> caughtUp(
  Room room, {
  required Event lastEvent,
  required int unread,
}) => syncRoom(room, timeline: [lastEvent], notificationCount: unread);

Future<String?> storedSender(String roomId) async =>
    (await NotificationThreadStore.instance.read(roomId))
        ?.lines
        .single
        .senderId;

void main() {
  late _ScriptedClient client;
  late Room room;
  late RecordedNotifications notifications;
  late FakeNativeRing callStyle;

  PushNotification push({
    RoomId? roomId = const RoomId('!room:example.org'),
    String eventId = r'$event',
  }) => PushNotification(
    devices: const [],
    eventId: EventId(eventId),
    roomId: roomId,
  );

  Event message({
    String senderId = '@bob:example.org',
    String body = 'hello',
    DateTime? originServerTs,
  }) => buildTestEvent(
    room,
    eventId: r'$event',
    senderId: senderId,
    originServerTs: originServerTs,
    content: {'msgtype': 'm.text', 'body': body},
  );

  Event invitation() => buildTestEvent(
    room,
    eventId: r'$event',
    senderId: '@bob:example.org',
    type: EventTypes.RoomMember,
    stateKey: '@me:example.org',
    content: {'membership': 'invite'},
  );

  Event callInvite({String callId = 'call1', String eventId = r'$event'}) =>
      buildTestEvent(
        room,
        eventId: eventId,
        senderId: '@bob:example.org',
        content: {
          'msgtype': callInviteMsgtype,
          'call_id': callId,
          'kind': 'voice',
        },
      );

  Event callSummary({
    String callId = 'call1',
    required CallSummaryStatus status,
    String eventId = r'$event',
  }) => buildTestEvent(
    room,
    eventId: eventId,
    senderId: '@bob:example.org',
    content: CallSummary(
      callId: callId,
      kind: 'voice',
      status: status,
      durationMs: 12000,
    ).toMessageContent(),
  );

  Future<IncomingPushOutcome> handle({
    NotifyMe notifyMe = NotifyMe.all,
    String eventId = r'$event',
    void Function()? onRinging,
    Completer<void>? appWantsClient,
    DateTime? receivedAt,
  }) => handleIncomingPushNotification(
    client,
    push(eventId: eventId),
    notifyMe: notifyMe,
    onRinging: onRinging,
    appWantsClient: appWantsClient,
    receivedAt: receivedAt,
  );

  Iterable<String> callStyleMethods() => callStyle.calls.map((c) => c.method);

  Future<String?> rememberedCallId() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return readRingingCall(prefs)?.callId;
  }

  Future<Set<String>> resolvedCallIds() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return readResolvedCallIds(prefs);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ringRateLimiter.clear();
    notifications = installFakeLocalNotifications();
    callStyle = installFakeCallStyleChannel();
    installSilentNotificationSideChannels();
    client = _ScriptedClient();
    client.userID = UserId('@me:example.org');
    room = buildTestRoom(client);
    await syncRoom(
      room,
      state: [
        for (final (id, name) in const [
          ('@bob:example.org', 'Bob'),
          ('@me:example.org', 'Me'),
        ])
          User(UserId(id), membership: 'join', displayName: name, room: room),
      ],
    );
  });

  group('when the event cannot be fetched', () {
    test('still notifies, routed to the room the push named', () async {
      client.throws = Exception('no network');

      expect(await handle(), IncomingPushOutcome.message);

      expect(notifications.single.body, 'Tap to open');
      expect(notifications.single.payload, contains('!room:example.org'));
    });

    test('still offers Reply and Mark as read, keyed to the push\'s own '
        'eventId', () async {
      client.throws = Exception('no network');

      expect(await handle(), IncomingPushOutcome.message);

      expect(notifications.single.payload, contains(r'"eventId":"$event"'));
      final actions = (notifications.single.android['actions'] as List)
          .cast<Map>()
          .map((a) => a['id']);
      expect(actions, containsAll(['reply', 'mark_read']));
    });

    test('stays silent when the push names no room to open', () async {
      client.throws = Exception('no network');
      final outcome = await handleIncomingPushNotification(
        client,
        push(roomId: null),
        notifyMe: NotifyMe.all,
      );

      expect(outcome, IncomingPushOutcome.ignored);
      expect(notifications.shown, isEmpty);
    });
  });

  test(
    'stays silent for an event the server says is not worth showing',
    () async {
      client.resolved = null;

      expect(await handle(), IncomingPushOutcome.ignored);
      expect(notifications.shown, isEmpty);
    },
  );

  test('an unresolved push cancels the native notice for its room', () async {
    client.resolved = null;
    final notification = push();
    final conversations = installFakeConversationsChannel(
      noticed: {notification.roomId!: notification.eventId!},
    );

    await handleIncomingPushNotification(
      client,
      notification,
      notifyMe: NotifyMe.all,
    );

    expect(conversations.takenNotices, [
      '${notification.roomId}/${notification.eventId}',
    ]);
    expect(
      notifications.cancelled,
      contains(messageNotificationIdFor(notification.roomId!)),
    );
  });

  test('stays silent for a message in the room the user is looking at, '
      'the same way the sync path does', () async {
    client.resolved = message();

    final outcome = await handleIncomingPushNotification(
      client,
      push(),
      notifyMe: NotifyMe.all,
      currentlyOpenRoomId: room.id,
    );

    expect(outcome, IncomingPushOutcome.ignored);
    expect(notifications.shown, isEmpty);
  });

  group('calls', () {
    test('rings for a fresh invite, and asks for the ring hold', () async {
      client.resolved = callInvite();
      var rang = 0;

      expect(
        await handle(onRinging: () => rang++),
        IncomingPushOutcome.callRinging,
      );
      expect(rang, 1);

      final args = callStyle.lastShow.arguments as Map;
      expect(args['roomId'], '!room:example.org');
      expect(args['callId'], 'call1');
    });

    test('does not ring for a call already resolved on this device', () async {
      final prefs = await SharedPreferences.getInstance();
      await markCallResolvedOnDisk(prefs, 'call1');
      client.resolved = callInvite(callId: 'call1');

      expect(await handle(), IncomingPushOutcome.ignored);
      expect(notifications.shown, isEmpty);
    });

    group('with a call already live in this app', () {
      late ProviderContainer container;

      setUp(() {
        container = ProviderContainer();
        container
            .read(activeCallProvider.notifier)
            .set(
              CallSession.forIncoming(
                connections: FakeCallConnections(),
                room: room,
                callId: 'live',
                kind: CallKind.voice,
              ),
            );
      });
      tearDown(() => container.dispose());

      test('does not ring over it', () async {
        client.resolved = callInvite();

        expect(await handle(), IncomingPushOutcome.ignored);
        expect(callStyleMethods(), isNot(contains('showIncomingCallStyle')));
        expect(notifications.shown, isEmpty);
      });

      test('rings again once that call has ended', () async {
        container.read(activeCallProvider.notifier).set(null);
        client.resolved = callInvite();

        expect(await handle(), IncomingPushOutcome.callRinging);
      });

      test('rings again once the app has gone away', () async {
        container.dispose();
        client.resolved = callInvite();

        expect(await handle(), IncomingPushOutcome.callRinging);
      });
    });

    group('with another call already ringing', () {
      const ringingCallId = 'ringing-call';

      final ringingCall = (
        roomId: RoomId('!room:example.org'),
        callId: ringingCallId,
        callerId: UserId('@bob:example.org'),
        isVideo: false,
      );

      setUp(() => callStyle.ringNatively(ringingCall));

      test('does not ring over it', () async {
        client.resolved = callInvite(callId: 'call1');

        expect(await handle(), IncomingPushOutcome.ignored);
        expect(callStyleMethods(), isNot(contains('showIncomingCallStyle')));
        expect(notifications.shown, isEmpty);
        expect(await rememberedCallId(), ringingCallId);
      });

      test(
        'a push for the call that is ringing does not ring it again',
        () async {
          client.resolved = callInvite(callId: ringingCallId);

          expect(await handle(), IncomingPushOutcome.callRinging);
          expect(callStyleMethods(), isNot(contains('showIncomingCallStyle')));
          expect(await rememberedCallId(), ringingCallId);
        },
      );

      test('a push for the call that is ringing takes down the caller\'s '
          '"New message" lines in that chat', () async {
        client
          ..decryption = FakeRoomDecryption()
          ..resolved = lockedTestEvent(
            room,
            eventId: r'$locked',
            senderId: '@bob:example.org',
          );
        callStyle.ringing = null;
        expect(await handle(eventId: r'$locked'), IncomingPushOutcome.message);
        callStyle.ringing = ringingCall;
        notifications.active = [
          {
            'id': messageNotificationIdFor(room.id),
            'channelId': 'group_messages',
            'payload': '',
          },
        ];
        client.resolved = callInvite(callId: ringingCallId);

        expect(await handle(), IncomingPushOutcome.callRinging);

        expect(
          notifications.cancelled,
          contains(messageNotificationIdFor(room.id)),
        );
      });

      test('rings once that call is over, though its notification is still '
          'up', () async {
        await markCallResolvedOnDisk(
          await SharedPreferences.getInstance(),
          ringingCallId,
        );
        client.resolved = callInvite(callId: 'call1');

        expect(await handle(), IncomingPushOutcome.callRinging);
        expect((callStyle.lastShow.arguments as Map)['callId'], 'call1');
        expect(await rememberedCallId(), 'call1');
      });

      test('a call dialled again while the summary of that call waits out '
          'its ring grace still rings, and the summary leaves the new ring '
          'up', () async {
        client.events.addAll({
          r'$summary': callSummary(
            callId: ringingCallId,
            status: CallSummaryStatus.ended,
            eventId: r'$summary',
          ),
          r'$redial': callInvite(callId: 'call1', eventId: r'$redial'),
        });
        final time = FakeAsync();
        IncomingPushOutcome? summaryOutcome;
        time.run((_) {
          handle(eventId: r'$summary').then((o) => summaryOutcome = o);
        });
        await time.settle();

        expect(
          await handle(eventId: r'$redial'),
          IncomingPushOutcome.callRinging,
        );
        expect((callStyle.lastShow.arguments as Map)['callId'], 'call1');
        callStyle.clear();

        await time.advance(const Duration(seconds: 3));
        expect(summaryOutcome, IncomingPushOutcome.ignored);
        expect(callStyle.ringing?.callId, 'call1');
        expect(await rememberedCallId(), 'call1');
      });

      test('rings once it no longer rings, though it is still '
          'remembered', () async {
        callStyle.ringing = null;
        client.resolved = callInvite(callId: 'call1');

        expect(await handle(), IncomingPushOutcome.callRinging);
        expect((callStyle.lastShow.arguments as Map)['callId'], 'call1');
        expect(await rememberedCallId(), 'call1');
      });

      test('a summary for a different call leaves it ringing, but still '
          'remembers that call is over', () async {
        client.resolved = callSummary(
          callId: 'call1',
          status: CallSummaryStatus.ended,
        );

        expect(await handle(), IncomingPushOutcome.ignored);
        expect(callStyle.ringing?.callId, ringingCallId);
        expect(await rememberedCallId(), ringingCallId);
        expect(await resolvedCallIds(), contains('call1'));
        expect(await resolvedCallIds(), isNot(contains(ringingCallId)));
      });
    });

    test('a summary cancels the ring and remembers the call is over', () async {
      client.resolved = callSummary(status: CallSummaryStatus.ended);

      expect(await handle(), IncomingPushOutcome.ignored);

      expect(callStyleMethods(), contains('cancelIncomingCallStyle'));
      expect(await resolvedCallIds(), contains('call1'));
    });

    test('a summary for a call that just rang marks it over at once, but '
        'takes its ring down only after the grace', () async {
      await callStyle.rememberRang((
        roomId: room.id,
        callId: 'call1',
        callerId: UserId('@bob:example.org'),
        isVideo: false,
      ));
      client.resolved = callSummary(status: CallSummaryStatus.ended);
      final time = FakeAsync();
      IncomingPushOutcome? outcome;
      time.run((_) {
        handle().then((o) => outcome = o);
      });

      await time.settle();
      expect(await resolvedCallIds(), contains('call1'));
      await time.advance(const Duration(seconds: 2));
      expect(
        callStyleMethods(),
        isNot(contains('cancelIncomingCallStyle')),
        reason: 'the ring just posted is still within its grace window',
      );

      await time.advance(const Duration(seconds: 1));
      expect(outcome, IncomingPushOutcome.ignored);
      expect(
        callStyleMethods(),
        contains('cancelIncomingCallStyle'),
        reason: 'the summary must still take the ring down eventually',
      );
    });

    test(
      'a call that just ended in front of the user is not announced',
      () async {
        client.resolved = callSummary(status: CallSummaryStatus.ended);

        expect(await handle(), IncomingPushOutcome.ignored);
        expect(notifications.shown, isEmpty);
      },
    );

    test(
      'an ended call is dropped before the message filter is consulted',
      () async {
        client.resolved = callSummary(status: CallSummaryStatus.ended);

        expect(await handle(), IncomingPushOutcome.ignored);
        expect(client.pushRuleChecks, 0);
      },
    );

    test('a declined call is not announced either', () async {
      client.resolved = callSummary(status: CallSummaryStatus.declined);

      expect(await handle(), IncomingPushOutcome.ignored);
      expect(notifications.shown, isEmpty);
    });

    test('a missed call is announced', () async {
      client.resolved = callSummary(status: CallSummaryStatus.missed);

      expect(await handle(), IncomingPushOutcome.message);
      expect(notifications.single.body, contains('Missed'));
    });
  });

  group('messages', () {
    test('notifies for someone else\'s message', () async {
      client.resolved = message(body: 'are you around?');

      expect(await handle(), IncomingPushOutcome.message);

      expect(notifications.single.body, 'Bob: are you around?');
      expect(notifications.single.id, isNot(ringNotificationId));
    });

    test(
      'attaches Reply and Mark as read, keyed to the resolved event',
      () async {
        client.resolved = message(body: 'are you around?');

        expect(await handle(), IncomingPushOutcome.message);

        expect(notifications.single.payload, contains(r'"eventId":"$event"'));
        final actions = (notifications.single.android['actions'] as List)
            .cast<Map>()
            .map((a) => a['id']);
        expect(actions, containsAll(['reply', 'mark_read']));
      },
    );

    test('shows a plain message quietly when set to mentions only', () async {
      client.resolved = message();

      expect(
        await handle(notifyMe: NotifyMe.mentionsOnly),
        IncomingPushOutcome.message,
      );
      expect(notifications.single.android['channelId'], 'quiet_messages');
    });

    group('with push rules this device cached', () {
      test('notifies despite a mute-all rule, since the server sent the push '
          'after the rule changed', () async {
        client.evaluator = notifyOnMessagesEvaluator(
          override: [
            PushRule(
              ruleId: '.m.rule.master',
              default$: true,
              enabled: true,
              conditions: [],
              actions: [],
            ),
          ],
        );
        client.resolved = message(body: 'are you around?');

        expect(await handle(), IncomingPushOutcome.message);
        expect(notifications.single.body, 'Bob: are you around?');
      });

      test('stays silent for a muted chat', () async {
        client.evaluator = notifyOnMessagesEvaluator(
          override: [
            PushRule(
              ruleId: room.id.toString(),
              default$: false,
              enabled: true,
              conditions: [
                PushCondition(
                  kind: 'event_match',
                  key: 'room_id',
                  pattern: room.id.toString(),
                ),
              ],
              actions: [],
            ),
          ],
        );
        client.resolved = message();

        expect(await handle(), IncomingPushOutcome.ignored);
        expect(notifications.shown, isEmpty);
      });
    });
  });

  group('at the preview level', () {
    void choose(NotificationPreview level) =>
        SharedPreferences.setMockInitialValues({
          notificationPreviewKey: level.name,
        });

    test('Name only names the sender but keeps the text off', () async {
      choose(NotificationPreview.nameOnly);
      client.resolved = message(body: 'are you around?');

      expect(await handle(), IncomingPushOutcome.message);

      expect(notifications.single.body, 'Bob: New message');
      expect(notifications.single.android['actions'], isNull);
    });

    test('Name only still says a call was missed', () async {
      choose(NotificationPreview.nameOnly);
      client.resolved = callSummary(status: CallSummaryStatus.missed);

      expect(await handle(), IncomingPushOutcome.message);

      expect(notifications.single.body, contains('Missed'));
    });

    test('Name only leaves an invitation and a verification request as they '
        'are, since they carry no message', () async {
      choose(NotificationPreview.nameOnly);
      client.resolved = invitation();
      await handle();
      expect(notifications.single.body, 'Invited you to chat');

      notifications.clear();
      client.resolved = buildTestEvent(
        room,
        eventId: r'$verify',
        senderId: '@bob:example.org',
        content: {
          'msgtype': 'm.key.verification.request',
          'body': 'Bob is requesting to verify your key',
          'to': '@me:example.org',
          'from_device': 'BOBDEVICE',
          'methods': ['m.sas.v1'],
        },
      );
      await handle(eventId: r'$verify');
      expect(notifications.single.title, 'Bob');
      expect(notifications.single.body, 'Wants to verify you');
    });

    test('Nothing shows only that something arrived, for a message, an '
        'invitation and a push that cannot be fetched', () async {
      for (final resolve in <void Function()>[
        () => client.resolved = message(body: 'are you around?'),
        () => client.resolved = invitation(),
        () => client.throws = Exception('no network'),
      ]) {
        choose(NotificationPreview.nothing);
        notifications.clear();
        resolve();

        await handle();

        expect(notifications.single.title, 'Zuno');
        expect(notifications.single.body, 'New message');
        expect(notifications.single.android['largeIcon'], isNull);
        expect(notifications.single.android['shortcutId'], isNull);
      }
    });
  });

  group('an in-room verification request', () {
    Event request({
      String senderId = '@bob:example.org',
      String to = '@me:example.org',
    }) => buildTestEvent(
      room,
      eventId: r'$event',
      senderId: senderId,
      content: {
        'msgtype': 'm.key.verification.request',
        'body': 'Bob is requesting to verify your key',
        'to': to,
        'from_device': 'BOBDEVICE',
        'methods': ['m.sas.v1'],
      },
    );

    test(
      'from someone else is shown, since nothing else would tell you',
      () async {
        client.resolved = request();

        expect(await handle(), IncomingPushOutcome.message);
        expect(notifications.single.title, 'Bob');
        expect(notifications.single.body, 'Wants to verify you');
      },
    );

    test('alerts even when set to mentions only', () async {
      client.resolved = request();

      await handle(notifyMe: NotifyMe.mentionsOnly);

      expect(
        notifications.single.android['channelId'],
        isNot('quiet_messages'),
      );
    });

    test(
      'stays silent when you sent it or it is meant for someone else',
      () async {
        client.resolved = request(senderId: '@me:example.org');
        expect(await handle(), IncomingPushOutcome.ignored);

        client.resolved = request(to: '@carol:example.org');
        expect(await handle(), IncomingPushOutcome.ignored);

        expect(notifications.shown, isEmpty);
      },
    );
  });

  group('an event that stays undecryptable', () {
    Event undecryptable({String senderId = '@bob:example.org'}) =>
        lockedTestEvent(room, eventId: r'$event', senderId: senderId);

    test('keeps a routable "New message" instead of going silent', () async {
      client.resolved = undecryptable();

      expect(await handle(), IncomingPushOutcome.message);
      expect(notifications.single.body, 'Tap to open');
      expect(notifications.single.payload, contains('!room:example.org'));
    });

    test('is quiet when set to mentions only', () async {
      client.resolved = undecryptable();

      expect(
        await handle(notifyMe: NotifyMe.mentionsOnly),
        IncomingPushOutcome.message,
      );
      expect(notifications.single.android['channelId'], 'quiet_messages');
    });

    test('stays silent when you sent it yourself', () async {
      client.resolved = undecryptable(senderId: '@me:example.org');

      expect(await handle(), IncomingPushOutcome.ignored);
      expect(notifications.shown, isEmpty);
    });

    test('names its sender on its line, so a ring from them can take it '
        'down', () async {
      client.resolved = undecryptable();

      await handle();

      expect(await storedSender(room.id), '@bob:example.org');
    });
  });

  group('an event not decrypted yet, from the caller of a call ringing in '
      'its room', () {
    setUp(() async {
      client.decryption = FakeRoomDecryption();
      await callStyle.ringNatively((
        roomId: room.id,
        callId: 'call1',
        callerId: UserId('@bob:example.org'),
        isVideo: false,
      ));
    });

    test('is the invite the ring already shows, so it posts nothing', () async {
      client.resolved = lockedTestEvent(
        room,
        eventId: r'$event',
        senderId: '@bob:example.org',
      );

      expect(await handle(), IncomingPushOutcome.ignored);
      expect(notifications.shown, isEmpty);
    });

    test('whose caller starts ringing while its line posts takes the line '
        'back', () async {
      notifications.active = [
        {
          'id': messageNotificationIdFor(room.id),
          'channelId': 'group_messages',
          'payload': '',
        },
      ];
      client.resolved = lockedTestEvent(
        room,
        eventId: r'$event',
        senderId: '@bob:example.org',
      );
      final ring = _RingStartsMidPost()
        ..answers.addAll([
          null,
          (
            roomId: room.id,
            callId: 'call1',
            callerId: UserId('@bob:example.org'),
            isVideo: false,
          ),
        ]);

      final outcome = await handleIncomingPushNotification(
        client,
        push(),
        notifyMe: NotifyMe.all,
        incomingCallPresenter: ring,
      );

      expect(outcome, IncomingPushOutcome.ignored);
      expect(
        notifications.cancelled,
        contains(messageNotificationIdFor(room.id)),
      );
    });

    test('from someone else still shows "New message"', () async {
      client.resolved = lockedTestEvent(
        room,
        eventId: r'$event',
        senderId: '@carol:example.org',
      );

      expect(await handle(), IncomingPushOutcome.message);
      expect(notifications.single.lineTexts, ['New message']);
    });
  });

  group('an event not decrypted yet, while a sync is in flight', () {
    late FakeRoomDecryption decryption;
    late Completer<void> sync;
    late Completer<void> appWantsClient;
    late int rang;

    setUp(() {
      decryption = client.decryption = FakeRoomDecryption();
      client
        ..resolved = lockedTestEvent(
          room,
          eventId: r'$event',
          senderId: '@bob:example.org',
        )
        ..syncing = true;
      sync = Completer<void>();
      client.catchUpGate = sync.future;
      appWantsClient = Completer<void>();
      rang = 0;
    });

    Future<IncomingPushOutcome> handleLocked({DateTime? receivedAt}) => handle(
      onRinging: () => rang++,
      appWantsClient: appWantsClient,
      receivedAt: receivedAt,
    );

    test('waits for that sync and shows the message it opens, never "New '
        'message"', () async {
      final outcome = handleLocked();
      await pumpEventQueue();
      expect(notifications.shown, isEmpty);

      decryption.decrypted.add(message(body: 'hello'));
      sync.complete();

      expect(await outcome, IncomingPushOutcome.message);
      expect(notifications.single.lineTexts, ['hello']);
    });

    test('rings and asks for the ring hold when that sync opens a call '
        'invite', () async {
      final outcome = handleLocked();
      decryption.decrypted.add(callInvite());
      sync.complete();

      expect(await outcome, IncomingPushOutcome.callRinging);
      expect((callStyle.lastShow.arguments as Map)['callId'], 'call1');
      expect(rang, 1);
      expect(notifications.shown, isEmpty);
    });

    test('syncs once more when the first sync ends without the key', () async {
      client.onCaughtUp = () {
        if (client.catchUps.length == 2) {
          decryption.decrypted.add(message(body: 'hello'));
        }
      };
      sync.complete();

      expect(await handleLocked(), IncomingPushOutcome.message);
      expect(notifications.single.lineTexts, ['hello']);
      expect(client.catchUps, hasLength(2));
    });

    test('shows "New message" after two syncs without the key, and syncs no '
        'more', () async {
      sync.complete();

      expect(await handleLocked(), IncomingPushOutcome.message);
      expect(notifications.single.lineTexts, ['New message']);
      expect(client.catchUps, hasLength(2));
    });

    test('shows "New message" 10 s after the push arrived, though the sync '
        'is still running', () async {
      final time = FakeAsync();
      IncomingPushOutcome? outcome;
      time.run((_) => handleLocked().then((o) => outcome = o));

      await time.advance(const Duration(seconds: 9));
      expect(outcome, isNull);
      expect(notifications.shown, isEmpty);

      await time.advance(const Duration(seconds: 1));
      expect(outcome, IncomingPushOutcome.message);
      expect(notifications.single.lineTexts, ['New message']);
    });

    test('counts those 10 s from when the push arrived, not from when Dart '
        'got it', () async {
      final time = FakeAsync();
      IncomingPushOutcome? outcome;
      time.run(
        (_) => handleLocked(
          receivedAt: clock.now().subtract(const Duration(seconds: 8)),
        ).then((o) => outcome = o),
      );

      await time.advance(const Duration(seconds: 2));

      expect(outcome, IncomingPushOutcome.message);
      expect(notifications.single.lineTexts, ['New message']);
    });

    test('a push that arrived more than 10 s ago shows "New message" at '
        'once, without waiting on any sync', () async {
      final outcome = await handleLocked(
        receivedAt: clock.now().subtract(const Duration(seconds: 11)),
      );

      expect(outcome, IncomingPushOutcome.message);
      expect(notifications.single.lineTexts, ['New message']);
      expect(client.catchUps, isEmpty);
    });

    test('a push that reaches Dart past its 10 s still tries its key once '
        'more, so a key the catch-up already brought opens it', () async {
      decryption.decrypted.add(message(body: 'hello'));

      final outcome = await handleLocked(
        receivedAt: clock.now().subtract(const Duration(seconds: 11)),
      );

      expect(outcome, IncomingPushOutcome.message);
      expect(notifications.single.lineTexts, ['hello']);
      expect(client.catchUps, isEmpty);
    });

    test('a push stamped after now, by a clock that stepped back, still waits '
        'no more than 10 s', () async {
      final time = FakeAsync();
      IncomingPushOutcome? outcome;
      time.run(
        (_) =>
            handleLocked(receivedAt: clock.now().add(const Duration(hours: 1)))
                .then((o) => outcome = o),
      );

      await time.advance(const Duration(seconds: 10));

      expect(outcome, IncomingPushOutcome.message);
      expect(notifications.single.lineTexts, ['New message']);
    });

    test('a push handled after the app asked for the client starts no '
        'sync', () async {
      appWantsClient.complete();

      expect(await handleLocked(), IncomingPushOutcome.message);
      expect(notifications.single.lineTexts, ['New message']);
      expect(client.catchUps, isEmpty);
    });

    test('stops waiting as soon as the app asks for the client, and leaves '
        '"New message" for the app to resolve', () async {
      final outcome = handleLocked();
      await pumpEventQueue();

      appWantsClient.complete();

      expect(await outcome, IncomingPushOutcome.message);
      expect(notifications.single.lineTexts, ['New message']);
      expect(decryption.attempts, 0);
    });

    group('from the caller of the call ringing in its room', () {
      setUp(() async {
        await callStyle.ringNatively((
          roomId: room.id,
          callId: 'call1',
          callerId: UserId('@bob:example.org'),
          isVideo: false,
        ));
      });

      test('still shows the message that sync opens', () async {
        final outcome = handleLocked();
        decryption.decrypted.add(message(body: 'pick up, it is urgent'));
        sync.complete();

        expect(await outcome, IncomingPushOutcome.message);
        expect(notifications.single.lineTexts, ['pick up, it is urgent']);
      });

      test('shows no "New message" when the key does not come', () async {
        sync.complete();

        expect(await handleLocked(), IncomingPushOutcome.ignored);
        expect(notifications.shown, isEmpty);
      });
    });

    test('with no sync in flight, a client the push built starts one that '
        'waits on the server for the time left', () async {
      client.syncing = false;
      final outcome = handleLocked();
      decryption.decrypted.add(message(body: 'hello'));
      sync.complete();

      expect(await outcome, IncomingPushOutcome.message);
      expect(notifications.single.lineTexts, ['hello']);
      expect(client.catchUps.first, greaterThan(const Duration(seconds: 9)));
    });

    test('with no sync in flight, the app\'s client leaves the key to the '
        'app', () async {
      client
        ..syncing = false
        ..syncCoordinator = SyncCoordinator(
          client,
          SyncRequestCanceller(http.Client()),
        );
      addTearDown(() {
        client.syncCoordinator?.dispose();
        client.syncCoordinator = null;
      });

      expect(await handleLocked(), IncomingPushOutcome.message);
      expect(notifications.single.lineTexts, ['New message']);
      expect(client.catchUps.where((wait) => wait != Duration.zero), isEmpty);
    });
  });

  group('slow resolution', () {
    const after = Duration(milliseconds: 30);
    late Completer<Event?> pending;
    late int roomNotificationId;
    late FakeAsync time;
    late Future<IncomingPushOutcome> handling;

    setUp(() {
      pending = Completer<Event?>();
      client.delayed = pending;
      roomNotificationId = messageNotificationIdFor(room.id);
      time = FakeAsync();
    });

    Future<void> handleSlowly() async {
      time.run((_) {
        handling = handleIncomingPushNotification(
          client,
          push(),
          notifyMe: NotifyMe.all,
          placeholderAfter: after,
        );
      });
      await time.advance(after * 3);
    }

    Future<IncomingPushOutcome> outcome() async {
      await time.advance(after);
      return handling;
    }

    test('names a chat placeholder after the partner as stored, not their '
        'username', () async {
      final dm = buildTestRoom(client, id: '!dm:example.org', partial: true);
      client.rooms.add(dm);
      client.accountData['m.direct'] = BasicEvent(
        type: 'm.direct',
        content: {
          '@test2:example.org': ['!dm:example.org'],
        },
      );
      (client.database as StoredMembersFakeDatabaseApi)
              .displayNames['@test2:example.org'] =
          'George';

      time.run((_) {
        handling = handleIncomingPushNotification(
          client,
          push(roomId: RoomId('!dm:example.org')),
          notifyMe: NotifyMe.all,
          placeholderAfter: after,
        );
      });
      await time.advance(after * 3);

      final placeholder = notifications.shown
          .where((n) => n.id == messageNotificationIdFor('!dm:example.org'))
          .single;
      expect(placeholder.title, 'George');
      pending.complete(null);
      await outcome();
    });

    test('a placeholder shown before the event resolved as locked learns '
        'its sender, without alerting again', () async {
      client.decryption = FakeRoomDecryption();
      await handleSlowly();
      expect(await storedSender(room.id), room.id);
      notifications.active = [
        {
          'id': roomNotificationId,
          'channelId': 'group_messages',
          'payload': '',
        },
      ];

      pending.complete(
        lockedTestEvent(room, eventId: r'$event', senderId: '@bob:example.org'),
      );
      expect(await outcome(), IncomingPushOutcome.message);

      expect(await storedSender(room.id), '@bob:example.org');
      expect(notifications.shown.last.android['onlyAlertOnce'], isTrue);
    });

    test(
      'posts a routable placeholder first, then upgrades it in place',
      () async {
        await handleSlowly();

        final placeholder = notifications.shown
            .where((n) => n.id == roomNotificationId)
            .single;
        expect(placeholder.lines.single['text'], 'New message');
        expect(placeholder.payload, contains(room.id));

        notifications.active = [
          {
            'id': roomNotificationId,
            'channelId': 'group_messages',
            'payload': '',
          },
        ];
        pending.complete(message(body: 'hello'));
        expect(await outcome(), IncomingPushOutcome.message);

        final posts = notifications.shown.where(
          (n) => n.id == roomNotificationId,
        );
        expect(posts, hasLength(2));
        expect(posts.last.lineTexts, ['hello']);
        expect(posts.last.android['onlyAlertOnce'], isTrue);
      },
    );

    test(
      'stays silent all through when a native notice already alerted',
      () async {
        installFakeConversationsChannel(noticed: {room.id: r'$event'});
        notifications.active = [
          {
            'id': roomNotificationId,
            'channelId': 'group_messages',
            'payload': '',
          },
        ];

        await handleSlowly();
        pending.complete(message(body: 'hello'));
        expect(await outcome(), IncomingPushOutcome.message);

        final posts = notifications.shown
            .where((n) => n.id == roomNotificationId)
            .toList();
        expect(posts, hasLength(2));
        expect(posts.map((n) => n.android['onlyAlertOnce']), [isTrue, isTrue]);
        expect(posts.last.lineTexts, ['hello']);
      },
    );

    test(
      'retracts the placeholder when the event turns out to be nothing',
      () async {
        await handleSlowly();
        notifications.active = [
          {
            'id': roomNotificationId,
            'channelId': 'group_messages',
            'payload': '',
          },
        ];

        pending.complete(null);
        expect(await outcome(), IncomingPushOutcome.ignored);

        expect(notifications.cancelled, contains(roomNotificationId));
      },
    );

    test('keeps the placeholder standing when the fetch fails', () async {
      await handleSlowly();

      pending.completeError(Exception('offline'));
      expect(await outcome(), IncomingPushOutcome.message);

      expect(notifications.cancelled, isNot(contains(roomNotificationId)));
      expect(
        notifications.shown.where((n) => n.id == roomNotificationId),
        hasLength(1),
      );
    });

    group('reports', () {
      test('a placeholder that cannot be posted as that, not as the '
          'fetch', () async {
        notifications.showError = PlatformException(code: 'blocked');

        final reports = await reportsDuring(() async {
          await handleSlowly();
          pending.complete(message(body: 'hello'));
          expect(await outcome(), IncomingPushOutcome.message);
        });

        expect(reports, ['push placeholder post']);
      });

      test('a fetch that fails after the placeholder went up as the '
          'fetch', () async {
        final reports = await reportsDuring(() async {
          await handleSlowly();
          pending.completeError(StateError('event gone'));
          expect(await outcome(), IncomingPushOutcome.message);
        });

        expect(reports, ['push event fetch']);
      });
    });

    test('a fast fetch never shows a placeholder', () async {
      pending.complete(message(body: 'quick'));

      await handleSlowly();
      expect(await outcome(), IncomingPushOutcome.message);

      final posts = notifications.shown.where(
        (n) => n.id == roomNotificationId,
      );
      expect(posts, hasLength(1));
      expect(posts.single.lines.single['text'], 'quick');
    });
  });

  group('refusal logging', () {
    late List<String> lines;

    setUp(() => lines = recordDebugPrints());

    String refusalLine() =>
        lines.singleWhere((line) => line.contains('not notifying'));

    test('names the branch that dropped it', () async {
      client.resolved = message(senderId: '@me:example.org');

      expect(await handle(), IncomingPushOutcome.ignored);
      expect(refusalLine(), contains('own-message'));
    });

    test('a different cause reads differently', () async {
      client.resolved = message();

      expect(
        await handleIncomingPushNotification(
          client,
          push(),
          notifyMe: NotifyMe.all,
          currentlyOpenRoomId: room.id,
        ),
        IncomingPushOutcome.ignored,
      );
      expect(refusalLine(), contains('room-open'));
      expect(refusalLine(), isNot(contains('own-message')));
    });

    test('says how long ago the message was sent, so a server-side delay '
        'shows up', () async {
      client.resolved = message(
        originServerTs: clock.now().subtract(const Duration(minutes: 7)),
      );

      await handle();

      final resolved = lines.singleWhere((l) => l.contains('resolved'));
      expect(resolved, matches(RegExp(r'sent 4[0-9]{2}s ago')));
    });

    test('says nothing when it did notify', () async {
      client.resolved = message();

      expect(await handle(), IncomingPushOutcome.message);
      expect(lines.where((line) => line.contains('not notifying')), isEmpty);
    });

    test('never writes the message body', () async {
      client.resolved = message(
        senderId: '@me:example.org',
        body: 'the account number is 4471',
      );

      await handle();

      expect(lines, isNot(contains(contains('4471'))));
    });
  });

  test('notifies for a room invitation', () async {
    client.resolved = invitation();

    expect(await handle(), IncomingPushOutcome.message);
    expect(notifications.single.body, 'Invited you to chat');
  });

  test('an invitation posts over the native notice instead of cancelling '
      'it', () async {
    installFakeConversationsChannel(noticed: {room.id: r'$event'});
    notifications.active = [
      {
        'id': messageNotificationIdFor(room.id),
        'channelId': 'direct_messages',
        'payload': '',
      },
    ];
    client.resolved = invitation();

    expect(await handle(), IncomingPushOutcome.message);

    expect(notifications.cancelled, isEmpty);
    expect(notifications.single.body, 'Invited you to chat');
    expect(notifications.single.android['onlyAlertOnce'], isTrue);
  });

  test('the approval of a request to join stays quiet and takes back the '
      'notice its push put up, since Zuno joins by itself', () async {
    SharedPreferences.setMockInitialValues({
      'communities.asked.@me:example.org': [room.id],
    });
    final conversations = installFakeConversationsChannel(
      noticed: {room.id: r'$event'},
    );
    client.resolved = invitation();

    expect(await handle(), IncomingPushOutcome.ignored);
    expect(notifications.shown, isEmpty);
    expect(conversations.takenNotices, ['${room.id}/\$event']);
    expect(notifications.cancelled, [messageNotificationIdFor(room.id)]);
  });

  test('a room invitation gets no Reply/Mark-as-read actions', () async {
    client.resolved = invitation();

    expect(await handle(), IncomingPushOutcome.message);
    expect(notifications.single.android['actions'], anyOf(isNull, isEmpty));
  });

  group('one truth about which calls are over', () {
    late ProviderContainer container;

    setUp(() async {
      final prefs = await SharedPreferences.getInstance();
      container = ProviderContainer(
        overrides: [
          matrixClientProvider.overrideWithValue(client),
          sharedPreferencesProvider.overrideWithValue(prefs),
        ],
      );
      addTearDown(container.dispose);
      container.read(resolvedCallIdsProvider);
    });

    test('a call a push ends reaches the app at once, so sync never rings '
        'it again', () async {
      client.resolved = callSummary(status: CallSummaryStatus.ended);

      await handle();

      expect(container.read(resolvedCallIdsProvider), contains('call1'));
    });

    test('a call the app knows is over does not ring from push, before its '
        'disk write has landed', () async {
      container.read(resolvedCallIdsProvider.notifier).markResolved('call1');
      await (await SharedPreferences.getInstance()).clear();
      client.resolved = callInvite();

      expect(await handle(), IncomingPushOutcome.ignored);
      expect(callStyleMethods(), isNot(contains('showIncomingCallStyle')));
    });
  });

  group('a call the app is already ringing', () {
    test('is not rung again by its push', () async {
      SystemRing.instance.set(roomId: room.id, callId: 'call1');
      client.resolved = callInvite();

      expect(await handle(), IncomingPushOutcome.callRinging);
      expect(callStyleMethods(), isNot(contains('showIncomingCallStyle')));
    });

    test('is never rung over by another call\'s push', () async {
      SystemRing.instance.set(roomId: room.id, callId: 'other');
      client.resolved = callInvite();

      expect(await handle(), IncomingPushOutcome.ignored);
      expect(callStyleMethods(), isNot(contains('showIncomingCallStyle')));
      expect(SystemRing.instance.ringing.value?.callId, 'other');
    });

    test('once over, lets another call\'s push ring', () async {
      SystemRing.instance.set(roomId: room.id, callId: 'other');
      await markCallResolved('other');
      client.resolved = callInvite();

      expect(await handle(), IncomingPushOutcome.callRinging);
      expect((callStyle.lastShow.arguments as Map)['callId'], 'call1');
    });
  });

  test('a ring goes up before the instant notice for its push comes '
      'down', () async {
    final order = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('zuno/call_style'), (
      call,
    ) async {
      if (call.method != 'showIncomingCallStyle') return null;
      order.add('ring');
      return 'shown';
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel('zuno/conversations'),
      (call) async {
        if (call.method != 'takePushNotice') return null;
        order.add('notice');
        return true;
      },
    );
    client.resolved = callInvite();

    expect(await handle(), IncomingPushOutcome.callRinging);

    expect(order, ['ring', 'notice']);
  });

  test('a ring looks up what is already ringing only once', () async {
    final presenter = _CountingAndroidPresenter();
    client.resolved = callInvite();

    final outcome = await handleIncomingPushNotification(
      client,
      push(),
      notifyMe: NotifyMe.all,
      incomingCallPresenter: presenter,
    );

    expect(outcome, IncomingPushOutcome.callRinging);
    expect(presenter.looks, 1);
    expect(callStyleMethods(), contains('showIncomingCallStyle'));
  });

  test('a ring from push becomes the call ringing here, so sync treats a '
      'second call as call waiting', () async {
    client.resolved = callInvite();

    expect(await handle(), IncomingPushOutcome.callRinging);

    expect(SystemRing.instance.ringing.value, (
      roomId: room.id,
      callId: 'call1',
    ));
  });

  test('a ring that cannot be shown is not reported as ringing and holds '
      'nothing', () async {
    client.resolved = callInvite();

    final outcome = await handleIncomingPushNotification(
      client,
      push(),
      notifyMe: NotifyMe.all,
      incomingCallPresenter: const NoopIncomingCallPresenter(),
    );

    expect(outcome, IncomingPushOutcome.ignored);
    expect(SystemRing.instance.ringing.value, isNull);
  });

  test('an invite and its quick cancel on the app\'s own client leave no '
      'ring behind', () async {
    final gate = Completer<void>();
    final presenter = _GatedPresenter(gate.future);
    client.events.addAll({
      r'$invite': callInvite(eventId: r'$invite'),
      r'$summary': callSummary(
        status: CallSummaryStatus.missed,
        eventId: r'$summary',
      ),
    });

    final ringing = handleIncomingPushNotification(
      client,
      push(eventId: r'$invite'),
      notifyMe: NotifyMe.all,
      incomingCallPresenter: presenter,
    );
    await pumpEventQueue();
    await handleIncomingPushNotification(
      client,
      push(eventId: r'$summary'),
      notifyMe: NotifyMe.all,
      incomingCallPresenter: presenter,
    );
    gate.complete();

    expect(await ringing, IncomingPushOutcome.ignored);
    expect(presenter.log.last, 'cancel call1');
    expect(presenter.log, contains('show call1'));
    expect(
      presenter.log.lastIndexOf('cancel call1'),
      greaterThan(presenter.log.indexOf('show call1')),
    );
  });

  group('an invitation another path already announced', () {
    Future<bool> claimed() async =>
        (await claimInviteAnnouncement(room.id, userId: client.userID)).won;

    void roomNotificationShowing() => notifications.active = [
      {
        'id': messageNotificationIdFor(room.id),
        'channelId': 'direct_messages',
        'payload': '',
      },
    ];

    test('is not announced again by its push', () async {
      expect(await claimed(), isTrue);
      client.resolved = invitation();

      expect(await handle(), IncomingPushOutcome.ignored);
      expect(notifications.shown, isEmpty);
    });

    test('moments ago leaves the room\'s notification standing, though the '
        'push put a notice there', () async {
      await claimed();
      final conversations = installFakeConversationsChannel(
        noticed: {room.id: r'$event'},
      );
      roomNotificationShowing();
      client.resolved = invitation();

      await handle();

      expect(conversations.takenNotices, ['${room.id}/\$event']);
      expect(notifications.cancelled, isEmpty);
    });

    test('long ago takes down the bare notice its push put up', () async {
      await markInviteAnnouncedOnDisk(
        await SharedPreferences.getInstance(),
        room.id,
        now: clock.now().subtract(const Duration(minutes: 10)),
      );
      installFakeConversationsChannel(noticed: {room.id: r'$event'});
      roomNotificationShowing();
      client.resolved = invitation();

      await handle();

      expect(
        notifications.cancelled,
        contains(messageNotificationIdFor(room.id)),
      );
    });

    test('an invitation announced by its push first is claimed, so sync stays '
        'quiet', () async {
      client.resolved = invitation();

      expect(await handle(), IncomingPushOutcome.message);

      expect(await claimed(), isFalse);
    });
  });

  group('the app\'s own client', () {
    setUp(
      () => client.syncCoordinator = SyncCoordinator(
        client,
        SyncRequestCanceller(http.Client()),
      ),
    );

    tearDown(() {
      client.syncCoordinator?.dispose();
      client.syncCoordinator = null;
    });

    Event messageWithId(String eventId) => buildTestEvent(
      room,
      eventId: eventId,
      senderId: '@bob:example.org',
      content: {'msgtype': 'm.text', 'body': 'hello'},
    );

    test('after a long quiet catches up with the server alongside the fetch, '
        'without a long poll, and leaves storing the event to it', () async {
      client.resolved = message();

      await handle();

      expect(client.steps, ['sync', 'fetch']);
      expect(client.catchUps, [Duration.zero]);
      expect(client.stores, [false]);
    });

    test('a message read on another device during the quiet stays silent '
        'once the catch-up shows nothing unread in its room', () async {
      final read = message();
      client.onCaughtUp = () => caughtUp(room, lastEvent: read, unread: 0);
      client.resolved = read;

      expect(await handle(), IncomingPushOutcome.ignored);
      expect(notifications.shown, isEmpty);
    });

    test('a message the catch-up shows still unread notifies', () async {
      final unread = message();
      client.onCaughtUp = () => caughtUp(room, lastEvent: unread, unread: 1);
      client.resolved = unread;

      expect(await handle(), IncomingPushOutcome.message);
      expect(notifications.shown, hasLength(1));
    });

    test('a catch-up that has not reached the message yet does not count it '
        'as read', () async {
      final pushed = message();
      final older = buildTestEvent(
        room,
        eventId: r'$older',
        senderId: '@bob:example.org',
        originServerTs: pushed.originServerTs.subtract(
          const Duration(minutes: 1),
        ),
        content: {'msgtype': 'm.text', 'body': 'earlier'},
      );
      client.onCaughtUp = () => caughtUp(room, lastEvent: older, unread: 0);
      client.resolved = pushed;

      expect(await handle(), IncomingPushOutcome.message);
    });

    test('a read marker without a read receipt is not a read, as on '
        'iPhone', () async {
      final pushed = message();
      client.onCaughtUp = () async {
        await caughtUp(room, lastEvent: pushed, unread: 1);
        room.roomAccountData['m.fully_read'] = BasicEvent(
          type: 'm.fully_read',
          content: {'event_id': r'$event'},
        );
      };
      client.resolved = pushed;

      expect(await handle(), IncomingPushOutcome.message);
    });

    test('that synced moments ago judges a message read on what it already '
        'knows', () async {
      client.onSync.add(SyncUpdate(nextBatch: 's2'));
      await pumpEventQueue();
      client.firstSyncReceived = Future<void>.value();
      final read = message();
      await caughtUp(room, lastEvent: read, unread: 0);
      client.resolved = read;

      expect(await handle(), IncomingPushOutcome.ignored);
      expect(client.steps, ['fetch']);
    });

    test('a ring never waits for the catch-up', () async {
      client.catchUpGate = Completer<void>().future;
      client.resolved = callInvite();

      expect(
        await handle().timeout(const Duration(milliseconds: 500)),
        IncomingPushOutcome.callRinging,
      );
    });

    test('a hang-up never waits for the catch-up', () async {
      client.catchUpGate = Completer<void>().future;
      client.resolved = callSummary(status: CallSummaryStatus.ended);

      expect(
        await handle().timeout(const Duration(milliseconds: 500)),
        IncomingPushOutcome.ignored,
      );
      expect(callStyleMethods(), contains('cancelIncomingCallStyle'));
    });

    test('a second push during the catch-up joins it, and both wait for it '
        'before deciding', () async {
      final gate = Completer<void>();
      client.catchUpGate = gate.future;
      client.events.addAll({
        r'$first': messageWithId(r'$first'),
        r'$second': messageWithId(r'$second'),
      });

      final first = handle(eventId: r'$first');
      final second = handle(eventId: r'$second');
      await pumpEventQueue();
      expect(client.steps, ['sync', 'fetch', 'fetch']);
      expect(notifications.shown, isEmpty);

      gate.complete();
      await Future.wait([first, second]);
      expect(client.catchUps, hasLength(1));
      expect(notifications.shown, hasLength(2));
    });

    test('that synced moments ago is not synced again', () async {
      client.onSync.add(SyncUpdate(nextBatch: 's2'));
      await pumpEventQueue();
      client.resolved = message();

      await handle();

      expect(client.steps, ['fetch']);
      expect(client.stores, [true]);
    });

    test('that is syncing already is left to it, storing the event '
        'included', () async {
      client.syncing = true;
      client.resolved = message();

      await handle();

      expect(client.steps, ['fetch']);
      expect(client.stores, [false]);
    });

    test('whose catch-up hangs decides a message on what it knew, after a '
        'short wait', () async {
      client.catchUpGate = Completer<void>().future;
      client.resolved = message();
      final time = FakeAsync();

      IncomingPushOutcome? outcome;
      time.run((_) {
        handle().then((o) => outcome = o);
      });
      await time.advance(const Duration(seconds: 1));
      expect(client.steps, ['sync', 'fetch']);
      expect(outcome, isNull);
      expect(notifications.shown, isEmpty);

      await time.advance(const Duration(seconds: 1));
      expect(outcome, IncomingPushOutcome.message);
      expect(notifications.shown, hasLength(1));
    });
  });

  group('a client the push built for itself', () {
    test('waits for its own first sync, then stays silent for a message read '
        'on another device', () async {
      final firstSync = Completer<void>();
      client.firstSyncReceived = firstSync.future;
      final read = message();
      client.resolved = read;

      final outcome = handle();
      await pumpEventQueue();
      expect(notifications.shown, isEmpty);

      await caughtUp(room, lastEvent: read, unread: 0);
      firstSync.complete();

      expect(await outcome, IncomingPushOutcome.ignored);
      expect(notifications.shown, isEmpty);
    });

    test('notifies a message its first sync shows unread', () async {
      final unread = message();
      client.firstSyncReceived = Future<void>.value();
      await caughtUp(room, lastEvent: unread, unread: 2);
      client.resolved = unread;

      expect(await handle(), IncomingPushOutcome.message);
    });

    test('whose first sync hangs decides on what it knew, after a short '
        'wait', () async {
      client.firstSyncReceived = Completer<void>().future;
      final read = message();
      await caughtUp(
        room,
        lastEvent: buildTestEvent(
          room,
          eventId: r'$older',
          senderId: '@bob:example.org',
          originServerTs: read.originServerTs.subtract(
            const Duration(hours: 1),
          ),
        ),
        unread: 0,
      );
      client.resolved = read;
      final time = FakeAsync();

      IncomingPushOutcome? outcome;
      time.run((_) {
        handle().then((o) => outcome = o);
      });
      await time.advance(const Duration(seconds: 1));
      expect(outcome, isNull);

      await time.advance(const Duration(seconds: 1));
      expect(outcome, IncomingPushOutcome.message);
    });
  });

  test('a client the push built for itself is never synced again by the '
      'handler', () async {
    client.resolved = message();

    await handle();

    expect(client.steps, ['fetch']);
    expect(client.stores, [true]);
  });

  test('a client the push built that is syncing leaves storing the event to '
      'that sync too', () async {
    client.syncing = true;
    client.resolved = message();

    await handle();

    expect(client.stores, [false]);
  });
}

class _CountingAndroidPresenter extends AndroidIncomingCallPresenter {
  int looks = 0;

  @override
  Future<RingingCallInfo?> activeRing() {
    looks++;
    return super.activeRing();
  }
}

class _RingStartsMidPost extends NoopIncomingCallPresenter {
  final answers = <RingingCallInfo?>[];

  @override
  Future<RingingCallInfo?> activeRing() async =>
      answers.length > 1 ? answers.removeAt(0) : answers.firstOrNull;
}

class _GatedPresenter extends NoopIncomingCallPresenter {
  _GatedPresenter(this.gate);

  final Future<void> gate;
  final log = <String>[];

  @override
  Future<RingOutcome> showIncoming({
    required String name,
    String? caller,
    required String callerId,
    required bool isVideo,
    required RoomId roomId,
    required String callId,
    bool isGroupCall = false,
    Uint8List? avatarBytes,
    bool waiting = false,
    Duration? ringFor,
  }) async {
    await gate;
    log.add('show $callId');
    return RingOutcome.shown;
  }

  @override
  Future<void> cancelIncoming({
    RoomId? roomId,
    String? callId,
    RingEnd end = RingEnd.remoteEnded,
  }) async => log.add('cancel $callId');
}
