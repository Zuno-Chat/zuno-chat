import 'dart:convert';

import 'package:matrix/matrix.dart';

import '../sync/sync_coordinator.dart';
import 'membership/join_room.dart';
import 'optimistic_room_state.dart';

bool canReloadRoomTimeline(Room room) => stillJoined(room);

Future<void> reloadRoomTimeline(Room room, {required SyncCoordinator? sync}) {
  Future<void> reload() => _replaceWithLatestPage(room);
  return sync?.whileIdle(reload) ?? reload();
}

Future<void> _replaceWithLatestPage(Room room) async {
  if (!canReloadRoomTimeline(room)) {
    throw StateError('Only a joined room reloads its messages');
  }
  final latest = await room.client.getRoomEvents(
    room.id,
    Direction.b,
    limit: Room.defaultHistoryCount,
    filter: jsonEncode(StateFilter(lazyLoadMembers: true).toJson()),
  );
  await handleLocalRoomUpdate(
    room,
    JoinedRoomUpdate(
      state: latest.state,
      timeline: TimelineUpdate(
        limited: true,
        events: latest.chunk,
        prevBatch: latest.end,
      ),
    ),
    direction: Direction.b,
  );
}
