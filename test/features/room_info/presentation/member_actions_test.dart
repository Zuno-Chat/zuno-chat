import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/matrix/rooms/official_room.dart';
import 'package:zuno/features/room_info/presentation/member_actions.dart';

import '../../../helpers/fake_matrix.dart';

void main() {
  Future<Room> roomAs(
    String me,
    Map<String, int> users, {
    bool community = false,
  }) async {
    final room = buildTestRoom(buildTestClient(userId: me));
    if (community) {
      await syncRoom(
        room,
        state: [
          buildTestEvent(
            room,
            eventId: r'$create',
            senderId: '@creator:example.org',
            type: EventTypes.RoomCreate,
            stateKey: '',
            content: {'type': RoomCreationTypes.mSpace},
          ),
        ],
      );
    }
    await setPowerLevels(room, {'users': users});
    return room;
  }

  User member(Room room, String id, {String membership = 'join'}) =>
      User(UserId(id), membership: membership, room: room);

  group('memberActionsFor', () {
    test('an admin can do everything to a member of a room', () async {
      final room = await roomAs('@admin:example.org', {
        '@admin:example.org': 100,
      });

      expect(memberActionsFor(room, member(room, '@bob:example.org')), [
        MemberAction.message,
        MemberAction.changeRole,
        MemberAction.remove,
        MemberAction.ban,
        MemberAction.block,
        MemberAction.report,
      ]);
    });

    test('a member of a room can still message, block and report', () async {
      final room = await roomAs('@me:example.org', {});

      expect(memberActionsFor(room, member(room, '@bob:example.org')), [
        MemberAction.message,
        MemberAction.block,
        MemberAction.report,
      ]);
    });

    test('a community offers only moderation', () async {
      final room = await roomAs('@admin:example.org', {
        '@admin:example.org': 100,
      }, community: true);

      expect(memberActionsFor(room, member(room, '@bob:example.org')), [
        MemberAction.changeRole,
        MemberAction.remove,
        MemberAction.ban,
      ]);
      final plain = await roomAs('@me:example.org', {}, community: true);
      expect(memberActionsFor(plain, member(plain, '@bob:example.org')), []);
    });

    test('nothing for yourself, an invitee or in a direct chat', () async {
      final room = await roomAs('@admin:example.org', {
        '@admin:example.org': 100,
      });

      expect(memberActionsFor(room, member(room, '@admin:example.org')), []);
      expect(
        memberActionsFor(
          room,
          member(room, '@bob:example.org', membership: 'invite'),
        ),
        [],
      );

      room.client.accountData['m.direct'] = BasicEvent(
        type: 'm.direct',
        content: {
          '@bob:example.org': [room.id],
        },
      );
      expect(memberActionsFor(room, member(room, '@bob:example.org')), []);
    });

    test('someone you blocked can be unblocked instead', () async {
      final room = await roomAs('@me:example.org', {});
      setBlocked(room.client, ['@bob:example.org']);

      expect(memberActionsFor(room, member(room, '@bob:example.org')), [
        MemberAction.message,
        MemberAction.unblock,
        MemberAction.report,
      ]);
    });

    test('nobody blocks the official notices account', () async {
      final room = await roomAs('@me:example.org', {});

      expect(
        memberActionsFor(room, member(room, officialNoticesUserId)),
        isNot(contains(MemberAction.block)),
      );
    });
  });

  test('removing and banning name the place', () async {
    final l10n = englishLocalizations;

    expect(
      MemberAction.remove.label(
        l10n,
        await roomAs('@me:example.org', {}, community: true),
      ),
      l10n.communitiesRemoveFromCommunity,
    );
    expect(
      MemberAction.ban.label(l10n, await roomAs('@me:example.org', {})),
      l10n.roomInfoBanFromRoom,
    );
  });
}
