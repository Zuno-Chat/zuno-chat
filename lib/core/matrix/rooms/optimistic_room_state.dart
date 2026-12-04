import 'package:clock/clock.dart';
import 'package:matrix/matrix.dart';

import 'membership/join_room.dart';

Future<void> handleLocalRoomUpdate(
  Room room,
  JoinedRoomUpdate update, {
  Direction? direction,
}) {
  final client = room.client;
  return client.database.transaction(
    () => client.handleSync(
      SyncUpdate(
        nextBatch: '',
        rooms: RoomsUpdate(join: {room.id: update}),
      ),
      direction: direction,
    ),
  );
}

Future<void> applyOptimisticRoomState(
  Room room,
  String type,
  Map<String, Object?> content, {
  String stateKey = '',
  EventId? eventId,
}) async {
  final client = room.client;
  final senderId = client.userID;
  if (senderId == null || !stillJoined(room)) return;
  await handleLocalRoomUpdate(
    room,
    JoinedRoomUpdate(
      state: [
        MatrixEvent(
          type: type,
          content: content,
          senderId: senderId,
          stateKey: stateKey,
          eventId: eventId ?? EventId(client.generateUniqueTransactionId()),
          originServerTs: clock.now(),
        ),
      ],
    ),
  );
}

Future<void> applyOptimisticMembership(
  Room room,
  UserId userId,
  Membership membership,
) => applyOptimisticRoomState(room, EventTypes.RoomMember, {
  ...?room.getState(EventTypes.RoomMember, userId)?.content,
  'membership': membership.name,
}, stateKey: userId);
