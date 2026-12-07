import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zuno/core/push/diagnostics/push_diagnostics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('zuno/push_diag');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('the raw snapshot keeps every key', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => {
        'settings': <String, Object?>{},
        'ledger': [
          {'state': 'missed', 'source': 'push', 'ts': 5},
        ],
      },
    );

    final raw = await PushDiagnostics().rawSnapshot();

    expect((raw?['ledger'] as List?)?.length, 1);
  });

  test(
    'without the native handler there is no snapshot and nothing throws',
    () async {
      expect(await PushDiagnostics().rawSnapshot(), isNull);
    },
  );

  test('a native failure is no snapshot', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => throw PlatformException(code: 'unavailable'),
    );

    expect(await PushDiagnostics().rawSnapshot(), isNull);
  });
}
