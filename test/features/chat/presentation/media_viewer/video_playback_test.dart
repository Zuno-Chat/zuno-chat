import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';

import 'package:zuno/core/matrix/media/media_audio_session.dart';
import 'package:zuno/core/platform/platform_capabilities.dart';

import 'package:zuno/features/chat/presentation/media_viewer/video_playback.dart';

import '../../../../helpers/fake_attachments.dart';
import '../../../../helpers/fake_audio_session.dart';
import '../../../../helpers/fake_video_player.dart';
import '../../../../helpers/platform_capabilities.dart';
import '../../../../helpers/pump_until.dart';

void main() {
  late AttachmentServer server;
  late FakeVideoPlayer player;

  setUp(() {
    server = installAttachmentServer();
    player = installFakeVideoPlayer();
  });

  Event clip(String id) => server.video(eventId: id);

  testWidgets('start loads, then plays', (tester) async {
    final playback = await startedPlayback(tester, clip(r'$start'));

    expect(player.calls, contains('play'));
    expect(playback.playing, isTrue);
    expect(playback.controller!.value.duration, const Duration(seconds: 42));
    playback.dispose();
  });

  testWidgets('togglePlay pauses and resumes', (tester) async {
    final playback = await startedPlayback(tester, clip(r'$toggle'));

    playback.togglePlay();
    await tester.pump();
    expect(player.calls.last, 'pause');
    expect(playback.playing, isFalse);

    playback.togglePlay();
    await tester.pump();
    expect(player.calls, contains('play'));
    expect(playback.playing, isTrue);
    playback.dispose();
  });

  testWidgets('muted sets the volume to 0, and back to 1', (tester) async {
    final playback = await startedPlayback(tester, clip(r'$mute'));

    playback.muted = true;
    await tester.pump();
    expect(player.calls.last, 'volume 0.0');

    playback.muted = false;
    await tester.pump();
    expect(player.calls.last, 'volume 1.0');
    playback.dispose();
  });

  testWidgets('a playback created muted starts silent', (tester) async {
    final playback = VideoPlayback.event(
      clip(r'$silent'),
      muted: true,
      audio: fakeMediaAudioSession(FakeAudioSessionPort()),
    );
    await playback.start();
    await pumpUntil(
      tester,
      () => player.calls.contains('play'),
      reason: 'the video to play',
    );

    final beforePlay = player.calls.sublist(0, player.calls.indexOf('play'));
    expect(
      beforePlay.lastWhere((call) => call.startsWith('volume')),
      'volume 0.0',
    );
    playback.dispose();
  });

  testWidgets('dispose disposes the player', (tester) async {
    final playback = await startedPlayback(tester, clip(r'$dispose'));

    playback.dispose();

    await pumpUntil(
      tester,
      () => player.calls.contains('dispose'),
      reason: 'the player to be disposed',
    );
  });

  group('sound', () {
    late FakeAudioSessionPort port;
    late MediaAudioSession audio;

    setUp(() {
      port = FakeAudioSessionPort();
      audio = fakeMediaAudioSession(port);
    });

    testWidgets('the player leaves audio focus to the app', (tester) async {
      final playback = await startedPlayback(
        tester,
        clip(r'$focus'),
        audio: audio,
      );

      expect(player.calls, contains('mixWithOthers true'));
      playback.dispose();
    });

    testWidgets('playing with sound holds the media session, and pausing '
        'gives it back', (tester) async {
      final playback = await startedPlayback(
        tester,
        clip(r'$session'),
        audio: audio,
      );
      expect(port.log, ['configure video', 'active']);

      playback.togglePlay();
      await tester.pump();
      expect(port.log.last, 'inactive');

      playback.dispose();
    });

    testWidgets('muting gives the session back, and unmuting takes it again', (
      tester,
    ) async {
      final playback = await startedPlayback(
        tester,
        clip(r'$muting'),
        audio: audio,
      );

      playback.muted = true;
      await tester.pump();
      expect(port.log.last, 'inactive');

      playback.muted = false;
      await tester.pump();
      expect(port.log.last, 'active');

      playback.dispose();
    });

    testWidgets('a muted video leaves the session alone', (tester) async {
      final playback = await startedPlayback(
        tester,
        clip(r'$silent-session'),
        muted: true,
        audio: audio,
      );

      expect(port.log, isEmpty);
      playback.dispose();
    });

    testWidgets('an interruption pauses the video', (tester) async {
      final playback = await startedPlayback(
        tester,
        clip(r'$interrupted'),
        audio: audio,
      );

      port.interrupt();
      await tester.pump();

      expect(player.calls.last, 'pause');
      expect(playback.playing, isFalse);
      playback.dispose();
    });
  });
  group('after the video ends', () {
    Future<VideoPlayback> ended(WidgetTester tester, String id) async {
      final playback = await startedPlayback(tester, clip(id));
      player.finish();
      await pumpUntil(
        tester,
        () => playback.controller!.value.isCompleted && !playback.playing,
        reason: 'the video to end',
      );
      return playback;
    }

    testWidgets('Play opens a fresh player and plays it from the start', (
      tester,
    ) async {
      final playback = await ended(tester, r'$replay');
      final first = playback.controller;

      playback.togglePlay();
      await pumpUntil(
        tester,
        () => playback.playing,
        reason: 'the replay to play',
      );

      expect(playback.controller, isNot(same(first)));
      expect(player.opened, hasLength(2));
      expect(player.calls, contains('dispose'));
      expect(playback.controller!.value.position, Duration.zero);
      playback.dispose();
    });

    testWidgets('a seek opens a fresh player at that point, paused', (
      tester,
    ) async {
      final playback = await ended(tester, r'$replay-seek');
      final first = playback.controller;

      unawaited(playback.seekTo(const Duration(seconds: 10)));
      await pumpUntil(
        tester,
        () => player.calls.contains('seek 10000'),
        reason: 'the fresh player to seek',
      );

      expect(playback.controller, isNot(same(first)));
      expect(playback.playing, isFalse);
      expect(playback.controller!.value.position, const Duration(seconds: 10));
      playback.dispose();
    });

    testWidgets('where the player can replay, Play rewinds the same player', (
      tester,
    ) async {
      ambientCapabilities = capabilitiesLike(
        androidCapabilities,
        videoReplayNeedsNewPlayer: false,
      );
      final playback = await ended(tester, r'$replay-same');
      final first = playback.controller;

      playback.togglePlay();
      await pumpUntil(
        tester,
        () => playback.playing,
        reason: 'the replay to play',
      );

      expect(playback.controller, same(first));
      expect(player.opened, hasLength(1));
      expect(player.calls, containsAllInOrder(['seek 0', 'play']));
      playback.dispose();
    });

    testWidgets('a fresh player that does not open says so, and trying '
        'again opens one', (tester) async {
      final playback = await ended(tester, r'$replay-fails');
      player.unplayable.add(player.opened.first);

      playback.togglePlay();
      await pumpUntil(
        tester,
        () => playback.error != null,
        reason: 'the fresh player to fail',
      );
      expect(playback.playing, isFalse);

      player.unplayable.clear();
      unawaited(playback.start());
      await pumpUntil(
        tester,
        () => playback.playing,
        reason: 'the retry to play',
      );
      expect(playback.error, isNull);
      expect(player.opened, hasLength(3));
      playback.dispose();
    });

    testWidgets('closing while the fresh player opens disposes it', (
      tester,
    ) async {
      final playback = await ended(tester, r'$replay-closed');
      player.loadGate = Completer<void>();

      playback.togglePlay();
      await pumpUntil(
        tester,
        () => player.opened.length == 2,
        reason: 'the fresh player to start opening',
      );
      playback.dispose();
      player.loadGate!.complete();

      await pumpUntil(
        tester,
        () => player.calls.where((call) => call == 'dispose').length == 2,
        reason: 'both players to be disposed',
      );
    });
  });
}
