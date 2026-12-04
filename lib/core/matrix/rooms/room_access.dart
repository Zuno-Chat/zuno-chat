import 'package:matrix/matrix.dart';

import '../../l10n/l10n.dart';
import 'communities.dart';
import 'optimistic_room_state.dart';
import 'permissions/room_permission.dart';
import 'permissions/room_roles.dart';
import 'room_history.dart';

enum RoomAccess { public, community, askToJoin, private }

extension RoomAccessX on RoomAccess {
  String label(AppLocalizations l10n, {required bool inCommunity}) =>
      switch (this) {
        RoomAccess.public => l10n.matrixAccessPublic,
        RoomAccess.community => l10n.matrixAccessCommunity,
        RoomAccess.askToJoin =>
          inCommunity ? l10n.matrixAccessPrivate : l10n.matrixAccessAskToJoin,
        RoomAccess.private =>
          inCommunity ? l10n.matrixAccessInviteOnly : l10n.matrixAccessPrivate,
      };

  String description(AppLocalizations l10n, {required bool inCommunity}) =>
      switch (this) {
        RoomAccess.public => l10n.matrixAccessPublicDescription,
        RoomAccess.community => l10n.matrixAccessCommunityDescription,
        RoomAccess.askToJoin => l10n.matrixAccessAskToJoinDescription,
        RoomAccess.private =>
          inCommunity
              ? l10n.matrixAccessHiddenFromCommunity
              : l10n.matrixAccessInviteOnly,
      };
}

class RoomListingRefused implements Exception {
  @override
  String toString() => 'RoomListingRefused';
}

RoomAccess roomAccessOf(Room room) => _accessFor(room.joinRules);

List<RoomId> allowedRoomIdsOf(Room room) => [
  for (final rule
      in room
              .getState(EventTypes.RoomJoinRules)
              ?.content
              .tryGetList<Object?>('allow') ??
          const <Object?>[])
    if (rule case {'type': 'm.room_membership', 'room_id': final String id})
      RoomId(id),
];

RoomAccess listedRoomAccess(String? joinRule) => _accessFor(
  joinRule == null
      ? JoinRules.public
      : JoinRules.values.where((rule) => rule.text == joinRule).firstOrNull,
);

RoomAccess _accessFor(JoinRules? rule) => switch (rule) {
  JoinRules.public => RoomAccess.public,
  JoinRules.restricted || JoinRules.knockRestricted => RoomAccess.community,
  JoinRules.knock => RoomAccess.askToJoin,
  _ => RoomAccess.private,
};

bool canChangeRoomAccess(Room room) =>
    !room.isDirectChat && ownRoomRole(room) == RoomRole.admin;

Future<RoomId> createGroupRoom(
  Client client, {
  required String name,
  required RoomAccess access,
}) async {
  final public = access == RoomAccess.public;
  try {
    return await client.createGroupChat(
      groupName: name,
      enableEncryption: true,
      preset: public
          ? CreateRoomPreset.publicChat
          : CreateRoomPreset.privateChat,
      visibility: public ? Visibility.public : null,
      powerLevelContentOverride: defaultGroupPowerLevels(public: public),
      initialState: [newRoomHistoryState()],
    );
  } on MatrixException catch (e) {
    if (isListingRefusal(e)) throw RoomListingRefused();
    rethrow;
  }
}

Future<RoomId> startEncryptedDirectChat(Client client, UserId userId) =>
    client.startDirectChat(
      userId,
      enableEncryption: true,
      initialState: [newRoomHistoryState()],
    );

Future<void> setRoomAccess(Room room, RoomAccess access) async {
  switch (access) {
    case RoomAccess.public:
      await _setListed(room, Visibility.public);
      await _setJoinRule(room, JoinRules.public);
    case RoomAccess.community:
      final communities = mutualCommunitiesOf(room).map((c) => c.id).toList();
      if (communities.isEmpty) throw StateError('No community holds this room');
      await _setJoinRule(room, JoinRules.restricted, allow: communities);
      await _setListed(room, Visibility.private);
    case RoomAccess.askToJoin:
      await _setJoinRule(room, JoinRules.knock);
      await _setListed(room, Visibility.private);
    case RoomAccess.private:
      await _setJoinRule(room, JoinRules.invite);
      await _setListed(room, Visibility.private);
  }
}

Future<void> _setJoinRule(
  Room room,
  JoinRules joinRule, {
  List<String>? allow,
}) async {
  await room.setJoinRules(joinRule, allowConditionRoomIds: allow);
  await applyOptimisticRoomState(room, EventTypes.RoomJoinRules, {
    'join_rule': joinRule.text,
    if (allow != null)
      'allow': [
        for (final id in allow) {'type': 'm.room_membership', 'room_id': id},
      ],
  });
}

Future<void> _setListed(Room room, Visibility visibility) async {
  try {
    await room.client.setRoomVisibilityOnDirectory(
      room.id,
      visibility: visibility,
    );
  } on MatrixException catch (e) {
    if (isListingRefusal(e)) throw RoomListingRefused();
    rethrow;
  }
}

bool isListingRefusal(MatrixException e) =>
    e.errorMessage.toLowerCase().contains('not allowed to publish');
