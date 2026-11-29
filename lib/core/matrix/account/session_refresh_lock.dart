import 'package:flutter/services.dart';

import '../../async/serial_lock.dart';
import '../../errors/best_effort.dart';
import '../../errors/caught_errors.dart';
import '../../platform/platform_capabilities.dart';

class SessionRefreshLock {
  SessionRefreshLock({
    PlatformCapabilities? capabilities,
    this.channel = const MethodChannel('zuno/session_refresh'),
  }) : _injectedCapabilities = capabilities;

  static final instance = SessionRefreshLock();

  final PlatformCapabilities? _injectedCapabilities;
  final MethodChannel channel;
  final _turns = SerialLock();

  PlatformCapabilities get _capabilities =>
      _injectedCapabilities ?? ambientCapabilities;

  Future<T> hold<T>(Future<T> Function() action) =>
      _turns.run(() => _acrossEngines(action));

  Future<T> _acrossEngines<T>(Future<T> Function() action) async {
    if (!_capabilities.nativeRefreshLock) return action();
    final int? token;
    try {
      token = await channel.invokeMethod<int>('acquire');
    } catch (e, s) {
      reportCaught('take the session refresh lock', e, s);
      return action();
    }
    try {
      return await action();
    } finally {
      if (token != null) {
        await runBestEffort(
          () => channel.invokeMethod<void>('release', {'token': token}),
          label: 'give back the session refresh lock',
        );
      }
    }
  }
}
