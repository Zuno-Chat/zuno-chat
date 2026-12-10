import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart' show RoomId;

typedef SystemRingingCall = ({RoomId roomId, String callId});

class SystemRing {
  SystemRing._();
  static final instance = SystemRing._();

  static const lifetime = Duration(seconds: 60);

  final _ringing = ValueNotifier<SystemRingingCall?>(null);
  final _silenced = ValueNotifier(false);
  Timer? _expiry;

  ValueListenable<SystemRingingCall?> get ringing => _ringing;

  ValueListenable<bool> get silenced => _silenced;

  void set({required RoomId roomId, required String callId}) {
    _expiry?.cancel();
    if (_ringing.value?.callId != callId) _silenced.value = false;
    _expiry = Timer(lifetime, () => clear(callId));
    _ringing.value = (roomId: roomId, callId: callId);
  }

  void silence(String callId) {
    if (_ringing.value?.callId == callId) _silenced.value = true;
  }

  void clear(String callId) {
    if (_ringing.value?.callId == callId) _stop();
  }

  @visibleForTesting
  void reset() => _stop();

  void _stop() {
    _expiry?.cancel();
    _expiry = null;
    _silenced.value = false;
    _ringing.value = null;
  }
}
