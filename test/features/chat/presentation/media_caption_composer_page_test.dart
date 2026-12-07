import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/matrix/media/media_audio_session.dart';
import 'package:zuno/core/settings/app_preferences_provider.dart';
import 'package:zuno/core/ui/keep_clear.dart';
import 'package:zuno/core/ui/page_dots.dart';
import 'package:zuno/features/chat/presentation/caption_bar.dart';
import 'package:zuno/features/chat/presentation/media_caption_composer_page.dart';
import 'package:zuno_emoji/zuno_emoji.dart';

import '../../../helpers/fake_audio_session.dart';
import '../../../helpers/fake_emoji.dart';
import '../../../helpers/fake_video_player.dart';
import '../../../helpers/pump_until.dart';
import '../../../helpers/route_launcher.dart';
import '../../../helpers/zoom_gestures.dart';

void main() {
  late FakeVideoPlayer player;
  late FakeAudioSessionPort port;
  List<ComposedMedia>? result;
  var closed = false;

  setUp(() {
    player = installFakeVideoPlayer();
    port = FakeAudioSessionPort();
    result = null;
    closed = false;
  });

  Future<void> open(
    WidgetTester tester,
    List<PickedMedia> items, {
    bool settle = true,
    Future<PickedMedia?> Function()? add,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mediaAudioSessionProvider.overrideWithValue(
            fakeMediaAudioSession(port),
          ),
          sharedPreferencesProvider.overrideWithValue(preferences),
          fakeEmojiCatalog,
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: routeLauncher<List<ComposedMedia>>(
            (_) => MediaCaptionComposerPage(
              items: items,
              onAdd: add ?? () async => null,
            ),
            onResult: (composed) {
              result = composed;
              closed = true;
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }
  }

  Future<void> swipeNext(WidgetTester tester) async {
    await tester.drag(find.byType(PageView), const Offset(-800, 0));
    await tester.pumpAndSettle();
  }

  PickedImage photo(String name) =>
      PickedImage(name: name, path: '/picked/$name');

  PickedVideo clip(String name) =>
      PickedVideo(name: name, path: '/cache/$name');

  testWidgets('one photo asks for a caption with no page dots and sends it '
      'trimmed', (tester) async {
    await open(tester, [photo('a.jpg')]);

    expect(find.text('Add a caption'), findsOneWidget);
    expect(find.byTooltip('Send'), findsOneWidget);
    expect(find.byType(PageDots), findsNothing);

    await tester.enterText(find.byType(TextField), ' sunset  ');
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();

    final image = result!.single as ComposedImage;
    expect(
      (image.path, image.name, image.caption),
      ('/picked/a.jpg', 'a.jpg', 'sunset'),
    );
  });

  testWidgets('one photo with no caption sends an empty one', (tester) async {
    await open(tester, [photo('a.jpg')]);

    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();

    expect(result!.single.caption, '');
  });

  testWidgets('several photos show their place, each keeping its own '
      'caption, in order', (tester) async {
    await open(tester, [photo('a.jpg'), photo('b.jpg')]);

    expect(find.text('1 of 2'), findsOneWidget);
    expect(find.byType(PageDots), findsOneWidget);
    expect(find.byTooltip('Send all'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'first');
    await swipeNext(tester);
    expect(find.text('2 of 2'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '',
    );
    await tester.enterText(find.byType(TextField), 'second');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(
      [for (final item in result!) (item.name, item.caption)],
      [('a.jpg', 'first'), ('b.jpg', 'second')],
    );
  });

  testWidgets('an added video goes last and shows, earlier captions kept, '
      'and goes out with the rest', (tester) async {
    await open(tester, [photo('a.jpg')], add: () async => clip('b.mp4'));
    await tester.enterText(find.byType(TextField), 'first');

    await tester.tap(find.byTooltip('Add photo or video'));
    await tester.pumpAndSettle();

    expect(find.text('2 of 2'), findsOneWidget);
    expect(player.opened, ['file:///cache/b.mp4']);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '',
    );
    await tester.tap(find.byTooltip('Send all'));
    await tester.pumpAndSettle();
    expect(
      [for (final item in result!) (item.name, item.caption)],
      [('a.jpg', 'first'), ('b.mp4', '')],
    );
  });

  testWidgets('nothing added leaves the screen as it was', (tester) async {
    await open(tester, [photo('a.jpg')], add: () async => null);

    await tester.tap(find.byTooltip('Add photo or video'));
    await tester.pumpAndSettle();

    expect(find.text('Add a caption'), findsOneWidget);
    expect(find.byType(PageDots), findsNothing);
  });

  testWidgets('adding pauses a playing preview', (tester) async {
    await open(tester, [clip('clip.mp4')], add: () async => null);
    await tester.tap(find.byType(VideoPlayer));
    await tester.pump();

    await tester.tap(find.byTooltip('Add photo or video'));
    await tester.pumpAndSettle();

    expect(player.calls.last, 'pause');
  });

  testWidgets('only photos offer to remove this photo', (tester) async {
    await open(tester, [photo('a.jpg'), photo('b.jpg')]);

    expect(find.byTooltip('Remove this photo'), findsOneWidget);
  });

  testWidgets('photos with a video offer to remove this item', (tester) async {
    await open(tester, [photo('a.jpg'), clip('b.mp4')]);

    expect(find.byTooltip('Remove this item'), findsOneWidget);
  });

  testWidgets('the floating call window keeps clear of the caption bar', (
    tester,
  ) async {
    await open(tester, [photo('a.png')]);

    expect(
      find.ancestor(
        of: find.byTooltip('Send'),
        matching: find.byType(KeepClearArea),
      ),
      findsOneWidget,
    );
  });

  testWidgets('one video loads and shows ready to play', (tester) async {
    await open(tester, [clip('clip.mp4')]);

    expect(player.opened, ['file:///cache/clip.mp4']);
    expect(find.text('Add a caption'), findsOneWidget);
    expect(find.byType(VideoPlayer), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
  });

  testWidgets('a video shows a spinner until it loads', (tester) async {
    player.loadGate = Completer();
    await open(tester, [clip('clip.mp4')], settle: false);

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(VideoPlayer), findsNothing);

    player.loadGate!.complete();
    await tester.pumpAndSettle();

    expect(find.byType(VideoPlayer), findsOneWidget);
  });

  testWidgets('a tap plays the video, another pauses it', (tester) async {
    await open(tester, [clip('clip.mp4')]);

    await tester.tap(find.byType(VideoPlayer));
    await tester.pump();
    expect(player.calls, contains('play'));
    expect(find.byIcon(Icons.play_arrow), findsNothing);

    await tester.tap(find.byType(VideoPlayer));
    await tester.pump();
    expect(player.calls.last, 'pause');
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
  });

  testWidgets('a preview that ended plays again from a fresh player', (
    tester,
  ) async {
    await open(tester, [clip('clip.mp4')]);
    await tester.tap(find.byType(VideoPlayer));
    await tester.pump();
    player.finish();
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);

    await tester.tap(find.byType(VideoPlayer));
    await tester.pumpAndSettle();

    expect(player.opened, hasLength(2));
    expect(find.byIcon(Icons.play_arrow), findsNothing);
    await pumpUntil(
      tester,
      () => player.calls.contains('dispose'),
      reason: 'the ended player to be let go',
    );
  });

  testWidgets('the preview leaves audio focus to the app', (tester) async {
    await open(tester, [clip('clip.mp4')]);

    expect(player.calls, contains('mixWithOthers true'));
  });

  testWidgets('playing the preview holds the media session, and pausing '
      'gives it back', (tester) async {
    await open(tester, [clip('clip.mp4')]);

    await tester.tap(find.byType(VideoPlayer));
    await tester.pump();
    expect(port.log, ['configure video', 'active']);

    await tester.tap(find.byType(VideoPlayer));
    await tester.pump();
    expect(port.log.last, 'inactive');
  });

  testWidgets('closing the screen while the preview plays gives the media '
      'session back', (tester) async {
    await open(tester, [clip('clip.mp4')]);
    await tester.tap(find.byType(VideoPlayer));
    await tester.pump();

    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(port.log.last, 'inactive');
  });

  testWidgets('an interruption pauses the preview', (tester) async {
    await open(tester, [clip('clip.mp4')]);
    await tester.tap(find.byType(VideoPlayer));
    await tester.pump();

    port.interrupt();
    await tester.pump();

    expect(player.calls.last, 'pause');
  });

  testWidgets('one video goes out with its size, length and trimmed '
      'caption', (tester) async {
    await open(tester, [clip('clip.mp4')]);

    await tester.enterText(find.byType(TextField), '  at the lake ');
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();

    final video = result!.single as ComposedVideo;
    expect(
      (video.path, video.name, video.caption),
      ('/cache/clip.mp4', 'clip.mp4', 'at the lake'),
    );
    expect((video.width, video.height, video.durationMs), (1280, 720, 42000));
  });

  testWidgets('a video sent before it loads claims no size or length', (
    tester,
  ) async {
    player.loadGate = Completer();
    await open(tester, [clip('clip.mp4')], settle: false);

    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final video = result!.single as ComposedVideo;
    expect((video.width, video.height, video.durationMs), (null, null, null));
  });

  testWidgets('removing the only remaining item pops with no result (cancel)', (
    tester,
  ) async {
    await open(tester, [photo('only.jpg')]);

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();

    expect(closed, isTrue);
    expect(result, isNull);
  });

  testWidgets('removing one of several items drops it from the sent result', (
    tester,
  ) async {
    await open(tester, [photo('removed.jpg'), photo('kept.jpg')]);

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();

    expect(find.text('Add a caption'), findsOneWidget);
    expect(find.byTooltip('Send'), findsOneWidget);
    expect(find.byType(PageDots), findsNothing);

    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();

    expect(result!.single.name, 'kept.jpg');
  });

  testWidgets('a photo and a video go out in order, each with its own '
      'caption, the video with its size and length', (tester) async {
    await open(tester, [
      photo('a.jpg'),
      const PickedVideo(name: 'b.mp4', path: '/cache/b.mp4'),
    ]);
    expect(find.byTooltip('Send all'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'photo');
    await swipeNext(tester);
    expect(find.byType(VideoPlayer), findsOneWidget);
    await tester.enterText(find.byType(TextField), ' video ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    final image = result![0] as ComposedImage;
    expect((image.name, image.caption), ('a.jpg', 'photo'));
    final video = result![1] as ComposedVideo;
    expect(
      (video.path, video.name, video.caption),
      ('/cache/b.mp4', 'b.mp4', 'video'),
    );
    expect((video.width, video.height, video.durationMs), (1280, 720, 42000));
  });

  testWidgets('a video off screen that cannot play raises no error, and '
      'says so once shown', (tester) async {
    player.unplayable.add('broken.mp4');
    await open(tester, [
      photo('a.jpg'),
      const PickedVideo(name: 'broken.mp4', path: '/cache/broken.mp4'),
    ]);

    expect(tester.takeException(), isNull);

    await swipeNext(tester);

    expect(find.text('This video cannot be previewed.'), findsOneWidget);
    await tester.tap(find.byTooltip('Send all'));
    await tester.pumpAndSettle();

    expect((result![1] as ComposedVideo).durationMs, isNull);
  });

  List<String> opened() => [
    for (final uri in player.opened) uri.split('/').last,
  ];

  int disposed() => player.calls.where((c) => c == 'dispose').length;

  int playersHeld() => player.opened.length - disposed();

  Future<void> untilDisposed(WidgetTester tester, int count) => pumpUntil(
    tester,
    () => disposed() >= count,
    reason: '$count players to be let go',
  );

  testWidgets('swiping on while the preview is starting leaves the closed '
      'player alone', (tester) async {
    final configuring = Completer<void>();
    port.holdConfigure = configuring;
    await open(tester, [clip('a.mp4'), clip('b.mp4')]);

    await tester.tap(find.byType(VideoPlayer));
    await swipeNext(tester);
    await untilDisposed(tester, 1);
    configuring.complete();
    await tester.pump();

    expect(port.log.last, 'inactive');
  });

  testWidgets('only the video on screen holds a player', (tester) async {
    await open(tester, [clip('a.mp4'), clip('b.mp4'), clip('c.mp4')]);

    expect(opened(), ['a.mp4']);
    expect(playersHeld(), 1);

    await swipeNext(tester);
    await untilDisposed(tester, 1);

    expect(opened(), ['a.mp4', 'b.mp4']);
    expect(playersHeld(), 1);
    expect(find.byType(VideoPlayer), findsOneWidget);
  });

  testWidgets('a photo on screen holds no player', (tester) async {
    await open(tester, [photo('a.jpg'), clip('b.mp4')]);

    expect(opened(), isEmpty);

    await swipeNext(tester);
    await tester.drag(find.byType(PageView), const Offset(800, 0));
    await tester.pumpAndSettle();

    await untilDisposed(tester, 1);

    expect(find.text('1 of 2'), findsOneWidget);
    expect(playersHeld(), 0);
  });

  testWidgets('a video swiped past keeps its size and length, one never '
      'shown claims none', (tester) async {
    await open(tester, [clip('a.mp4'), clip('b.mp4'), clip('c.mp4')]);

    await swipeNext(tester);
    await tester.tap(find.byTooltip('Send all'));
    await tester.pumpAndSettle();

    final sizes = [
      for (final video in result!.cast<ComposedVideo>())
        (video.width, video.height, video.durationMs),
    ];
    expect(sizes, [(1280, 720, 42000), (1280, 720, 42000), (null, null, null)]);
  });

  testWidgets('removing the video on screen lets its player go', (
    tester,
  ) async {
    await open(tester, [clip('a.mp4'), photo('b.jpg')]);

    await tester.tap(find.byTooltip('Remove this item'));
    await tester.pumpAndSettle();
    await untilDisposed(tester, 1);

    expect(playersHeld(), 0);
    expect(find.text('Add a caption'), findsOneWidget);
  });

  testWidgets('closing the screen sends nothing and lets the player go', (
    tester,
  ) async {
    await open(tester, [clip('a.mp4'), clip('b.mp4')]);

    await tester.pageBack();
    await tester.pumpAndSettle();

    await untilDisposed(tester, 1);

    expect(closed, isTrue);
    expect(result, isNull);
    expect(playersHeld(), 0);
  });

  testWidgets('removing the last item steps back to the one before', (
    tester,
  ) async {
    await open(tester, [
      photo('a.jpg'),
      photo('b.jpg'),
      const PickedVideo(name: 'c.mp4', path: '/cache/c.mp4'),
    ]);
    await swipeNext(tester);
    await tester.enterText(find.byType(TextField), 'keep me');
    await swipeNext(tester);
    expect(find.text('3 of 3'), findsOneWidget);

    await tester.tap(find.byTooltip('Remove this item'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('2 of 2'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'keep me',
    );

    await tester.tap(find.byTooltip('Send all'));
    await tester.pumpAndSettle();

    expect(result, hasLength(2));
    expect(result!.whereType<ComposedVideo>(), isEmpty);
  });

  Future<void> pinchSideways(WidgetTester tester) async {
    final center = tester.getCenter(find.byType(PageView));
    await pinch(
      tester,
      from: [center, center - const Offset(60, 0)],
      to: [center, center - const Offset(240, 0)],
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a pinch zooms a photo even when one finger moves sideways, '
      'a zoomed photo stays on its page, and zoomed out it swipes again', (
    tester,
  ) async {
    await open(tester, [photo('a.jpg'), photo('b.jpg')]);

    await pinchSideways(tester);
    expect(find.text('1 of 2'), findsOneWidget);
    await swipeNext(tester);
    expect(find.text('1 of 2'), findsOneWidget);

    await doubleTapAt(tester, tester.getCenter(find.byType(PageView)));
    await swipeNext(tester);
    expect(find.text('2 of 2'), findsOneWidget);
  });

  testWidgets('removing a zoomed photo leaves the next one swipeable', (
    tester,
  ) async {
    await open(tester, [photo('a.jpg'), photo('b.jpg'), photo('c.jpg')]);
    await pinchSideways(tester);

    await tester.tap(find.byTooltip('Remove this photo'));
    await tester.pumpAndSettle();
    expect(find.text('1 of 2'), findsOneWidget);

    await swipeNext(tester);
    expect(find.text('2 of 2'), findsOneWidget);
  });

  testWidgets('the caption gets the emoji list too', (tester) async {
    await open(tester, [photo('a.jpg')]);

    await showEmojiList(tester);
    await tester.tap(
      find.descendant(of: find.byType(EmojiPicker), matching: find.text('😀')),
    );
    await tester.pump();

    final caption = tester.widget<TextField>(
      find.descendant(
        of: find.byType(CaptionBar),
        matching: find.byType(TextField),
      ),
    );
    expect(caption.controller!.text, '😀');
  });

  testWidgets('searching emoji sideways with the keyboard up still fits', (
    tester,
  ) async {
    final ratio = tester.view.devicePixelRatio;
    tester.view.physicalSize = const Size(844, 390) * ratio;
    addTearDown(tester.view.reset);
    await open(tester, [photo('a.jpg'), photo('b.jpg')]);
    await showEmojiList(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(EmojiPicker),
        matching: find.byTooltip('Search emoji'),
      ),
    );
    tester.view.viewInsets = FakeViewPadding(bottom: 200 * ratio);
    await tester.pump();
    await tester.pump();

    expect(tester.takeException(), isNull);
  });
}
