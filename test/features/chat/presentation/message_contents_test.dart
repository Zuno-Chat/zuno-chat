import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:zuno/core/calls/matrixrtc/call_summary_message.dart';
import 'package:zuno/core/matrix/events/quoted_message_box.dart';
import 'package:zuno/core/matrix/media/attachments/attachment_cache.dart';
import 'package:zuno/core/matrix/media/media_audio_session.dart';
import 'package:zuno/core/ui/zuno_theme.dart';
import 'package:zuno/features/chat/presentation/date_divider.dart';
import 'package:zuno/features/chat/presentation/file_name_text.dart';
import 'package:zuno/features/chat/presentation/message_bubble.dart';
import 'package:zuno/features/chat/presentation/message_contents/call_summary_tile.dart';
import 'package:zuno/features/chat/presentation/message_contents/file_message.dart';
import 'package:zuno/features/chat/presentation/message_contents/reactions_row.dart';
import 'package:zuno/features/chat/presentation/message_contents/reply_quote.dart';
import 'package:zuno/features/chat/presentation/message_contents/voice_message.dart';
import 'package:zuno/features/chat/presentation/message_meta.dart';
import 'package:zuno/features/chat/presentation/reply_target_cache.dart';

import '../../../helpers/fake_attachments.dart';
import '../../../helpers/fake_audio_player.dart';
import '../../../helpers/fake_audio_session.dart';
import '../../../helpers/fake_matrix.dart';
import '../../../helpers/zuno_app.dart';

const me = UserId('@me:example.org');
const bob = UserId('@bob:example.org');
const meta = MessageMeta(time: '09:41', own: false);

