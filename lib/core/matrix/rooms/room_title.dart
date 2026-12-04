import 'package:matrix/matrix.dart';

import '../../l10n/l10n.dart';
import '../matrix_ids.dart';
import 'membership/room_invite.dart';
import 'room_name_localizations.dart';

String roomTitle(Room room, AppLocalizations l10n) {
  final invitees = unnamedAwaitedInvitees(room);
  if (invitees != null) {
    return invitees.length == 1
        ? withoutServer(invitees.single)
        : l10n.matrixInvitePeopleInvited(invitees.length);
  }
  final names = RoomNameLocalizations(l10n);
  final partner = room.directChatMatrixID;
  if (room.isAbandonedDMRoom && partner != null) {
    return room
        .unsafeGetUserFromMemoryOrFallback(partner)
        .calcDisplayname(i18n: names);
  }
  final name = room.getLocalizedDisplayname(names);
  return name.trim().isEmpty ? l10n.roomNameEmpty : name;
}

String listedRoomTitle(PublishedRoomsChunk room, AppLocalizations l10n) {
  final name = room.name?.trim();
  if (name != null && name.isNotEmpty) return name;
  final alias = room.canonicalAlias;
  if (alias != null && alias.isNotEmpty) return withoutServer(alias);
  return l10n.communitiesUnnamedRoom;
}

Future<void> loadRoomNameMembers(Room room) async {
  final named = room.name.isNotEmpty || room.canonicalAlias.isNotEmpty;
  final ids = {
    if (!named) ...?room.summary.mHeroes?.map(UserId.new),
    ?room.directChatMatrixID,
  }..remove(room.client.userID);
  await Future.wait([for (final id in ids) loadRoomMember(room, id)]);
}

Future<void> loadRoomMember(Room room, UserId userId) async {
  if (room.getState(EventTypes.RoomMember, userId) != null) return;
  await room.requestUser(
    userId,
    ignoreErrors: true,
    requestState: false,
    requestProfile: false,
  );
}
