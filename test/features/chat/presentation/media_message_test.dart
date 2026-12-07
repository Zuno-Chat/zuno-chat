import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';

import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/matrix/media/attachments/attachment_cache.dart';
import 'package:zuno/core/matrix/media/attachments/cached_attachment_image.dart';
import 'package:zuno/core/matrix/media/attachments/cover_image.dart';
import 'package:zuno/core/matrix/media/media_gallery_group.dart';
import 'package:zuno/core/matrix/sending/send_progress.dart';
import 'package:zuno/core/ui/media_loading.dart';
import 'package:zuno/core/ui/media_pill.dart';
import 'package:zuno/core/ui/zuno_theme.dart';
import 'package:zuno/features/chat/data/composed_media.dart';
import 'package:zuno/features/chat/data/pending_attachment_send.dart';
import 'package:zuno/features/chat/presentation/message_contents/media_message.dart';
import 'package:zuno/features/chat/presentation/message_contents/pending_attachment_tile.dart';

import '../../../helpers/fake_attachments.dart';
import '../../../helpers/fake_matrix.dart';

const _meta = Text('09:41');

void main() {
  late AttachmentServer server;
  late List<Event> opened;

  setUp(() {
    server = installAttachmentServer();
    opened = [];
  });

  Event media(
    String id, {
    String msgtype = MessageTypes.Image,
    Map<String, Object?> info = const {'w': 400, 'h': 300},
    Map<String, Object?> extra = const {},
    EventStatus status = EventStatus.synced,
  }) => buildTestEvent(
    server.room,
    eventId: '\$$id',
    senderId: '@bob:example.org',
    status: status,
    content: {
      'msgtype': msgtype,
      'body': '$id.jpg',
      'url': 'mxc://example.org/$id',
      'info': info,
      ...extra,
    },
  );

  Event galleryItem(
    String id,
    int index,
    int count, {
    String msgtype = MessageTypes.Image,
    EventStatus status = EventStatus.synced,
  }) => media(
    id,
    msgtype: msgtype,
    info: {'w': 400, 'h': 300, 'thumbnail_url': 'mxc://example.org/$id-thumb'},
    extra: galleryGroupContent(id: 'g', index: index, count: count),
    status: status,
  );

  void thumbnailOnPhone(Event event) => AttachmentCache.instance.put(
    attachmentCacheKey(event, thumbnail: true),
    onePixelPng,
  );

  PendingAttachmentSend sending(
    Event event, {
    bool preview = true,
    int? width,
    int? height,
  }) => PendingAttachmentSend(
    eventId: event.eventId,
    previewBytes: preview ? onePixelPng : null,
    width: width,
    height: height,
    kind: SendMediaKind.video,
    stage: SendStage.uploading,
    stageProgress: 0.5,
  );

  Future<void> pumpIn(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: zunoLightTheme,
        home: Scaffold(
          body: Center(child: SizedBox(width: 240, child: child)),
        ),
      ),
    );
    await tester.pump();
  }

  double screenWidth(WidgetTester tester) =>
      tester.view.physicalSize.width / tester.view.devicePixelRatio;

  double? shownAt(WidgetTester tester, Finder within) => tester
      .widget<MediaImage>(
        find.descendant(of: within, matching: find.byType(MediaImage)),
      )
      .shownAt;

  group('mediaAspectRatio', () {
    test('is unknown without sensible dimensions', () {
      expect(mediaAspectRatio(null, 300), isNull);
      expect(mediaAspectRatio(400, null), isNull);
      expect(mediaAspectRatio(0, 300), isNull);
      expect(mediaAspectRatio(400, -1), isNull);
    });

    test('keeps ordinary photos and videos as they are', () {
      expect(mediaAspectRatio(400, 300), 4 / 3);
      expect(mediaAspectRatio(1080, 1920), 9 / 16);
      expect(mediaAspectRatio(1920, 1080), 16 / 9);
    });

    test('a long screenshot is cropped to a phone-tall bubble', () {
      expect(mediaAspectRatio(1080, 6000), 9 / 16);
    });

    test('a panorama is cropped to a widescreen bubble', () {
      expect(mediaAspectRatio(8000, 1000), 16 / 9);
    });
  });

  group('ImageMessage', () {
    testWidgets('shows the thumbnail in its own shape with the time on it', (
      tester,
    ) async {
      final event = media('photo');
      thumbnailOnPhone(event);

      await pumpIn(
        tester,
        ImageMessage(
          event: event,
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: true,
        ),
      );

      expect(find.byType(Image), findsOneWidget);
      expect(
        tester.widget<AspectRatio>(find.byType(AspectRatio)).aspectRatio,
        4 / 3,
      );
      expect(find.text('09:41'), findsOneWidget);
    });

    testWidgets('a photo is decoded to cover the width of the screen', (
      tester,
    ) async {
      final event = media('photo');
      thumbnailOnPhone(event);

      await pumpIn(
        tester,
        ImageMessage(
          event: event,
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: true,
        ),
      );

      expectThumbnailsShownAt(tester, [
        screenWidth(tester),
      ], within: find.byType(ImageMessage));
    });

    testWidgets('a captioned photo leaves the time to the caption', (
      tester,
    ) async {
      await pumpIn(
        tester,
        ImageMessage(
          event: media('photo'),
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: false,
        ),
      );

      expect(find.text('09:41'), findsNothing);
    });

    testWidgets('a photo of unknown size is kept short until it loads', (
      tester,
    ) async {
      server.holdDownloads();
      await pumpIn(
        tester,
        ImageMessage(
          event: media('photo', info: const {}),
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: true,
        ),
      );

      expect(find.byType(AspectRatio), findsNothing);
      expect(
        tester
            .widget<ConstrainedBox>(
              find
                  .ancestor(
                    of: find.byType(Stack).first,
                    matching: find.byType(ConstrainedBox),
                  )
                  .first,
            )
            .constraints
            .maxHeight,
        200,
      );
      expect(find.byType(MediaPlaceholder), findsOneWidget);

      server.releaseDownloads();
      await tester.pump();
    });

    testWidgets('a photo still downloading fills its frame, with a spinner '
        'over it', (tester) async {
      server.holdDownloads();
      await pumpIn(
        tester,
        ImageMessage(
          event: media('photo'),
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: true,
        ),
      );

      final fill = tester.widget<ColoredBox>(
        find.descendant(
          of: find.byType(MediaPlaceholder),
          matching: find.byType(ColoredBox),
        ),
      );
      expect(fill.color, zunoLightTheme.colorScheme.surfaceContainerHighest);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(MediaSpinner), findsOneWidget);

      server.releaseDownloads();
      await tester.pump();
    });

    testWidgets('a photo still sending shows its send progress, not a '
        'download spinner', (tester) async {
      server.holdDownloads();
      final event = media('photo', status: EventStatus.sending);
      await pumpIn(
        tester,
        ImageMessage(
          event: event,
          pendingSend: sending(event, preview: false),
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: true,
        ),
      );

      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(AttachmentProgressBar), findsOneWidget);
      expect(find.byType(MediaSpinner), findsNothing);

      server.releaseDownloads();
      await tester.pump();
    });

    testWidgets('tapping it opens the photo full screen', (tester) async {
      final event = media('photo');
      await pumpIn(
        tester,
        ImageMessage(
          event: event,
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: true,
        ),
      );

      await tester.tap(find.byType(AspectRatio));

      expect(opened, [same(event)]);
    });

    testWidgets('while sending it shows the local preview and progress, '
        'and cannot be opened', (tester) async {
      final event = media('photo', status: EventStatus.sending);
      await pumpIn(
        tester,
        ImageMessage(
          event: event,
          pendingSend: sending(event),
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: true,
        ),
      );

      await tester.tap(find.byType(AspectRatio));

      expect(find.byType(Image), findsOneWidget);
      expect(shownAt(tester, find.byType(ImageMessage)), isNull);
      expect(find.byType(AttachmentProgressBar), findsOneWidget);
      expect(opened, isEmpty);
    });

    for (final status in [EventStatus.sending, EventStatus.error]) {
      testWidgets('a photo the server does not have yet cannot be opened '
          '(${status.name})', (tester) async {
        await pumpIn(
          tester,
          ImageMessage(
            event: media('photo', status: status),
            mediaMeta: _meta,
            onOpen: opened.add,
            showTimeOverlay: true,
          ),
        );

        await tester.tap(find.byType(AspectRatio));

        expect(opened, isEmpty);
      });
    }
  });

  group('VideoMessage', () {
    Event video({
      Map<String, Object?>? info,
      EventStatus status = EventStatus.synced,
    }) => media(
      'clip',
      msgtype: MessageTypes.Video,
      status: status,
      info:
          info ??
          const {
            'w': 1920,
            'h': 1080,
            'duration': 42000,
            'thumbnail_url': 'mxc://example.org/clip-thumb',
          },
    );

    testWidgets('shows a play button and how long it runs', (tester) async {
      final event = video();
      thumbnailOnPhone(event);

      await pumpIn(
        tester,
        VideoMessage(
          event: event,
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: true,
        ),
      );

      expect(find.byIcon(Icons.play_arrow), findsOneWidget);
      expect(find.text('0:42'), findsOneWidget);
      expect(find.text('09:41'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      for (final label in ['0:42', '09:41']) {
        expect(
          find.ancestor(of: find.text(label), matching: find.byType(MediaPill)),
          findsOneWidget,
        );
      }
    });

    testWidgets('a video sent without a thumbnail shows the play button '
        'over an empty frame, without downloading the video', (tester) async {
      await pumpIn(
        tester,
        VideoMessage(
          event: video(info: const {'w': 1920, 'h': 1080}),
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: true,
        ),
      );
      await tester.pump();

      expect(find.byIcon(Icons.play_arrow), findsOneWidget);
      expect(find.byType(MediaPlaceholder), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(server.downloads, isEmpty);
    });

    testWidgets('a video without a length shows none', (tester) async {
      await pumpIn(
        tester,
        VideoMessage(
          event: video(info: const {'w': 1920, 'h': 1080}),
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: true,
        ),
      );

      expect(find.textContaining(':'), findsOneWidget);
    });

    testWidgets('a captioned video shows neither length nor time on it', (
      tester,
    ) async {
      await pumpIn(
        tester,
        VideoMessage(
          event: video(),
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: false,
        ),
      );

      expect(find.text('0:42'), findsNothing);
      expect(find.text('09:41'), findsNothing);
    });

    testWidgets('tapping it opens the video player', (tester) async {
      final event = video();
      await pumpIn(
        tester,
        VideoMessage(
          event: event,
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: true,
        ),
      );

      await tester.tap(find.byType(AspectRatio));

      expect(opened, [same(event)]);
    });

    testWidgets('while sending it shows the local preview, no play button, '
        'and cannot be opened', (tester) async {
      final event = video(status: EventStatus.sending);
      await pumpIn(
        tester,
        VideoMessage(
          event: event,
          pendingSend: sending(event, width: 1080, height: 1920),
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: true,
        ),
      );

      await tester.tap(find.byType(AspectRatio));

      expect(find.byIcon(Icons.play_arrow), findsNothing);
      expect(find.text('0:42'), findsNothing);
      expect(find.byType(Image), findsOneWidget);
      expect(
        tester.widget<AspectRatio>(find.byType(AspectRatio)).aspectRatio,
        9 / 16,
      );
      expect(opened, isEmpty);
    });

    testWidgets('while sending without a preview it holds the shape empty', (
      tester,
    ) async {
      final event = video(status: EventStatus.sending);
      await pumpIn(
        tester,
        VideoMessage(
          event: event,
          pendingSend: sending(
            event,
            preview: false,
            width: 1920,
            height: 1080,
          ),
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: true,
        ),
      );

      expect(find.byType(MediaPlaceholder), findsOneWidget);
    });

    testWidgets('while sending without a preview or shape it waits for the '
        'thumbnail', (tester) async {
      server.holdDownloads();
      final event = video(status: EventStatus.sending);
      await pumpIn(
        tester,
        VideoMessage(
          event: event,
          pendingSend: sending(event, preview: false),
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: true,
        ),
      );

      expect(find.byType(CachedAttachmentImage), findsOneWidget);

      server.releaseDownloads();
      await tester.pump();
    });

    testWidgets('a video the server does not have yet cannot be opened', (
      tester,
    ) async {
      await pumpIn(
        tester,
        VideoMessage(
          event: video(status: EventStatus.error),
          mediaMeta: _meta,
          onOpen: opened.add,
          showTimeOverlay: true,
        ),
      );

      await tester.tap(find.byType(AspectRatio));

      expect(opened, isEmpty);
    });
  });

  group('GalleryMessage', () {
    final retried = <FailedMediaSend>[];

    setUp(retried.clear);

    Widget gallery(
      List<Event> events, {
      List<FailedMediaSend> failed = const [],
      List<PendingAttachmentSend> pending = const [],
    }) => GalleryMessage(
      events: events,
      failed: failed,
      onRetry: retried.add,
      pending: pending,
      mediaMeta: _meta,
      onOpen: opened.add,
    );

    PendingAttachmentSend waiting(int index, int count, {String? path}) =>
        PendingAttachmentSend(
          eventId: 'txid-$index',
          kind: SendMediaKind.photo,
          previewPath: path,
          gallery: GalleryGroupRef(id: 'g', index: index, count: count),
          stage: SendStage.compressing,
          stageProgress: 0.5,
        );

    List<Event> items(int count) => [
      for (var i = 0; i < count; i++) galleryItem('g$i', i, count),
    ];

    testWidgets('side by side items decode at half the screen, an odd one '
        'out at the full screen', (tester) async {
      final events = items(3);
      events.forEach(thumbnailOnPhone);

      await pumpIn(tester, gallery(events));

      expectThumbnailsShownAt(tester, [
        screenWidth(tester) / 2,
        screenWidth(tester) / 2,
        screenWidth(tester),
      ], within: find.byType(GalleryMessage));
    });

    testWidgets('two items sit side by side as squares', (tester) async {
      await pumpIn(tester, gallery(items(2)));

      final ratios = tester
          .widgetList<AspectRatio>(find.byType(AspectRatio))
          .map((a) => a.aspectRatio);
      expect(ratios, [1, 1]);
      expect(find.text('09:41'), findsOneWidget);
    });

    testWidgets('an odd one out spans the full width', (tester) async {
      await pumpIn(tester, gallery(items(3)));

      final ratios = tester
          .widgetList<AspectRatio>(find.byType(AspectRatio))
          .map((a) => a.aspectRatio);
      expect(ratios, [1, 1, 2]);
    });

    testWidgets('past four, the last tile counts the rest', (tester) async {
      await pumpIn(tester, gallery(items(6)));

      expect(find.byType(AspectRatio), findsNWidgets(4));
      expect(find.text('+2'), findsOneWidget);
    });

    testWidgets('a video in the gallery is marked as one', (tester) async {
      final events = [
        galleryItem('a', 0, 2),
        galleryItem('b', 1, 2, msgtype: MessageTypes.Video),
      ];
      for (final event in events) {
        thumbnailOnPhone(event);
      }

      await pumpIn(tester, gallery(events));

      expect(find.byIcon(Icons.play_circle_outline), findsOneWidget);
      expect(find.byType(Image), findsNWidgets(2));
    });

    testWidgets('a photo still downloading shows a spinner, a video does not', (
      tester,
    ) async {
      server.holdDownloads();
      await pumpIn(
        tester,
        gallery([
          galleryItem('a', 0, 2),
          galleryItem('b', 1, 2, msgtype: MessageTypes.Video),
        ]),
      );

      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(MediaPlaceholder), findsNWidgets(2));
      expect(find.byType(MediaSpinner), findsOneWidget);

      server.releaseDownloads();
      await tester.pump();
    });

    testWidgets('the tile counting the rest shows no spinner under its count', (
      tester,
    ) async {
      server.holdDownloads();
      await pumpIn(tester, gallery(items(6)));
      await tester.pump(const Duration(seconds: 1));

      expect(find.text('+2'), findsOneWidget);
      expect(find.byType(MediaSpinner), findsNWidgets(3));

      server.releaseDownloads();
      await tester.pump();
    });

    testWidgets('tapping an item opens the viewer at that item', (
      tester,
    ) async {
      final events = items(3);
      await pumpIn(tester, gallery(events));

      await tester.tap(find.byType(AspectRatio).at(1));

      expect(opened, [same(events[1])]);
    });

    testWidgets('a failed item sits in its place and retries when tapped', (
      tester,
    ) async {
      final saved = File('${server.root.path}/photo.png')
        ..writeAsBytesSync(onePixelPng);
      final failure = FailedComposedSend(
        ComposedImage(path: saved.path, name: 'photo.png', caption: ''),
        gallery: const GalleryGroupRef(id: 'g', index: 1, count: 3),
      );
      await pumpIn(
        tester,
        gallery(
          [galleryItem('a', 0, 3), galleryItem('c', 2, 3)],
          failed: [failure],
        ),
      );

      await tester.tap(find.text('Retry'));

      expect(retried, [same(failure)]);
      expect(opened, isEmpty);
      expect(
        shownAt(tester, find.byType(GalleryFailedThumbnail)),
        screenWidth(tester) / 2,
      );
    });

    testWidgets('a failed item without a preview is a plain tile', (
      tester,
    ) async {
      const failure = FailedComposedSend(
        ComposedVideo(path: '/cache/clip.mp4', name: 'clip.mp4', caption: ''),
        gallery: GalleryGroupRef(id: 'g', index: 1, count: 2),
      );
      await pumpIn(
        tester,
        gallery([galleryItem('a', 0, 2)], failed: [failure]),
      );

      expect(find.text('Retry'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(GalleryFailedThumbnail),
          matching: find.byType(Image),
        ),
        findsNothing,
      );
    });

    testWidgets('an item still sending shows its preview and progress, and '
        'cannot be opened', (tester) async {
      final events = [
        galleryItem('g0', 0, 2, status: EventStatus.sending),
        galleryItem('g1', 1, 2),
      ];
      await pumpIn(tester, gallery(events, pending: [sending(events.first)]));

      await tester.tap(find.byType(AspectRatio).first);

      final spinner = tester.widget<MediaSpinner>(
        find.byType(MediaSpinner).first,
      );
      expect(spinner.value, 0.75);
      expect(opened, isEmpty);
    });

    testWidgets('an item not in the chat yet shows in its place, from its '
        'picked photo, with its progress, and cannot be opened', (
      tester,
    ) async {
      final picked = File('${server.root.path}/picked.png')
        ..writeAsBytesSync(onePixelPng);
      await pumpIn(
        tester,
        gallery(
          [galleryItem('a', 0, 3), galleryItem('c', 2, 3)],
          pending: [waiting(1, 3, path: picked.path)],
        ),
      );

      final tiles = find.byType(AspectRatio);
      expect(tiles, findsNWidgets(3));
      final middle = tiles.at(1);
      expect(
        find.descendant(of: middle, matching: find.byType(MediaImage)),
        findsOneWidget,
      );
      expect(
        tester
            .widget<MediaSpinner>(
              find.descendant(of: middle, matching: find.byType(MediaSpinner)),
            )
            .value,
        0.25,
      );

      await tester.tap(middle);
      expect(opened, isEmpty);
    });

    testWidgets('a gallery with nothing in the chat yet shows every item, '
        'without a time', (tester) async {
      await pumpIn(
        tester,
        GalleryMessage(
          events: const [],
          failed: const [],
          onRetry: retried.add,
          pending: [waiting(0, 2), waiting(1, 2)],
          mediaMeta: null,
          onOpen: opened.add,
        ),
      );

      expect(find.byType(AspectRatio), findsNWidgets(2));
      expect(find.byType(CircularProgressIndicator), findsNWidgets(2));
      expect(find.byType(MediaPill), findsNothing);
    });

    testWidgets('the count of the rest sits on the fourth tile even while '
        'that one is still on its way', (tester) async {
      await pumpIn(
        tester,
        gallery(
          [
            galleryItem('a', 0, 6),
            galleryItem('b', 1, 6),
            galleryItem('c', 2, 6),
          ],
          pending: [for (var i = 3; i < 6; i++) waiting(i, 6)],
        ),
      );

      final tiles = find.byType(AspectRatio);
      expect(tiles, findsNWidgets(4));
      expect(find.text('+2'), findsOneWidget);
      expect(
        find.descendant(of: tiles.last, matching: find.byType(MediaSpinner)),
        findsNothing,
      );
    });

    testWidgets('a sending item under the count shows no progress under it', (
      tester,
    ) async {
      final events = [
        for (var i = 0; i < 6; i++)
          galleryItem(
            'g$i',
            i,
            6,
            status: i == 3 ? EventStatus.sending : EventStatus.synced,
          ),
      ];
      await pumpIn(tester, gallery(events, pending: [sending(events[3])]));

      final tiles = find.byType(AspectRatio);
      expect(find.text('+2'), findsOneWidget);
      expect(
        find.descendant(of: tiles.last, matching: find.byType(MediaSpinner)),
        findsNothing,
      );
    });

    testWidgets('an item waiting its turn to send cannot be opened, while a '
        'sent one beside it can', (tester) async {
      final events = [
        galleryItem('g0', 0, 2),
        galleryItem('g1', 1, 2, status: EventStatus.sending),
      ];
      await pumpIn(tester, gallery(events));

      await tester.tap(find.byType(AspectRatio).at(1));
      await tester.tap(find.byType(AspectRatio).at(0));

      expect(opened, [same(events[0])]);
    });
  });

  testWidgets('a photo on its way is decoded no wider than the screen', (
    tester,
  ) async {
    await pumpIn(
      tester,
      PendingAttachmentTile(pendingSend: sending(media('photo'))),
    );

    expect(shownAt(tester, find.byType(PendingAttachmentTile)), isNull);
  });
}
