import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

import '../../platform/platform_capabilities.dart';
import '../delivery/notification_delivery_mode.dart';

const _channel = MethodChannel('zuno/background_sync');

class BackgroundSyncService {
  @visibleForTesting
  BackgroundSyncService({PlatformCapabilities? capabilities})
    : _injectedCapabilities = capabilities;
  static final instance = BackgroundSyncService();

  final PlatformCapabilities? _injectedCapabilities;

  bool get _offered => (_injectedCapabilities ?? ambientCapabilities)
      .deliveryModes
      .contains(NotificationDeliveryMode.backgroundService);

  Future<void> start() async {
    if (!_offered) return;
    await _channel.invokeMethod('startBackgroundSyncService');
  }

  Future<void> stop() async {
    if (!_offered) return;
    await _channel.invokeMethod('stopBackgroundSyncService');
  }
}