void main() {
  late Room room;
  late StoredEventsFakeDatabaseApi db;
  final colors = zunoLightTheme.colorScheme;
  final noon = DateTime(2026, 9, 20, 12);

  setUp(() async {
    db = StoredEventsFakeDatabaseApi();
    room = buildTestRoom(buildTestClient(userId: me, database: db));
    await syncRoom(
      room,
      state: [User(bob, membership: 'join', displayName: 'Bob', room: room)],
    );
  });

  testWidgets('a missed call is drawn in the error color', (tester) async {
    await tester.pumpWidget(
      inZunoApp(
        const CallSummaryTile(
          summary: CallSummary(
            callId: 'c1',
            kind: 'voice',
            status: CallSummaryStatus.missed,
            durationMs: 0,
          ),
          own: false,
          meta: meta,
        ),
      ),
    );
    final icon = tester.widget<Icon>(find.byIcon(Icons.call_missed_outlined));
    expect(icon.color, colors.error);
    final label = tester.widget<Text>(find.textContaining('issed'));
    expect(label.style!.color, colors.error);
  });

  testWidgets('a call bubble draws the same icon as the chat list', (
    tester,
  ) async {
    for (final (kind, status, icon) in [
      ('video', CallSummaryStatus.missed, Icons.missed_video_call_outlined),
      ('voice', CallSummaryStatus.declined, Icons.call_end_outlined),
    ]) {
      await tester.pumpWidget(
        inZunoApp(
          CallSummaryTile(
            summary: CallSummary(
              callId: 'c1',
              kind: kind,
              status: status,
              durationMs: 0,
            ),
            own: false,
            meta: meta,
          ),
        ),
      );
      expect(find.byIcon(icon), findsOneWidget, reason: '$kind $status');
    }
  });

  testWidgets('a finished call shows its length in the muted color', (
    tester,
  ) async {
    await tester.pumpWidget(
      inZunoApp(
        const CallSummaryTile(
          summary: CallSummary(
            callId: 'c1',
            kind: 'video',
            status: CallSummaryStatus.ended,
            durationMs: 252000,
          ),
          own: false,
          meta: meta,
        ),
      ),
    );
    expect(find.byIcon(Icons.videocam_outlined), findsOneWidget);
    expect(find.text('Video call'), findsOneWidget);
    final length = tester.widget<Text>(find.text('4:12'));
    expect(length.style!.color, colors.onSurfaceVariant);
    expect(find.byType(MessageMeta), findsOneWidget);
  });

  testWidgets('a file name is medium weight and keeps FileNameText', (
    tester,
  ) async {
    final event = buildTestEvent(
      room,
      eventId: r'$f',
      senderId: bob,
      originServerTs: noon,
      content: {
        'msgtype': 'm.file',
        'body': 'Boiler manual.pdf',
        'info': {'size': 1258291},
      },
    );
    await tester.pumpWidget(
      inZunoApp(
        SizedBox(
          width: 240,
          child: FileMessage(event: event, own: false, meta: meta),
        ),
      ),
    );
    final name = tester.widget<FileNameText>(find.byType(FileNameText));
    expect(name.style!.fontWeight, FontWeight.w500);
    expect(find.text('1.2 MB'), findsOneWidget);
    expect(find.byType(MessageMeta), findsOneWidget);
  });

  testWidgets('reaction chips are ink surfaces; mine is tinted', (
    tester,
  ) async {
    final message = buildTestEvent(
      room,
      eventId: r'$m1',
      senderId: bob,
      originServerTs: noon,
      content: {'msgtype': 'm.text', 'body': 'hi'},
    );
    Event reaction(String id, String key, String sender) => buildTestEvent(
      room,
      eventId: id,
      senderId: sender,
      type: EventTypes.Reaction,
      originServerTs: noon,
      content: {
        'm.relates_to': {
          'rel_type': 'm.annotation',
          'event_id': r'$m1',
          'key': key,
        },
      },
    );
    db.events = [
      reaction(r'$r2', '🎉', me),
      reaction(r'$r1', '👍', bob),
      message,
    ];
    final timeline = (await tester.runAsync(room.getTimeline))!;
    addTearDown(timeline.cancelSubscriptions);

    await tester.pumpWidget(
      inZunoApp(ReactionsRow(event: message, timeline: timeline)),
    );

    Material chip(String label) => tester.widget<Material>(
      find
          .ancestor(of: find.text(label), matching: find.byType(Material))
          .first,
    );
    expect(chip('👍 1').color, colors.surface);
    expect(chip('🎉 1').color, colors.secondaryContainer);
    expect(
      find.descendant(
        of: find.byType(ReactionsRow),
        matching: find.byType(InkWell),
      ),
      findsNWidgets(2),
    );
  });

  testWidgets('the quote fill is the blended surface, never a border', (
    tester,
  ) async {
    final target = buildTestEvent(
      room,
      eventId: r'$t',
      senderId: bob,
      originServerTs: noon,
      content: {'msgtype': 'm.text', 'body': 'the original'},
    );
    db.events = [target];
    final timeline = (await tester.runAsync(room.getTimeline))!;
    addTearDown(timeline.cancelSubscriptions);

    await tester.pumpWidget(
      inZunoApp(
        ReplyQuote(
          timeline: timeline,
          eventId: const EventId(r'$t'),
          target: target,
          cache: ReplyTargetCache((_) async => null),
          own: true,
        ),
      ),
    );
    final box = tester.widget<Container>(
      find
          .descendant(
            of: find.byType(QuotedMessageBox),
            matching: find.byType(Container),
          )
          .first,
    );
    final decoration = box.decoration! as BoxDecoration;
    expect(
      decoration.color,
      quoteFill(
        surface: colors.surface,
        bubble: bubbleFill(zunoLightTheme, own: true),
      ),
    );
    expect(decoration.border, isNull);
    final name = tester.widget<Text>(find.text('Bob'));
    expect(name.style!.color, colors.primary);
    expect(name.style!.fontWeight, FontWeight.w500);
  });

  testWidgets('a quoted photo is decoded at the size it is shown', (
    tester,
  ) async {
    final target = buildTestEvent(
      room,
      eventId: r'$photo',
      senderId: bob,
      originServerTs: noon,
      status: EventStatus.synced,
      content: {
        'msgtype': 'm.image',
        'body': 'photo.png',
        'url': 'mxc://example.org/photo',
        'info': {'w': 4000, 'h': 3000},
      },
    );
    AttachmentCache.instance.put(
      attachmentCacheKey(target, thumbnail: true),
      onePixelPng,
    );
    addTearDown(AttachmentCache.instance.clear);
    db.events = [target];
    final timeline = (await tester.runAsync(room.getTimeline))!;
    addTearDown(timeline.cancelSubscriptions);

    await tester.pumpWidget(
      inZunoApp(
        ReplyQuote(
          timeline: timeline,
          eventId: const EventId(r'$photo'),
          target: target,
          cache: ReplyTargetCache((_) async => null),
          own: false,
        ),
      ),
    );

    expectThumbnailsShownAt(tester, [quotedThumbnailSize]);
  });

  testWidgets('a reply quote never looks up from build', (tester) async {
    var lookups = 0;
    db.events = [];
    final timeline = (await tester.runAsync(room.getTimeline))!;
    addTearDown(timeline.cancelSubscriptions);
    final cache = ReplyTargetCache((_) async {
      lookups++;
      return null;
    });
    late void Function() rebuild;

    await tester.pumpWidget(
      inZunoApp(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = () => setState(() {});
            return ReplyQuote(
              timeline: timeline,
              eventId: const EventId(r'$gone'),
              target: null,
              cache: cache,
              own: false,
            );
          },
        ),
      ),
    );
    expect(find.text('Loading…'), findsOneWidget);
    for (var i = 0; i < 5; i++) {
      rebuild();
      await tester.pump();
    }

    expect(lookups, 1);
    expect(find.text('Original message not available'), findsOneWidget);
  });

  testWidgets('the day label is a quiet pill', (tester) async {
    await tester.pumpWidget(inZunoApp(const DateDivider(label: 'Today')));
    final text = tester.widget<Text>(find.text('Today'));
    expect(text.style!.color, colors.onSurfaceVariant);
    expect(text.strutStyle!.forceStrutHeight, isTrue);
  });

  testWidgets('the voice play button is a primaryContainer circle', (
    tester,
  ) async {
    installFakeAudioPlatform();
    final event = buildTestEvent(
      room,
      eventId: r'$v',
      senderId: bob,
      originServerTs: noon,
      content: {
        'msgtype': 'm.audio',
        'body': 'voice.ogg',
        'url': 'mxc://example.org/voice',
        'info': {'duration': 42000, 'mimetype': 'audio/ogg'},
        'org.matrix.msc3245.voice': <String, Object?>{},
      },
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mediaAudioSessionProvider.overrideWithValue(
            fakeMediaAudioSession(FakeAudioSessionPort()),
          ),
        ],
        child: inZunoApp(
          SizedBox(
            width: 240,
            child: VoiceMessage(event: event, own: false, meta: meta),
          ),
        ),
      ),
    );

    final circle = tester.widget<Material>(
      find
          .ancestor(
            of: find.byIcon(Icons.play_arrow),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(circle.color, colors.primaryContainer);
    expect(circle.shape, const CircleBorder());
    expect(tester.getSize(find.byWidget(circle)), const Size(40, 40));
    expect(find.byType(MessageMeta), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await pumpAudioPlayerDisposal(tester);
  });
}
