import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/matrix/media/media_gallery_group.dart';
import 'package:zuno/core/matrix/sending/send_progress.dart';
import 'package:zuno/core/ui/zuno_theme.dart';
import 'package:zuno/features/chat/data/chat_timeline.dart';
import 'package:zuno/features/chat/data/composed_media.dart';
import 'package:zuno/features/chat/data/pending_attachment_send.dart';
import 'package:zuno/features/chat/presentation/date_divider.dart';
import 'package:zuno/features/chat/presentation/empty_room_notice.dart';
import 'package:zuno/features/chat/presentation/message_contents/media_message.dart';
import 'package:zuno/features/chat/presentation/message_contents/pending_attachment_tile.dart';
import 'package:zuno/features/chat/presentation/message_list_view.dart';
import 'package:zuno/features/chat/presentation/message_tile.dart';
import 'package:zuno/features/chat/presentation/reply_target_cache.dart';
import 'package:zuno/features/chat/presentation/room_update_tile.dart';
import 'package:zuno/features/chat/presentation/swipe_to_reply.dart';

import '../../../helpers/fake_matrix.dart';

const me = UserId('@me:example.org');
const bob = UserId('@bob:example.org');

void main() {
  late Room room;
  late StoredEventsFakeDatabaseApi db;
  late ValueNotifier<List<PendingAttachmentSend>> pendingSends;
  late void Function() rebuild;
  final noon = DateTime(2026, 9, 20, 12);

  setUp(() async {
    db = StoredEventsFakeDatabaseApi();
    room = buildTestRoom(buildTestClient(userId: me, database: db));
    await syncRoom(
      room,
      state: [
        User(bob, membership: 'join', displayName: 'Bob', room: room),
        User(me, membership: 'join', displayName: 'Me', room: room),
      ],
    );
    pendingSends = ValueNotifier(const []);
    addTearDown(pendingSends.dispose);
  });

  Event text(String id, {String sender = bob, DateTime? at}) => buildTestEvent(
    room,
    eventId: id,
    senderId: sender,
    originServerTs: at ?? noon,
    status: EventStatus.synced,
    content: {'msgtype': 'm.text', 'body': 'body of $id'},
  );

  Future<Timeline> timelineOf(WidgetTester tester, List<Event> events) async {
    db.events = events;
    final timeline = (await tester.runAsync(room.getTimeline))!;
    addTearDown(timeline.cancelSubscriptions);
    return timeline;
  }

  Future<void> pumpList(
    WidgetTester tester,
    Timeline Function() timeline, {
    List<FailedMediaSend> failedSends = const [],
    Set<String> sendingGalleryIds = const {},
    void Function(FailedMediaSend failed)? onRetry,
  }) async {
    final cache = ReplyTargetCache((id) async => null);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final chat = ChatTimeline()..value = timeline();
    addTearDown(chat.dispose);
    rebuild = () => chat
      ..value = timeline()
      ..changed();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: zunoLightTheme,
          home: Scaffold(
            body: MessageListView(
              room: room,
              timeline: chat,
              controller: controller,
              showHiddenMessages: false,
              canRespond: true,
              failedSends: failedSends,
              sendingGalleryIds: sendingGalleryIds,
              pendingSends: pendingSends,
              replyTargets: cache,
              onLongPress: (_, _) {},
              onDoubleTap: (_) {},
              onSwipeReply: (_) {},
              onResend: (_) {},
              onRetryFailedSend: onRetry ?? (_) {},
              onOpenMedia: (_) {},
              onOpenSender: (_) {},
              onBackgroundTap: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  MessageTile tile(WidgetTester tester, String id) =>
      tester.widget<MessageTile>(find.byKey(ValueKey(id)));

  testWidgets(
    'an unchanged message keeps the identical widget across rebuilds',
    (tester) async {
      final timeline = await timelineOf(tester, [text(r'$m2'), text(r'$m1')]);
      await pumpList(tester, () => timeline);
      final before = tile(tester, r'$m1');

      rebuild();
      await tester.pump();

      expect(identical(tile(tester, r'$m1'), before), isTrue);
    },
  );

  testWidgets('a receipt from someone else rebuilds only your last '
      'message', (tester) async {
    Event own(String id, DateTime at) => buildTestEvent(
      room,
      eventId: id,
      senderId: me,
      originServerTs: at,
      status: EventStatus.synced,
      content: {'msgtype': 'm.text', 'body': 'body of $id'},
    );
    final timeline = await timelineOf(tester, [
      own(r'$m2', noon.add(const Duration(minutes: 1))),
      text(r'$m1'),
    ]);
    await pumpList(tester, () => timeline);
    final other = tile(tester, r'$m1');
    expect(tile(tester, r'$m2').data.isRead, isFalse);

    await syncRoom(
      room,
      ephemeral: [
        readReceipt(r'$m2', bob, at: noon.add(const Duration(hours: 1))),
      ],
    );
    await tester.pump();
    await tester.pump();

    expect(tile(tester, r'$m2').data.isRead, isTrue);
    expect(identical(tile(tester, r'$m1'), other), isTrue);
  });

  testWidgets('a new display name reaches the rows without a timeline '
      'update', (tester) async {
    final timeline = await timelineOf(tester, [text(r'$m1')]);
    await pumpList(tester, () => timeline);
    expect(tile(tester, r'$m1').data.senderName, 'Bob');

    await syncRoom(
      room,
      state: [User(bob, membership: 'join', displayName: 'Robert', room: room)],
    );
    await tester.pump();
    await tester.pump();

    expect(tile(tester, r'$m1').data.senderName, 'Robert');
  });

  testWidgets('a parent rebuild reuses every row', (tester) async {
    final timeline = await timelineOf(tester, [text(r'$m2'), text(r'$m1')]);
    final cache = ReplyTargetCache((id) async => null);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final chat = ChatTimeline()..value = timeline;
    addTearDown(chat.dispose);
    late StateSetter setParent;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: zunoLightTheme,
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                setParent = setState;
                return MessageListView(
                  room: room,
                  timeline: chat,
                  controller: controller,
                  showHiddenMessages: false,
                  canRespond: true,
                  failedSends: const [],
                  sendingGalleryIds: const {},
                  pendingSends: pendingSends,
                  replyTargets: cache,
                  onLongPress: (_, _) {},
                  onDoubleTap: (_) {},
                  onSwipeReply: (_) {},
                  onResend: (_) {},
                  onRetryFailedSend: (_) {},
                  onOpenMedia: (_) {},
                  onOpenSender: (_) {},
                  onBackgroundTap: () {},
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final first = tile(tester, r'$m1');
    final second = tile(tester, r'$m2');

    setParent(() {});
    await tester.pump();

    expect(identical(tile(tester, r'$m1'), first), isTrue);
    expect(identical(tile(tester, r'$m2'), second), isTrue);
  });

  testWidgets('only a delivered message can be swiped to reply', (
    tester,
  ) async {
    Event own(String id, EventStatus status) => buildTestEvent(
      room,
      eventId: id,
      senderId: me,
      originServerTs: noon,
      status: status,
      content: {'msgtype': 'm.text', 'body': 'body of $id'},
    );
    final timeline = await timelineOf(tester, [
      own('txn-failed', EventStatus.error),
      own('txn-sending', EventStatus.sending),
      own(r'$sent', EventStatus.sent),
    ]);
    await pumpList(tester, () => timeline);

    expect(tile(tester, r'$sent').onSwipeReply, isNotNull);
    expect(tile(tester, 'txn-sending').onSwipeReply, isNull);
    expect(tile(tester, 'txn-failed').onSwipeReply, isNull);
  });

  testWidgets('a reaction rebuilds only its message', (tester) async {
    final timeline = await timelineOf(tester, [text(r'$m2'), text(r'$m1')]);
    await pumpList(tester, () => timeline);
    final first = tile(tester, r'$m1');
    final second = tile(tester, r'$m2');

    final reaction = buildTestEvent(
      room,
      eventId: r'$r1',
      senderId: me,
      type: EventTypes.Reaction,
      originServerTs: noon,
      content: {
        'm.relates_to': {
          'rel_type': 'm.annotation',
          'event_id': r'$m1',
          'key': '👍',
        },
      },
    );
    await syncRoom(room, timeline: [reaction]);
    rebuild();
    await tester.pump();

    expect(identical(tile(tester, r'$m1'), first), isFalse);
    expect(identical(tile(tester, r'$m2'), second), isTrue);
    expect(find.text('👍 1'), findsOneWidget);
  });

  testWidgets('a new timeline clears the memo', (tester) async {
    final events = [text(r'$m1')];
    var timeline = await timelineOf(tester, events);
    await pumpList(tester, () => timeline);
    final before = tile(tester, r'$m1');

    timeline = await timelineOf(tester, events);
    rebuild();
    await tester.pump();

    expect(identical(tile(tester, r'$m1'), before), isFalse);
  });

  testWidgets('a day label sits above the first message of each day', (
    tester,
  ) async {
    final timeline = await timelineOf(tester, [
      text(r'$m3', at: DateTime(2025, 3, 2, 9, 1)),
      text(r'$m2', at: DateTime(2025, 3, 2, 9)),
      text(r'$m1', at: DateTime(2025, 3, 1, 9)),
    ]);
    await pumpList(tester, () => timeline);

    expect(find.byType(DateDivider), findsNWidgets(2));
    expect(find.text('March 1, 2025'), findsOneWidget);
    expect(find.text('March 2, 2025'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('March 2, 2025')).dy,
      lessThan(tester.getTopLeft(find.byKey(const ValueKey(r'$m2'))).dy),
    );
  });

  testWidgets('exhausted history shows No earlier messages', (tester) async {
    final timeline = await timelineOf(tester, [text(r'$m1')]);
    await tester.runAsync(timeline.requestHistory);
    await pumpList(tester, () => timeline);

    expect(timeline.canRequestHistory, isFalse);
    expect(find.text('No earlier messages'), findsOneWidget);
    expect(find.byType(EmptyRoomNotice), findsNothing);
  });

  testWidgets('a chat with nothing to show has the empty notice', (
    tester,
  ) async {
    await encryptRoom(room);
    final timeline = await timelineOf(tester, [
      buildTestEvent(
        room,
        eventId: r'$create',
        senderId: bob,
        type: EventTypes.RoomCreate,
        stateKey: '',
        originServerTs: noon,
        content: {'creator': bob},
      ),
    ]);
    await tester.runAsync(timeline.requestHistory);
    await pumpList(tester, () => timeline);

    expect(find.byType(EmptyRoomNotice), findsOneWidget);
    expect(find.text('No earlier messages'), findsNothing);
    expect(find.text('Bob created the room'), findsOneWidget);
  });

  Event joined(String id, String userId) => buildTestEvent(
    room,
    eventId: id,
    senderId: userId,
    type: EventTypes.RoomMember,
    stateKey: userId,
    originServerTs: noon,
    status: EventStatus.synced,
    content: {'membership': 'join'},
  );

  testWidgets('room updates in a row show as one row between messages', (
    tester,
  ) async {
    await syncRoom(
      room,
      state: [
        User(
          const UserId('@sam:example.org'),
          membership: 'join',
          displayName: 'Sam',
          room: room,
        ),
      ],
    );
    final timeline = await timelineOf(tester, [
      text(r'$m2'),
      joined(r'$j2', '@sam:example.org'),
      joined(r'$j1', bob),
      text(r'$m1'),
    ]);
    await pumpList(tester, () => timeline);

    expect(find.byType(RoomUpdateTile), findsOneWidget);
    expect(find.text('Bob and Sam joined'), findsOneWidget);
    final row = tester.getTopLeft(find.byType(RoomUpdateTile)).dy;
    expect(
      tester.getTopLeft(find.byKey(const ValueKey(r'$m1'))).dy,
      lessThan(row),
    );
    expect(
      tester.getTopLeft(find.byKey(const ValueKey(r'$m2'))).dy,
      greaterThan(row),
    );
  });

  testWidgets('your room update leaves the read tick on your last message', (
    tester,
  ) async {
    final timeline = await timelineOf(tester, [
      buildTestEvent(
        room,
        eventId: r'$rename',
        senderId: me,
        type: EventTypes.RoomName,
        stateKey: '',
        originServerTs: noon,
        status: EventStatus.synced,
        content: {'name': 'Trip'},
      ),
      buildTestEvent(
        room,
        eventId: r'$own',
        senderId: me,
        originServerTs: noon,
        status: EventStatus.synced,
        content: {'msgtype': 'm.text', 'body': 'hi'},
      ),
    ]);
    await pumpList(tester, () => timeline);

    expect(find.text('You changed the room name to "Trip"'), findsOneWidget);
    expect(tile(tester, r'$own').data.showReadTick, isTrue);
  });

  testWidgets('a chat whose only message failed to send is not called '
      'empty', (tester) async {
    final timeline = await timelineOf(tester, [
      buildTestEvent(
        room,
        eventId: r'$create',
        senderId: bob,
        type: EventTypes.RoomCreate,
        stateKey: '',
        originServerTs: noon,
        content: {'creator': bob},
      ),
    ]);
    await tester.runAsync(timeline.requestHistory);
    await pumpList(
      tester,
      () => timeline,
      failedSends: const [
        FailedComposedSend(
          ComposedImage(path: '/p.png', name: 'p.png', caption: ''),
          gallery: null,
        ),
      ],
    );

    expect(find.byType(FailedMediaTile), findsOneWidget);
    expect(find.byType(EmptyRoomNotice), findsNothing);
  });

  testWidgets('an upload tick rebuilds only the upload tile', (tester) async {
    final timeline = await timelineOf(tester, [text(r'$m1')]);
    await pumpList(tester, () => timeline);
    final before = tile(tester, r'$m1');
    expect(find.byType(PendingAttachmentTile), findsNothing);

    pendingSends.value = [
      PendingAttachmentSend(
        eventId: 'txid1',
        kind: SendMediaKind.file,
        stageProgress: 0.25,
      ),
    ];
    await tester.pump();
    expect(find.byType(PendingAttachmentTile), findsOneWidget);
    expect(find.textContaining('25%'), findsOneWidget);

    final sending = pendingSends.value.single;
    pendingSends.value = [sending.withStage(sending.stage, 0.5)];
    await tester.pump();
    expect(find.textContaining('50%'), findsOneWidget);
    expect(identical(tile(tester, r'$m1'), before), isTrue);
  });

  PendingAttachmentSend galleryOnItsWay(int index, int count) =>
      PendingAttachmentSend(
        eventId: 'txid-$index',
        kind: SendMediaKind.photo,
        gallery: GalleryGroupRef(id: 'g1', index: index, count: count),
      );

  Event ownGalleryPhoto(String id, int index, int count) => buildTestEvent(
    room,
    eventId: id,
    senderId: me,
    originServerTs: noon,
    status: EventStatus.sending,
    content: {
      'msgtype': MessageTypes.Image,
      'body': 'photo.jpg',
      ...galleryGroupContent(id: 'g1', index: index, count: count),
    },
  );

  testWidgets('a gallery with nothing in the chat yet shows whole at once', (
    tester,
  ) async {
    final timeline = await timelineOf(tester, [text(r'$m1')]);
    pendingSends.value = [for (var i = 0; i < 3; i++) galleryOnItsWay(i, 3)];
    await pumpList(tester, () => timeline, sendingGalleryIds: {'g1'});

    expect(find.byType(PendingGalleryTile), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(PendingGalleryTile),
        matching: find.byType(AspectRatio),
      ),
      findsNWidgets(3),
    );
  });

  testWidgets('a gallery with nothing in the chat yet keeps its failed item '
      'among the rest', (tester) async {
    final timeline = await timelineOf(tester, [text(r'$m1')]);
    pendingSends.value = [galleryOnItsWay(1, 2)];
    await pumpList(
      tester,
      () => timeline,
      sendingGalleryIds: {'g1'},
      failedSends: const [
        FailedComposedSend(
          ComposedImage(path: '/p.png', name: 'p.png', caption: ''),
          gallery: GalleryGroupRef(id: 'g1', index: 0, count: 2),
        ),
      ],
    );

    expect(
      find.descendant(
        of: find.byType(PendingGalleryTile),
        matching: find.byType(GalleryFailedThumbnail),
      ),
      findsOneWidget,
    );
    expect(find.byType(FailedMediaTile), findsNothing);
  });

  testWidgets('a gallery whose first item is in the chat shows the rest '
      'inside it', (tester) async {
    final timeline = await timelineOf(tester, [
      ownGalleryPhoto('txid-0', 0, 3),
      text(r'$m1'),
    ]);
    pendingSends.value = [for (var i = 0; i < 3; i++) galleryOnItsWay(i, 3)];
    await pumpList(tester, () => timeline, sendingGalleryIds: {'g1'});

    expect(find.byType(PendingGalleryTile), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('txid-0')),
        matching: find.byType(AspectRatio),
      ),
      findsNWidgets(3),
    );
  });

  testWidgets('a failed gallery with no surviving member gets its own tile', (
    tester,
  ) async {
    final timeline = await timelineOf(tester, [text(r'$m1')]);
    await pumpList(
      tester,
      () => timeline,
      failedSends: const [
        FailedComposedSend(
          ComposedImage(path: '/p.png', name: 'p.png', caption: ''),
          gallery: GalleryGroupRef(id: 'g1', index: 0, count: 2),
        ),
      ],
    );

    expect(find.byType(FailedMediaTile), findsOneWidget);
    expect(find.byKey(const ValueKey(r'$m1')), findsOneWidget);
  });

  testWidgets("someone else's photo with your gallery's id stays out of your "
      'gallery and its failed item', (tester) async {
    Event photo(String id, String sender, int index) => buildTestEvent(
      room,
      eventId: id,
      senderId: sender,
      originServerTs: noon,
      status: EventStatus.synced,
      content: {
        'msgtype': MessageTypes.Image,
        'body': 'photo.jpg',
        'url': 'mxc://example.org/${id.substring(1)}',
        ...galleryGroupContent(id: 'g1', index: index, count: 3),
      },
    );
    final timeline = await timelineOf(tester, [
      photo(r'$x', bob, 2),
      photo(r'$a', me, 0),
    ]);
    await pumpList(
      tester,
      () => timeline,
      failedSends: const [
        FailedComposedSend(
          ComposedVideo(path: '/tmp/clip.mp4', name: 'clip.mp4', caption: ''),
          gallery: GalleryGroupRef(id: 'g1', index: 1, count: 3),
        ),
      ],
    );

    Finder inRow(String id, Type type) => find.descendant(
      of: find.byKey(ValueKey(id)),
      matching: find.byType(type),
    );
    expect(inRow(r'$a', GalleryMessage), findsOneWidget);
    expect(inRow(r'$a', GalleryFailedThumbnail), findsOneWidget);
    expect(inRow(r'$x', GalleryMessage), findsNothing);
    expect(inRow(r'$x', GalleryFailedThumbnail), findsNothing);
    expect(find.byType(FailedMediaTile), findsNothing);

    timeline.events.removeWhere((e) => e.eventId == r'$a');
    rebuild();
    await tester.pump();

    expect(inRow(r'$x', GalleryFailedThumbnail), findsNothing);
    expect(find.byType(FailedMediaTile), findsOneWidget);
  });

  testWidgets('a failed single photo or video gets its own tile, and a tap '
      'retries just that one', (tester) async {
    final timeline = await timelineOf(tester, [text(r'$m1')]);
    const photo = FailedComposedSend(
      ComposedImage(path: '/p.png', name: 'p.png', caption: ''),
      gallery: null,
    );
    const video = FailedComposedSend(
      ComposedVideo(path: '/tmp/clip.mp4', name: 'clip.mp4', caption: ''),
      gallery: null,
    );
    final retried = <FailedMediaSend>[];
    await pumpList(
      tester,
      () => timeline,
      failedSends: [photo, video],
      onRetry: retried.add,
    );

    expect(find.byType(FailedMediaTile), findsNWidgets(2));
    expect(find.text('Not sent. Tap to try again.'), findsNWidgets(2));

    await tester.tap(find.byType(GalleryFailedThumbnail).first);

    expect(retried, [video]);
  });

  testWidgets('a new message at the bottom keeps the state of the others', (
    tester,
  ) async {
    final timeline = await timelineOf(tester, [text(r'$m2'), text(r'$m1')]);
    await pumpList(tester, () => timeline);
    State swipeState(String id) => tester.state(
      find.descendant(
        of: find.byKey(ValueKey(id)),
        matching: find.byType(SwipeToReply),
      ),
    );
    final before = swipeState(r'$m1');

    timeline.events.insert(
      0,
      text(r'$m3', at: noon.add(const Duration(minutes: 1))),
    );
    rebuild();
    await tester.pump();

    expect(find.byKey(const ValueKey(r'$m3')), findsOneWidget);
    expect(identical(swipeState(r'$m1'), before), isTrue);
  });

  testWidgets('a reply quote follows its target being decrypted late', (
    tester,
  ) async {
    final encrypted = buildTestEvent(
      room,
      eventId: r'$t',
      senderId: bob,
      type: EventTypes.Encrypted,
      originServerTs: noon,
      status: EventStatus.synced,
      content: {'msgtype': MessageTypes.BadEncrypted, 'body': 'x'},
    );
    final reply = buildTestEvent(
      room,
      eventId: r'$r',
      senderId: me,
      originServerTs: noon.add(const Duration(minutes: 1)),
      status: EventStatus.synced,
      content: {
        'msgtype': 'm.text',
        'body': 'on it',
        'm.relates_to': {
          'm.in_reply_to': {'event_id': r'$t'},
        },
      },
    );
    final timeline = await timelineOf(tester, [reply, encrypted]);
    await pumpList(tester, () => timeline);
    expect(find.textContaining('the secret plan'), findsNothing);

    final decrypted = buildTestEvent(
      room,
      eventId: r'$t',
      senderId: bob,
      originServerTs: noon,
      status: EventStatus.synced,
      content: {'msgtype': 'm.text', 'body': 'the secret plan'},
    );
    timeline.events[timeline.events.indexOf(encrypted)] = decrypted;
    rebuild();
    await tester.pump();

    expect(
      find.textContaining('the secret plan', findRichText: true),
      findsNWidgets(2),
    );
  });
}
