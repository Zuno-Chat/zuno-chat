import 'package:clock/clock.dart';
import 'package:matrix/matrix.dart';

import 'package:zuno/core/calls/matrixrtc/call_member_state.dart';
import 'package:zuno/core/calls/matrixrtc/call_removed_event.dart';

import 'fake_matrix.dart';

Future<void> joinCall(
  Room room, {
  required String userId,
  required String deviceId,
  String callId = 'c1',
  String kind = 'voice',
  Duration expiresIn = const Duration(seconds: 30),
  int createdAtMs = 0,
  Map<String, Object?> fociActive = const {},
  String? eventId,
}) => syncRoom(
  room,
  state: [
    callMemberEvent(
      room,
      userId: userId,
      deviceId: deviceId,
      callId: callId,
      kind: kind,
      expiresIn: expiresIn,
      createdAtMs: createdAtMs,
      fociActive: fociActive,
      eventId: eventId,
    ),
  ],
);

Event callMemberEvent(
  Room room, {
  required String userId,
  required String deviceId,
  String callId = 'c1',
  String kind = 'voice',
  Duration expiresIn = const Duration(seconds: 30),
  int createdAtMs = 0,
  Map<String, Object?> fociActive = const {},
  String? eventId,
}) => buildTestEvent(
  room,
  eventId: eventId ?? '\$member-$userId-$deviceId-$callId',
  senderId: userId,
  stateKey: userId,
  type: callMemberEventType,
  content: {
    'memberships': [
      RtcMembership(
        callId: callId,
        deviceId: deviceId,
        kind: kind,
        expiresAtMs: clock.now().add(expiresIn).millisecondsSinceEpoch,
        createdAtMs: createdAtMs,
        fociActive: fociActive,
      ).toJson(),
    ],
  },
);

Future<void> leaveCalls(Room room, {required String userId}) => syncRoom(
  room,
  state: [
    buildTestEvent(
      room,
      eventId: '\$left-$userId',
      senderId: userId,
      stateKey: userId,
      type: callMemberEventType,
      content: {'memberships': <Object?>[]},
    ),
  ],
);

Future<void> hangUpFromCall(
  Room room, {
  required String userId,
  required String callId,
}) => syncRoom(
  room,
  state: [
    buildTestEvent(
      room,
      eventId: '\$hung-up-$userId-$callId',
      senderId: userId,
      stateKey: userId,
      type: callMemberEventType,
      content: leavingCallMembership(callId),
    ),
  ],
);

Future<void> setCallRemoval(
  Room room,
  String userId, {
  required String by,
  String callId = 'call1',
}) => syncRoom(
  room,
  state: [
    buildTestEvent(
      room,
      eventId: '\$removed-$userId-$callId',
      senderId: by,
      type: callRemovedEventType,
      stateKey: callRemovedStateKey(userId),
      content: {'call_id': callId},
    ),
  ],
);
