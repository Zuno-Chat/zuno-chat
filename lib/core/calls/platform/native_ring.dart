import 'package:matrix/matrix.dart' show RoomId;

enum NativeRingSource { sync, push, generic, bfu }

class NativeRing {
  const NativeRing({
    required this.uuid,
    required this.roomId,
    required this.callId,
    required this.source,
  });

  final String uuid;
  final RoomId? roomId;
  final String? callId;
  final NativeRingSource source;

  static NativeRing? tryParse(Object? arguments) {
    if (arguments is! Map) return null;
    final uuid = arguments['uuid'];
    final source = NativeRingSource.values.asNameMap()[arguments['source']];
    if (uuid is! String || uuid.isEmpty || source == null) return null;
    final roomId = arguments['roomId'];
    final callId = arguments['callId'];
    return NativeRing(
      uuid: uuid,
      roomId: roomId is String && roomId.isNotEmpty ? RoomId(roomId) : null,
      callId: callId is String && callId.isNotEmpty ? callId : null,
      source: source,
    );
  }
}
