import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:zuno/core/matrix/sending/upload_foreground_service.dart';

import '../../../helpers/platform_capabilities.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('zuno/upload_service');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  late UploadForegroundService service;

  setUp(() {
    calls = [];
    service = UploadForegroundService.forTest();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  List<String> methods() => calls.map((c) => c.method).toList();

  test(
    'the first acquire starts the service, the last release stops it',
    () async {
      await service.acquire();
      await service.acquire();
      expect(methods(), ['start']);
      await service.release();
      expect(methods(), ['start']);
      await service.release();
      expect(methods(), ['start', 'stop']);
    },
  );

  test('a release without a matching acquire does nothing', () async {
    await service.release();
    expect(calls, isEmpty);
    await service.acquire();
    expect(methods(), ['start']);
  });

  test('progress posts the label and a whole percent', () async {
    await service.acquire();
    await service.updateProgress(
      'a',
      label: 'Uploading photo…',
      fraction: 0.256,
    );
    expect(calls.last.method, 'update');
    expect(calls.last.arguments, {'label': 'Uploading photo…', 'percent': 26});
  });

  test('an unknown fraction posts a null percent', () async {
    await service.acquire();
    await service.updateProgress(
      'a',
      label: 'Compressing video…',
      fraction: null,
    );
    expect(calls.last.arguments, {
      'label': 'Compressing video…',
      'percent': null,
    });
  });

  test('repeats of the same label and percent are not re-sent', () async {
    await service.acquire();
    await service.updateProgress('a', label: 'Uploading…', fraction: 0.101);
    await service.updateProgress('a', label: 'Uploading…', fraction: 0.104);
    await service.updateProgress('a', label: 'Uploading…', fraction: 0.11);
    expect(methods(), ['start', 'update', 'update']);
  });

  test('several sends at once post one Sending… with their overall '
      'progress', () async {
    await service.acquire();
    await service.updateProgress('a', label: 'Uploading photo…', fraction: 0.5);
    await service.updateProgress(
      'b',
      label: 'Compressing video…',
      fraction: null,
    );
    expect(calls.last.arguments, {'label': 'Sending…', 'percent': 25});

    await service.updateProgress('b', label: 'Uploading video…', fraction: 1);
    expect(calls.last.arguments, {'label': 'Sending…', 'percent': 75});
  });

  test('once one of two sends ends, the one left shows as itself', () async {
    await service.acquire();
    await service.updateProgress('a', label: 'Uploading photo…', fraction: 0.5);
    await service.updateProgress('b', label: 'Uploading video…', fraction: 0.1);

    await service.endProgress('a');

    expect(calls.last.arguments, {'label': 'Uploading video…', 'percent': 10});
  });

  test('progress is dropped while nothing holds the service', () async {
    await service.updateProgress('a', label: 'Uploading…', fraction: 0.5);
    expect(calls, isEmpty);
  });

  test('a fresh hold forgets the previous send\'s last progress', () async {
    await service.acquire();
    await service.updateProgress('a', label: 'Uploading…', fraction: 0.5);
    await service.release();
    await service.acquire();
    await service.updateProgress('a', label: 'Uploading…', fraction: 0.5);
    expect(methods(), ['start', 'update', 'stop', 'start', 'update']);
  });

  test('with android capabilities the service is held natively', () async {
    final android = UploadForegroundService.forTest(
      capabilities: androidCapabilities,
    );
    await android.acquire();
    await android.updateProgress('a', label: 'Uploading…', fraction: 0.5);
    await android.release();
    expect(methods(), ['start', 'update', 'stop']);
  });

  test('with iOS capabilities the upload is held natively too', () async {
    final ios = UploadForegroundService.forTest(capabilities: iosCapabilities);
    await ios.acquire();
    await ios.updateProgress('a', label: 'Uploading…', fraction: 0.5);
    await ios.release();
    expect(methods(), ['start', 'update', 'stop']);
  });

  test('without a native hold every call is a no-op', () async {
    final none = UploadForegroundService.forTest(
      capabilities: capabilitiesLike(
        androidCapabilities,
        uploadForegroundService: false,
      ),
    );
    await none.acquire();
    await none.acquire();
    await none.updateProgress('a', label: 'Uploading…', fraction: 0.5);
    await none.release();
    await none.release();
    await none.release();
    expect(calls, isEmpty);
  });

  test(
    'a native failure is swallowed and the hold count still moves',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'unavailable');
      });
      await service.acquire();
      await service.updateProgress('a', label: 'Uploading…', fraction: 0.5);
      await service.release();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      await service.acquire();
      expect(methods(), ['start']);
    },
  );
}
