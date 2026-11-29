import 'dart:async';

import 'package:file/file.dart' show Directory;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:zuno/core/async/background_work.dart';
import 'package:zuno/core/async/serial_lock.dart';
import 'package:zuno/core/calls/notifications/ringing_call_provider.dart';
import 'package:zuno/core/calls/platform/call_tone_player.dart';
import 'package:zuno/core/calls/platform/system_ring.dart';
import 'package:zuno/core/calls/show_over_lockscreen.dart';
import 'package:zuno/core/emoji/emoji_catalog_provider.dart';
import 'package:zuno/core/files/file_system.dart';
import 'package:zuno/core/l10n/app_locale.dart';
import 'package:zuno/core/matrix/database/send_outbox.dart';
import 'package:zuno/core/network/app_http_client.dart';
import 'package:zuno/core/notifications/messages/notification_sound_player.dart';
import 'package:zuno/core/notifications/messages/notification_thread_store.dart';
import 'package:zuno/core/platform/app_platform.dart';
import 'package:zuno/core/platform/platform_capabilities.dart';
import 'package:zuno/core/push/ring/ring_channel.dart';
import 'package:zuno/core/ui/screen_awake.dart';
import 'package:zuno_http/zuno_http.dart';

import 'helpers/fake_http.dart';
import 'helpers/fake_screen_awake.dart';
import 'helpers/inline_background_work.dart';
import 'helpers/instant_file_system.dart';

const _networkChannel = EventChannel('zuno/network');
const _liveLocationChannel = MethodChannel('zuno/live_location');
const _liveLocationFixes = EventChannel('zuno/live_location/fixes');
const _privacyChannel = MethodChannel('zuno/privacy');
const _conversationTonesChannel = MethodChannel('zuno/conversation_tones');
const _deviceSafetyChannel = MethodChannel('zuno/device_safety');
const _sessionRefreshChannel = MethodChannel('zuno/session_refresh');

TestDefaultBinaryMessenger? _testMessenger() {
  if (BindingBase.debugBindingType() == null) return null;
  final messenger = ServicesBinding.instance.defaultBinaryMessenger;
  return messenger is TestDefaultBinaryMessenger ? messenger : null;
}

void _resetAmbientCapabilities() =>
    ambientCapabilities = capabilitiesFor(currentAppPlatform);

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  setUp(() {
    _resetAmbientCapabilities();
    backgroundRunner = runInline;
    drawableProbe = (emoji) async => [for (final _ in emoji) true];
    fileSystem = const InstantFileSystem();
    appHttpClientFactory = (_) =>
        FakeHttpClient((_) async => http.Response('', 400));
    appWebSocketFactory = (url, _) async => throw NativeHttpException(
      HttpFailureKind.offline,
      'Tests have no network',
      url,
    );
    Directory? threads;
    NotificationThreadStore.instance = NotificationThreadStore(
      directory: () async => threads ??= await fileSystem.systemTempDirectory
          .createTemp('threads'),
    );
    addTearDown(() async => threads?.delete(recursive: true));
    Directory? outbox;
    sendOutboxParent = () async =>
        outbox ??= await fileSystem.systemTempDirectory.createTemp('outbox');
    addTearDown(() async => outbox?.delete(recursive: true));
    final messenger = _testMessenger();
    messenger?.setMockStreamHandler(
      _networkChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger?.setMockStreamHandler(
      _liveLocationFixes,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger?.setMockMethodCallHandler(
      _liveLocationChannel,
      (_) async => null,
    );
    messenger?.setMockMethodCallHandler(_privacyChannel, (_) async => null);
    messenger?.setMockMethodCallHandler(
      _conversationTonesChannel,
      (_) async => null,
    );
    messenger?.setMockMethodCallHandler(
      _deviceSafetyChannel,
      (_) async => null,
    );
    messenger?.setMockMethodCallHandler(ringChannel, (_) async => null);
    messenger?.setMockMethodCallHandler(
      _sessionRefreshChannel,
      (call) async => call.method == 'acquire' ? 1 : null,
    );
    if (messenger != null) installFakeScreenAwake();
  });

  tearDown(_resetAmbientCapabilities);
  tearDown(SystemRing.instance.reset);
  tearDown(ShowOverLockscreen.instance.reset);
  tearDown(ScreenAwake.instance.reset);
  tearDown(KeyedSerialLock.forgetAllForTest);
  tearDown(NativeCallTonePlayer.forgetForTest);
  tearDown(AppLocale.instance.forgetForTest);
  tearDown(NotificationSoundPlayer.instance.forgetForTest);
  tearDown(() => RingingCall.instance.callId = null);

  await testMain();
}
