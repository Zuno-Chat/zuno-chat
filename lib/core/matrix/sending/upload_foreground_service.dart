import 'package:flutter/services.dart';

import '../../errors/best_effort.dart';
import '../../l10n/l10n.dart';
import '../../platform/platform_capabilities.dart';

const _channel = MethodChannel('zuno/upload_service');

class UploadForegroundService {
  UploadForegroundService._({PlatformCapabilities? capabilities})
    : _injectedCapabilities = capabilities;
  UploadForegroundService.forTest({PlatformCapabilities? capabilities})
    : this._(capabilities: capabilities);

  static final instance = UploadForegroundService._();

  final PlatformCapabilities? _injectedCapabilities;

  PlatformCapabilities get _capabilities =>
      _injectedCapabilities ?? ambientCapabilities;

  int _holders = 0;
  final _sends = <String, ({String label, double? fraction})>{};
  ({String label, int? percent})? _lastPosted;

  Future<void> acquire() async {
    if (!_capabilities.uploadForegroundService) return;
    if (_holders++ > 0) return;
    _lastPosted = null;
    await runBestEffort(
      () => _channel.invokeMethod('start'),
      label: 'upload service start',
    );
  }

  Future<void> release() async {
    if (_holders == 0) return;
    if (--_holders > 0) return;
    _sends.clear();
    await runBestEffort(
      () => _channel.invokeMethod('stop'),
      label: 'upload service stop',
    );
  }

  Future<void> updateProgress(
    String send, {
    required String label,
    required double? fraction,
  }) async {
    if (_holders == 0) return;
    _sends[send] = (label: label, fraction: fraction);
    await _post();
  }

  Future<void> endProgress(String send) async {
    if (_sends.remove(send) == null || _sends.isEmpty) return;
    await _post();
  }

  Future<void> _post() async {
    final sends = _sends.values;
    final single = sends.length == 1 ? sends.single : null;
    final label = single?.label ?? deviceLocalizations().chatSending;
    final fraction = single != null
        ? single.fraction
        : sends.fold(0.0, (sum, send) => sum + (send.fraction ?? 0)) /
              sends.length;
    final percent = fraction == null ? null : (fraction * 100).round();
    final next = (label: label, percent: percent);
    if (_lastPosted == next) return;
    _lastPosted = next;
    await runBestEffort(
      () =>
          _channel.invokeMethod('update', {'label': label, 'percent': percent}),
      label: 'upload service progress',
    );
  }
}
