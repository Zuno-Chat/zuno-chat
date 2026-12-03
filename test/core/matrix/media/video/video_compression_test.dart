import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:zuno/core/matrix/media/media_processing_exception.dart';
import 'package:zuno/core/matrix/media/video/video_compression.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const compressor = MethodChannel('light_compressor');
  const progress = EventChannel('compression/stream');

  late List<Map<Object?, Object?>> requests;
  late Future<Object?> Function() answer;

  setUp(() {
    requests = [];
    answer = () async => jsonEncode({'onSuccess': '/cache/out.mp4'});
    messenger.setMockMethodCallHandler(compressor, (call) async {
      requests.add(call.arguments as Map<Object?, Object?>);
      return answer();
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(compressor, null);
      messenger.setMockStreamHandler(progress, null);
    });
  });

  Future<String> reencode({
    int? width = 1280,
    int? height = 720,
    void Function(double fraction)? onProgress,
  }) => reencodeVideo(
    '/videos/in.mp4',
    width: width,
    height: height,
    bitrateMbps: 3,
    onProgress: onProgress,
  );

  test('hands back the re-encoded file', () async {
    expect(await reencode(), '/cache/out.mp4');

    final request = requests.single;
    expect(request['path'], '/videos/in.mp4');
    expect(request['videoBitrateInMbps'], 3);
    expect(request['videoQuality'], 'medium');
    expect(request['isSharedStorage'], isFalse);
    expect(request['saveInGallery'], isFalse);
    expect(request['isMinBitrateCheckEnabled'], isFalse);
  });

  test('asks for portrait video in the encoder\'s raw orientation', () async {
    await reencode(width: 720, height: 1280);

    expect(requests.single['videoWidth'], 1280);
    expect(requests.single['videoHeight'], 720);
  });

  test('reports progress as a fraction, capped at done', () async {
    messenger.setMockStreamHandler(
      progress,
      MockStreamHandler.inline(
        onListen: (_, sink) {
          sink.success(50.0);
          sink.success(140.0);
        },
      ),
    );
    answer = () async {
      await pumpEventQueue();
      return jsonEncode({'onSuccess': '/cache/out.mp4'});
    };
    final fractions = <double>[];

    await reencode(onProgress: fractions.add);

    expect(fractions, [0.5, 1.0]);
  });

  for (final (label, response) in [
    ('the encoder fails', {'onFailure': 'codec error'}),
    ('the encoding is cancelled', {'onCancelled': true}),
    ('the encoder answers nothing useful', <String, Object?>{}),
  ]) {
    test('says the video cannot be sent when $label', () async {
      answer = () async => jsonEncode(response);

      await expectLater(reencode(), throwsA(same(videoSendFailure)));
    });
  }

  test('a second video waits for the encoder to finish the first, even when '
      'the first fails', () async {
    final first = Completer<Object?>();
    answer = () => first.future;

    final failing = expectLater(reencode(), throwsA(same(videoSendFailure)));
    final second = reencode();
    await pumpEventQueue();
    expect(requests, hasLength(1));

    answer = () async => jsonEncode({'onSuccess': '/cache/out.mp4'});
    first.complete(jsonEncode({'onFailure': 'codec error'}));
    await failing;

    expect(await second, '/cache/out.mp4');
    expect(requests, hasLength(2));
  });

  test('says the video cannot be sent when the encoder crashes', () async {
    answer = () async => throw PlatformException(code: 'crash');

    await expectLater(reencode(), throwsA(isA<MediaProcessingException>()));
  });
}
