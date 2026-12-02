import 'package:matrix/matrix.dart';

import '../models/call_kind.dart';

class IncomingCall {
  final Room room;
  final String callId;
  final String callerId;
  final CallKind kind;
  final Duration? ringFor;
  final String? roomName;
  final String? callerName;

  const IncomingCall({
    required this.room,
    required this.callId,
    required this.callerId,
    required this.kind,
    this.ringFor,
    this.roomName,
    this.callerName,
  });
}
