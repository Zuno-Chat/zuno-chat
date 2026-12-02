import 'package:matrix/matrix.dart';

import '../../rooms/optimistic_room_state.dart';

Future<void> setRoomAvatar(Room room, MatrixFile? file) async {
  final client = room.client;
  final url = file == null
      ? null
      : (await client.uploadContent(
          file.bytes,
          filename: file.name,
        )).toString();
  final content = <String, Object?>{'url': ?url};
  await client.setRoomStateWithKey(room.id, EventTypes.RoomAvatar, '', content);
  await applyOptimisticRoomState(room, EventTypes.RoomAvatar, content);
}
