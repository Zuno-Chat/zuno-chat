import 'package:flutter/services.dart';

import '../../errors/caught_errors.dart';
import '../../platform/platform_capabilities.dart';
import '../../push/delivery/notification_delivery_mode.dart';

const _channel = MethodChannel('zuno/apns');

class ApnsAlertRemoval {
  ApnsAlertRemoval({PlatformCapabilities? capabilities})
    : _injectedCapabilities = capabilities;

  final PlatformCapabilities? _injectedCapabilities;

  bool get _offered => (_injectedCapabilities ?? ambientCapabilities)
      .deliveryModes
      .contains(NotificationDeliveryMode.apns);

  Future<int> removeForReadRooms(Iterable<String> roomIds) async {
    if (!_offered) return 0;
    final rooms = roomIds.toSet().toList()..sort();
    if (rooms.isEmpty) return 0;
    try {
      final removed = await _channel.invokeMethod<int>('removeDelivered', {
        'roomIds': rooms,
      });
      return removed ?? 0;
    } on MissingPluginException {
      return 0;
    } on PlatformException catch (e, s) {
      reportCaught('apns alert removal', e.code, s);
      return 0;
    }
  }
}

final apnsAlertRemoval = ApnsAlertRemoval();
