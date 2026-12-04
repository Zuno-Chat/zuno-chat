import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';

import 'package:zuno/core/calls/matrixrtc/call_summary_message.dart';
import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/matrix/events/room_updates.dart';
import 'package:zuno/core/notifications/messages/message_notification_provider.dart';
import 'package:zuno/core/notifications/messages/notification_thread_store.dart';
import 'package:zuno/core/notifications/settings/notification_preview.dart';
import 'package:zuno/core/notifications/settings/notify_me.dart';

import '../../../helpers/fake_matrix.dart';

void main() {
  late Client client;
  late Room room;

  setUp(() async {
    client = buildTestClient(userId: '@me:x');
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
  });

  EvaluatedPushRuleAction actionWith({
    bool notify = false,
    bool highlight = false,
  }) {
    final action = EvaluatedPushRuleAction();
    action.notify = notify;
    action.highlight = highlight;
    return action;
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

  MessageNotificationDecision decide(
    Event event, {
    EvaluatedPushRuleAction? pushRuleAction,
    NotifyMe notifyMe = NotifyMe.all,
    String? currentlyOpenRoomId,
    DateTime? openedAt,
  }) => messageNotificationFor(
    client,
    event,
    pushRuleAction: pushRuleAction ?? actionWith(notify: true),
    notifyMe: notifyMe,
    currentlyOpenRoomId: currentlyOpenRoomId,
    openedAt: openedAt,
  );

  String bodyOf(
    MessageNotificationContent content, [
    NotificationPreview preview = NotificationPreview.full,
  ]) => content
      .threadOf([content.toLine()])
      .bodyAt(preview, englishLocalizations);

  test('notifies with room title + "sender: preview" body for a group message '
      'when the push rule says notify', () {
    final decision = decide(textEvent(body: 'hello there'));

    expect(decision.content, isNotNull);
    expect(decision.content!.roomId, room.id);
    expect(bodyOf(decision.content!), 'Alice: hello there');
    expect(decision.content!.isDirectChat, isFalse);
    expect(decision.refusal, isNull);
  });

  Event agedEvent(Duration age) =>
      textEvent(originServerTs: clock.now().subtract(age));

  test('notifies however late a message arrives, since a distributor backlog '
      'can hold it for days', () {
    for (final age in const [Duration(minutes: 31), Duration(days: 2)]) {
      expect(decide(agedEvent(age)).content, isNotNull, reason: '$age');
    }
  });

  test('does not notify when the push rule says not to', () {
    final decision = decide(textEvent(), pushRuleAction: actionWith());

    expect(decision.content, isNull);
    expect(decision.refusal, MessageNotificationRefusal.pushRule);
  });

  test('does not notify for your own sent message', () {
    final decision = decide(textEvent(senderId: '@me:x'));

    expect(decision.content, isNull);
    expect(decision.refusal, MessageNotificationRefusal.ownMessage);
  });

  test('does not notify for a room state event', () {
    final decision = decide(textEvent(type: EventTypes.RoomMember));

    expect(decision.content, isNull);
    expect(decision.refusal, MessageNotificationRefusal.notDisplayable);
  });

  test('does not notify for a room update shown in the chat', () {
    for (final update in [
      buildTestEvent(
        room,
        eventId: r'$join',
        senderId: '@a:x',
        type: EventTypes.RoomMember,
        stateKey: '@a:x',
        content: {'membership': 'join'},
      ),
      buildTestEvent(
        room,
        eventId: r'$name',
        senderId: '@a:x',
        type: EventTypes.RoomName,
        stateKey: '',
        content: {'name': 'Trip'},
      ),
    ]) {
      expect(isRoomUpdate(update), isTrue, reason: update.type);

      final decision = decide(update);

      expect(decision.content, isNull, reason: update.type);
      expect(
        decision.refusal,
        MessageNotificationRefusal.notDisplayable,
        reason: update.type,
      );
    }
  });

  group('an event that has not decrypted yet', () {
    Event locked() => buildTestEvent(
      room,
      eventId: r'$enc',
      senderId: '@a:x',
      type: EventTypes.Encrypted,
      content: {'algorithm': 'm.megolm.v1.aes-sha2', 'ciphertext': 'AAAA'},
    );

    test('notifies "New message" in its room under its sender, as a line to '
        'replace once it decrypts', () {
      final decision = decide(locked());

      expect(decision.placeholder, isTrue);
      expect(
        decision.content,
        messageFloor(room.id, room: room, eventId: r'$enc', senderId: '@a:x'),
      );
    });

    test('is quiet under mentions only, since no mention can be read in '
        'it', () {
      final decision = decide(locked(), notifyMe: NotifyMe.mentionsOnly);

      expect(decision.content?.quiet, isTrue);
    });

    test('stays silent where the push rules say so', () {
      final decision = decide(locked(), pushRuleAction: actionWith());

      expect(decision.content, isNull);
      expect(decision.refusal, MessageNotificationRefusal.pushRule);
    });
  });

  test('a decided message is not a placeholder', () {
    expect(decide(textEvent()).placeholder, isFalse);
  });

  test('does not notify for an edit', () {
    final event = buildTestEvent(
      room,
      eventId: r'$1',
      senderId: '@a:x',
      content: {
        'msgtype': MessageTypes.Text,
        'body': '* edited',
        'm.relates_to': {'rel_type': RelationshipTypes.edit, 'event_id': r'$0'},
      },
    );

    final decision = decide(event);

    expect(decision.content, isNull);
    expect(decision.refusal, MessageNotificationRefusal.notDisplayable);
  });

  test('does not notify for call-signaling msgtypes', () {
    for (final msgtype in ['im.zuno.call_invite', 'im.zuno.call_decline']) {
      final event = buildTestEvent(
        room,
        eventId: r'$1',
        senderId: '@a:x',
        content: {'msgtype': msgtype, 'body': 'signaling'},
      );

      final decision = decide(event);

      expect(decision.content, isNull, reason: msgtype);
      expect(
        decision.refusal,
        MessageNotificationRefusal.notDisplayable,
        reason: msgtype,
      );
    }
  });

  test('does not notify for the currently-open room', () {
    final decision = decide(textEvent(), currentlyOpenRoomId: room.id);

    expect(decision.content, isNull);
    expect(decision.refusal, MessageNotificationRefusal.roomOpen);
    expect(decision.inChatTone, isTrue);
  });

  test('the open room plays no tone for a message that would have been '
      'quiet or silent', () {
    final quiet = decide(
      textEvent(),
      pushRuleAction: actionWith(notify: true, highlight: false),
      notifyMe: NotifyMe.mentionsOnly,
      currentlyOpenRoomId: room.id,
    );
    final muted = decide(
      textEvent(),
      pushRuleAction: actionWith(notify: false),
      currentlyOpenRoomId: room.id,
    );

    expect(quiet.refusal, MessageNotificationRefusal.roomOpen);
    expect(quiet.inChatTone, isFalse);
    expect(muted.inChatTone, isFalse);
    expect(decide(textEvent()).inChatTone, isFalse);
  });

  test('the open room plays no tone for a message sent before the chat came '
      'on screen, which a notification already announced', () {
    final opened = DateTime(2030, 1, 1, 12);
    bool toneFor(DateTime sentAt) => decide(
      textEvent(originServerTs: sentAt),
      currentlyOpenRoomId: room.id,
      openedAt: opened,
    ).inChatTone;

    expect(toneFor(opened.subtract(const Duration(minutes: 1))), isFalse);
    expect(toneFor(opened.subtract(const Duration(seconds: 1))), isTrue);
    expect(toneFor(opened.add(const Duration(seconds: 5))), isTrue);
  });

  test('mentions-only still shows a message that does not mention you, '
      'quietly', () {
    final decision = decide(
      textEvent(),
      pushRuleAction: actionWith(notify: true, highlight: false),
      notifyMe: NotifyMe.mentionsOnly,
    );

    expect(decision.content?.quiet, isTrue);
  });

  test('mentions-only alerts for a mention', () {
    final decision = decide(
      textEvent(),
      pushRuleAction: actionWith(notify: true, highlight: true),
      notifyMe: NotifyMe.mentionsOnly,
    );

    expect(decision.content?.quiet, isFalse);
  });

  test('mentions-only still skips what the push rules do not notify', () {
    final decision = decide(
      textEvent(),
      pushRuleAction: actionWith(notify: false, highlight: false),
      notifyMe: NotifyMe.mentionsOnly,
    );

    expect(decision.content, isNull);
    expect(decision.refusal, MessageNotificationRefusal.pushRule);
  });

  test('all messages is never quiet', () {
    expect(decide(textEvent()).content?.quiet, isFalse);
  });

  MessageNotificationDecision decideSummary(CallSummaryStatus status) => decide(
    buildTestEvent(
      room,
      eventId: r'$1',
      senderId: '@a:x',
      content: CallSummary(
        callId: 'c1',
        kind: 'voice',
        status: status,
        durationMs: 0,
      ).toMessageContent(),
    ),
  );

  test('notifies for a missed-call summary', () {
    expect(decideSummary(CallSummaryStatus.missed).content, isNotNull);
  });

  test('does not notify for a declined or ended call summary', () {
    for (final status in [
      CallSummaryStatus.declined,
      CallSummaryStatus.ended,
    ]) {
      final decision = decideSummary(status);

      expect(decision.content, isNull, reason: '$status');
      expect(
        decision.refusal,
        MessageNotificationRefusal.callSummaryNotMissed,
        reason: '$status',
      );
    }
  });

  test("Name only hides a message's text but keeps a missed call's own "
      'line', () {
    final message = decide(textEvent()).content!;
    expect(message.kind, NotificationLineKind.message);
    expect(
      bodyOf(message, NotificationPreview.nameOnly),
      'Alice: ${englishLocalizations.notificationsNewMessage}',
    );

    final missed = decideSummary(CallSummaryStatus.missed).content!;
    expect(missed.kind, NotificationLineKind.callSummary);
    expect(
      bodyOf(missed, NotificationPreview.nameOnly),
      'Alice: ${missed.text}',
    );
  });

  test('describes a photo by its caption, with no thumbnail to fetch', () {
    final event = buildTestEvent(
      room,
      eventId: r'$1',
      senderId: '@a:x',
      content: {
        'msgtype': MessageTypes.Image,
        'body': 'a cat',
        'filename': 'cat.jpg',
        'url': 'mxc://x/cat',
      },
    );

    final decision = decide(event);

    expect(decision.content, isNotNull);
    expect(bodyOf(decision.content!), contains('a cat'));
    expect(decision.content!.text, contains('a cat'));
    expect(decision.content!.isPhoto, isTrue);
  });

  test('carries the event, the sender and the time, so the notification is a '
      'conversation line that Mark as read can point at', () {
    final at = DateTime.utc(2031, 2, 3, 4, 5);
    final decision = decide(textEvent(originServerTs: at));

    final content = decision.content!;
    expect(content.eventId, r'$1');
    expect(content.isPhoto, isFalse);
    expect(content.senderId, '@a:x');
    expect(content.senderName, 'Alice');
    expect(content.timestamp, at);
    expect(content.text, 'hi');
    expect(content.unreadCount, room.notificationCount);
  });

  test('every refusal has a distinct, greppable label', () {
    final labels = MessageNotificationRefusal.values
        .map((refusal) => refusal.label)
        .toList();

    expect(labels.toSet(), hasLength(labels.length));
    for (final label in labels) {
      expect(
        RegExp(r'^[a-z][a-z-]*[a-z]$').hasMatch(label),
        isTrue,
        reason: label,
      );
    }
  });
}
