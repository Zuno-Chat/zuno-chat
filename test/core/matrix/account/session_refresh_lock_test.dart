import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zuno/core/matrix/account/session_refresh_lock.dart';

import '../../../helpers/caught_reports.dart';
import '../../../helpers/native_method_calls.dart';
import '../../../helpers/platform_capabilities.dart';

void main() {
  const channel = MethodChannel('zuno/session_refresh_test');
  late RecordedMethodCalls native;
  late FutureOr<Object?> Function(MethodCall call) answer;

  setUp(() {
    answer = (call) => call.method == 'acquire' ? 7 : null;
    native = recordChannel(channel, reply: (call) => answer(call));
  });

  SessionRefreshLock lock(bool acrossEngines) => SessionRefreshLock(
    capabilities: capabilitiesLike(
      androidCapabilities,
      nativeRefreshLock: acrossEngines,
    ),
    channel: channel,
  );

  test('refreshes in one engine run one at a time', () async {
    final refreshes = lock(false);
    final first = Completer<void>();
    final order = <String>[];

    final one = refreshes.hold(() async {
      order.add('first starts');
      await first.future;
      order.add('first ends');
    });
    final two = refreshes.hold(() async => order.add('second starts'));
    await pumpEventQueue();
    expect(order, ['first starts']);

    first.complete();
    await Future.wait([one, two]);

    expect(order, ['first starts', 'first ends', 'second starts']);
  });

  test('across engines, the native lock is held around the refresh and '
      'given back after it', () async {
    final result = await lock(true).hold(() async {
      expect(native.methods, ['acquire']);
      return 'done';
    });

    expect(result, 'done');
    expect(native.methods, ['acquire', 'release']);
    expect(native.valuesOf('release', 'token'), [7]);
  });

  test('the native lock is given back when the refresh fails', () async {
    await expectLater(
      lock(true).hold<void>(() async => throw StateError('refresh failed')),
      throwsStateError,
    );

    expect(native.methods, ['acquire', 'release']);
  });

  test('without other engines, native code is never asked', () async {
    var refreshed = false;

    await lock(false).hold(() async => refreshed = true);

    expect(refreshed, isTrue);
    expect(native.calls, isEmpty);
  });

  test('a native lock that cannot be taken lets the refresh run and is '
      'reported', () async {
    answer = (_) => throw PlatformException(code: 'gone');
    var refreshed = false;

    final reports = await reportsDuring(
      () => lock(true).hold(() async => refreshed = true),
    );

    expect(refreshed, isTrue);
    expect(reports, ['take the session refresh lock']);
    expect(native.methods, ['acquire']);
  });
}
