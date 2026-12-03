import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:zuno/core/matrix/database/send_outbox.dart';
import 'package:zuno/core/platform/platform_capabilities.dart';
import 'package:zuno/features/chat/data/composed_media.dart';
import 'package:zuno/features/chat/data/discarded_sends.dart';
import 'package:zuno/features/chat/data/room_sender.dart';

import '../../../helpers/fake_attachments.dart';
import '../../../helpers/fake_matrix.dart';
import '../../../helpers/native_method_calls.dart';
import '../../../helpers/platform_capabilities.dart';

void main() {
  late AttachmentServer server;
  late List<String> said;
  late Object? configFailure;
  late List<List<int>> uploaded;
  late List<Map<String, Object?>> posted;
  late List<Event> shown;
  late RoomSender sender;

  setUp(() async {
    said = [];
    configFailure = null;
    uploaded = [];
    posted = [];
    shown = [];
    silenceMethodChannels(['zuno/upload_service']);
    SharedPreferences.setMockInitialValues({});
    server = installAttachmentServer(database: SendingFakeDatabaseApi())
      ..respond = (request) async {
        final path = request.url.path;
        if (path.endsWith('/config')) {
          final failure = configFailure;
          if (failure != null) throw failure;
          return http.Response('{}', 200);
        }
        if (path.endsWith('/upload')) {
          uploaded.add(request.bodyBytes);
          return http.Response(
            jsonEncode({'content_uri': 'mxc://example.org/uploaded'}),
            200,
          );
        }
        if (path.contains('/send/')) {
          posted.add(jsonDecode(request.body) as Map<String, Object?>);
          return http.Response(jsonEncode({'event_id': r'$sent'}), 200);
        }
        return null;
      };
    server.room.partial = false;
    final timeline = server.client.onTimelineEvent.stream.listen(shown.add);
    addTearDown(timeline.cancel);
    sender = RoomSender(
      room: server.room,
      discarded: DiscardedSends(await SharedPreferences.getInstance()),
      reduceMediaSize: () => false,
      chatOpen: () => false,
      say: said.add,
    );
    addTearDown(sender.dispose);
  });

  Future<void> sendNotes() =>
      sender.sendFile(utf8.encode('notes'), name: 'notes.txt');

  test('a file goes out and says nothing', () async {
    await sendNotes();

    expect(said, isEmpty);
  });

  test(
    'a file that fails offline says so and to check the connection',
    () async {
      configFailure = const SocketException('offline');

      await sendNotes();

      expect(said, ['Not sent. Check your connection and try again.']);
    },
  );

  test('a file that fails online says only that it did not send', () async {
    configFailure = MatrixException.fromJson({
      'errcode': 'M_UNKNOWN',
      'error': 'no',
    });

    await sendNotes();

    expect(said, ['Not sent. Try again.']);
  });

  final recording = utf8.encode('ogg');

  Future<void> sendVoice() => sender.sendVoice(
    recording,
    duration: const Duration(seconds: 2),
    waveform: const [1, 2, 3],
  );

  Event lastVoice() =>
      shown.lastWhere((event) => event.messageType == MessageTypes.Audio);

  Future<Event> failVoice() async {
    configFailure = const SocketException('offline');
    await sendVoice();
    configFailure = null;
    return lastVoice();
  }

  test(
    'a voice message that fails offline says to check the connection',
    () async {
      await failVoice();

      expect(said, [
        'Voice message not sent. Check your connection and try again.',
      ]);
    },
  );

  test('a failed voice message sends again from what was recorded', () async {
    final failed = await failVoice();

    await sender.resend(failed);

    expect(uploaded, [recording]);
    expect(posted.single, containsPair('org.matrix.msc3245.voice', isMap));
    expect(posted.single, containsPair('url', 'mxc://example.org/uploaded'));
    expect(await unsentFileBytes(failed), isNull);
  });

  test(
    'a voice message sent again while still offline keeps what was recorded',
    () async {
      final failed = await failVoice();
      configFailure = const SocketException('offline');

      await sender.resend(failed);

      expect(uploaded, isEmpty);
      expect(await unsentFileBytes(failed), recording);
    },
  );

  test(
    'deleting a failed voice message lets go of what was recorded',
    () async {
      final failed = await failVoice();

      await sender.discardUnsent(failed);

      expect(await unsentFileBytes(failed), isNull);
    },
  );

  File temporaryCopy(String name) =>
      File('${server.temporaryDirectory.path}/picker-$name/$name')
        ..createSync(recursive: true);

  test('a copy joining a hold stays until the hold ends', () async {
    final copy = temporaryCopy('added.jpg');
    final release = Completer<void>();

    final held = sender.holdCopies([], (hold) async {
      hold(copy.path);
      await release.future;
    });
    await pumpEventQueue();
    expect(copy.existsSync(), isTrue);

    release.complete();
    await held;
    expect(copy.existsSync(), isFalse);
  });

  test('a copy joining a hold that has ended is removed at once', () async {
    final copy = temporaryCopy('late.jpg');
    late void Function(String path) lateHold;
    await sender.holdCopies([], (hold) async => lateHold = hold);

    lateHold(copy.path);
    await pumpEventQueue();

    expect(copy.existsSync(), isFalse);
  });

  group('a gallery', () {
    late List<Completer<void>> heldUploads;
    late List<String> videoProbes;

    setUp(() {
      ambientCapabilities = capabilitiesLike(
        androidCapabilities,
        nativeImageResize: false,
        nativeVideoTools: true,
      );
      heldUploads = [];
      videoProbes = [];
      final respond = server.respond!;
      server.respond = (request) async {
        if (request.url.path.endsWith('/upload')) {
          final held = Completer<void>();
          heldUploads.add(held);
          await held.future;
        }
        if (request.url.path.contains('/redact/')) {
          return http.Response(jsonEncode({'event_id': r'$redacted'}), 200);
        }
        return respond(request);
      };
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const video = MethodChannel('zuno/video');
      messenger.setMockMethodCallHandler(video, (call) async {
        final args = call.arguments as Map;
        switch (call.method) {
          case 'probe':
            videoProbes.add(args['path'] as String);
            return {
              'width': 480,
              'height': 270,
              'durationMs': 5000,
              'bitrate': 400000,
              'videoCodec': 'video/avc',
              'audioCodec': 'audio/mp4a-latm',
            };
          case 'remux':
            File(args['output'] as String).writeAsBytesSync([0, 0, 0, 24]);
            return true;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(video, null));
    });

    ComposedImage photo(String name) => ComposedImage(
      path:
          (temporaryCopy(name)..writeAsBytesSync(
                img.encodeJpg(img.Image(width: 64, height: 48)),
              ))
              .path,
      name: name,
      caption: '',
    );

    ComposedVideo video(String name) => ComposedVideo(
      path: (temporaryCopy(name)..writeAsBytesSync([0, 0, 0, 24])).path,
      name: name,
      caption: '',
    );

    Future<void> releaseAll(Future<void> sending) async {
      while (true) {
        for (final held in heldUploads) {
          if (!held.isCompleted) held.complete();
        }
        await pumpEventQueue();
        if (heldUploads.every((held) => held.isCompleted)) break;
      }
      await sending;
    }

    test('shows every item in its place at once', () async {
      final sending = sender.sendComposed([
        for (var i = 0; i < 5; i++) photo('$i.jpg'),
      ]);
      await pumpEventQueue();

      expect(
        [for (final send in sender.pending.value) send.gallery!.index],
        [0, 1, 2, 3, 4],
      );
      expect(sender.sendingGalleryIds, hasLength(1));

      await releaseAll(sending);
      expect(sender.pending.value, isEmpty);
      expect(sender.sendingGalleryIds, isEmpty);
      expect(posted, hasLength(5));
    });

    test('a photo waiting its turn shows from its picked file', () async {
      final picked = photo('a.jpg');
      final sending = sender.sendComposed([picked, photo('b.jpg')]);
      await pumpEventQueue();

      expect(sender.pending.value.first.previewPath, picked.path);

      await releaseAll(sending);
    });

    test('sends three at a time, and the next starts as one is done', () async {
      final sending = sender.sendComposed([
        for (var i = 0; i < 5; i++) photo('$i.jpg'),
      ]);
      await pumpEventQueue();
      expect(heldUploads, hasLength(3));

      heldUploads.first.complete();
      await pumpEventQueue();
      expect(heldUploads, hasLength(4));

      await releaseAll(sending);
    });

    test('prepares one video at a time beside the photos', () async {
      final sending = sender.sendComposed([
        video('a.mp4'),
        video('b.mp4'),
        photo('c.jpg'),
      ]);
      await pumpEventQueue();
      expect(videoProbes, hasLength(1));
      expect(heldUploads, hasLength(2));

      for (final held in [...heldUploads]) {
        held.complete();
      }
      await pumpEventQueue(times: 100);
      expect(videoProbes, hasLength(2));

      await releaseAll(sending);
    });

    test('deleting it drops the items still waiting at once, and they never '
        'go', () async {
      final shown = <Event>[];
      final sub = server.client.onTimelineEvent.stream.listen(shown.add);
      addTearDown(sub.cancel);
      final sending = sender.sendComposed([
        for (var i = 0; i < 5; i++) photo('$i.jpg'),
      ]);
      await pumpEventQueue();

      await sender.dropGalleries([shown.firstWhere((e) => e.status.isSending)]);

      expect(sender.pending.value, isEmpty);
      expect(sender.sendingGalleryIds, isEmpty);
      await releaseAll(sending);
      expect(heldUploads, hasLength(3));
    });
  });
}
