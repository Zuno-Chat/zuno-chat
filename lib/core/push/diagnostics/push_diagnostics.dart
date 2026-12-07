import 'package:flutter/services.dart';

import '../../errors/caught_errors.dart';

const _channel = MethodChannel('zuno/push_diag');

class PushDiagnostics {
  const PushDiagnostics();

  Future<Map<Object?, Object?>?> rawSnapshot() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('snapshot');
      return raw is Map ? raw : null;
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e, s) {
      reportCaught('push diagnostics snapshot', e.code, s);
      return null;
    }
  }
}
