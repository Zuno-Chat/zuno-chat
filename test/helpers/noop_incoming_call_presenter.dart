import 'dart:typed_data';

import 'package:matrix/matrix.dart' show RoomId;
import 'package:zuno/core/calls/notifications/call_notification_service.dart';
import 'package:zuno/core/calls/platform/incoming_call_presenter.dart';

class NoopIncomingCallPresenter implements IncomingCallPresenter {
  const NoopIncomingCallPresenter();

  @override
  Future<RingOutcome> showIncoming({
    required String name,
    String? caller,
    required String callerId,
    required bool isVideo,
    required RoomId roomId,
    required String callId,
    bool isGroupCall = false,
    Uint8List? avatarBytes,
    bool waiting = false,
    Duration? ringFor,
  }) async => RingOutcome.unavailable;

  @override
  Future<void> ringAloud(String callId) async {}

  @override
  Future<void> silence(String callId) async {}

  @override
  Future<void> cancelIncoming({
    RoomId? roomId,
    String? callId,
    RingEnd end = RingEnd.remoteEnded,
  }) async {}

  @override
  Future<RingingCallInfo?> activeRing() async => null;
}
