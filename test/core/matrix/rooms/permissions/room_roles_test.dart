import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';
import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/matrix/rooms/communities.dart';
import 'package:zuno/core/matrix/rooms/permissions/room_permission.dart';
import 'package:zuno/core/matrix/rooms/permissions/room_roles.dart';

import '../../../../helpers/fake_http.dart';
import '../../../../helpers/fake_matrix.dart';

class _StoredMembers extends FakeDatabaseApi {
  final users = <String, String>{};

  @override
  Future<User?> getUser(String userId, Room room) async {
    final membership = users[userId];
    return membership == null
        ? null
        : User(userId, membership: membership, room: room);
  }
}

Future<void> setCreate(
  Room room, {
  required String creator,
  String version = '10',
}) => syncRoom(
  room,
  state: [
    buildTestEvent(
      room,
      eventId: r'$create',
      senderId: creator,
      type: EventTypes.RoomCreate,
      stateKey: '',
      content: {'room_version': version},
    ),
  ],
);

void main() {
  Future<Room> roomAs(String me, Map<String, int> users) async {
    final room = buildTestRoom(buildTestClient(userId: me));
    await setPowerLevels(room, {'users': users});
    return room;
  }

  group('roomRoleForLevel', () {
    test('classifies each boundary', () {
      expect(roomRoleForLevel(-1), RoomRole.readOnly);
      expect(roomRoleForLevel(-100), RoomRole.readOnly);
      expect(roomRoleForLevel(0), RoomRole.member);
      expect(roomRoleForLevel(49), RoomRole.member);
      expect(roomRoleForLevel(50), RoomRole.moderator);
      expect(roomRoleForLevel(99), RoomRole.moderator);
      expect(roomRoleForLevel(100), RoomRole.admin);
      expect(roomRoleForLevel(9001), RoomRole.admin);
    });
  });

  group('assignableRolesFor', () {
    test('an admin can assign any role to a lower-level member', () async {
      final room = await roomAs('@admin:example.org', {
        '@admin:example.org': 100,
        '@bob:example.org': 0,
      });
      expect(
        assignableRolesFor(room, targetUserId: '@bob:example.org'),
        containsAll(RoomRole.values),
      );
    });

    test(
      'a moderator can only offer member or read-only, never moderator/admin',
      () async {
        final room = await roomAs('@mod:example.org', {
          '@mod:example.org': 50,
          '@bob:example.org': 0,
        });
        expect(
          assignableRolesFor(room, targetUserId: '@bob:example.org'),
          unorderedEquals([RoomRole.readOnly, RoomRole.member]),
        );
      },
    );

    test(
      'a moderator cannot assign roles where only admins change them',
      () async {
        for (final levels in [
          defaultGroupPowerLevels(),
          communityPowerLevels,
        ]) {
          final room = buildTestRoom(
            buildTestClient(userId: '@mod:example.org'),
          );
          await setPowerLevels(room, {
            ...levels,
            'users': {'@mod:example.org': 50, '@bob:example.org': 0},
          });
          expect(
            assignableRolesFor(room, targetUserId: '@bob:example.org'),
            isEmpty,
          );
        }
      },
    );

    test('an admin keeps every role under the default power levels', () async {
      final room = buildTestRoom(buildTestClient(userId: '@admin:example.org'));
      await setPowerLevels(room, {
        ...defaultGroupPowerLevels(),
        'users': {'@admin:example.org': 100, '@bob:example.org': 0},
      });
      expect(
        assignableRolesFor(room, targetUserId: '@bob:example.org'),
        containsAll(RoomRole.values),
      );
    });

    test('a member or read-only user cannot assign any role', () async {
      final room = await roomAs('@member:example.org', {
        '@member:example.org': 0,
        '@ro:example.org': -1,
      });
      expect(
        assignableRolesFor(room, targetUserId: '@ro:example.org'),
        isEmpty,
      );
    });

    test('nobody can assign themselves a role through this', () async {
      final room = await roomAs('@admin:example.org', {
        '@admin:example.org': 100,
      });
      expect(
        assignableRolesFor(room, targetUserId: '@admin:example.org'),
        isEmpty,
      );
    });
  });

  group('isLastAdmin', () {
    late _StoredMembers stored;

    Future<Room> adminRoom({
      Map<String, int> users = const {},
      int joined = 5,
      String me = '@admin:example.org',
    }) async {
      stored = _StoredMembers();
      final room = buildTestRoom(buildTestClient(userId: me, database: stored));
      await setPowerLevels(room, {
        ...defaultGroupPowerLevels(),
        'users': {'@admin:example.org': 100, '@bob:example.org': 0, ...users},
      });
      await syncRoom(
        room,
        summary: RoomSummary.fromJson({'m.joined_member_count': joined}),
      );
      return room;
    }

    Future<void> setMembership(Room room, String userId, String membership) =>
        syncRoom(
          room,
          state: [User(userId, membership: membership, room: room)],
        );

    test('the only admin among other members is the last one', () async {
      expect(await isLastAdmin(await adminRoom()), isTrue);
    });

    test('an admin who left, here or only on record, does not count', () async {
      final room = await adminRoom(
        users: {'@gone:example.org': 100, '@banned:example.org': 100},
      );
      await setMembership(room, '@gone:example.org', 'leave');
      stored.users['@banned:example.org'] = 'ban';

      expect(await isLastAdmin(room), isTrue);
    });

    test('another admin who is still here or invited does', () async {
      final joined = await adminRoom(users: {'@carol:example.org': 100});
      await setMembership(joined, '@carol:example.org', 'join');
      expect(await isLastAdmin(joined), isFalse);

      final invited = await adminRoom(users: {'@carol:example.org': 100});
      stored.users['@carol:example.org'] = 'invite';
      expect(await isLastAdmin(invited), isFalse);
    });

    test('an admin whose membership is unknown is taken to be here', () async {
      expect(
        await isLastAdmin(await adminRoom(users: {'@carol:example.org': 100})),
        isFalse,
      );
    });

    test(
      'nobody else left, or not being an admin, is never the last admin',
      () async {
        expect(await isLastAdmin(await adminRoom(joined: 1)), isFalse);
        expect(
          await isLastAdmin(await adminRoom(me: '@bob:example.org')),
          isFalse,
        );
      },
    );
  });

  group('canManageMember', () {
    test('a lower-level target is manageable', () async {
      final room = await roomAs('@admin:example.org', {
        '@admin:example.org': 100,
        '@bob:example.org': 0,
      });
      expect(canManageMember(room, '@bob:example.org'), isTrue);
    });

    test('a peer or superior target is not manageable', () async {
      final room = await roomAs('@mod:example.org', {
        '@mod:example.org': 50,
        '@othermod:example.org': 50,
        '@admin:example.org': 100,
      });
      expect(canManageMember(room, '@othermod:example.org'), isFalse);
      expect(canManageMember(room, '@admin:example.org'), isFalse);
    });

    test('you can never manage yourself', () async {
      final room = await roomAs('@admin:example.org', {
        '@admin:example.org': 100,
      });
      expect(canManageMember(room, '@admin:example.org'), isFalse);
    });

    test('ranks anyone else the same way when named', () async {
      final room = await roomAs('@me:example.org', {
        '@mod:example.org': 50,
        '@bob:example.org': 0,
      });
      expect(
        memberManager(room, actorId: '@mod:example.org')('@bob:example.org'),
        isTrue,
      );
      expect(
        memberManager(room, actorId: '@bob:example.org')('@mod:example.org'),
        isFalse,
      );
      expect(
        memberManager(room, actorId: '@mod:example.org')('@mod:example.org'),
        isFalse,
      );
    });
  });

  group('canRemoveMember, for someone else', () {
    late Room room;

    setUp(() async {
      room = buildTestRoom(buildTestClient(userId: '@me:example.org'));
      await setPowerLevels(room, {
        'kick': 50,
        'users': {
          '@admin:example.org': 100,
          '@mod:example.org': 50,
          '@me:example.org': 50,
        },
      });
    });

    bool can(String actor, String target) =>
        memberRemover(room, actorId: actor)(target);

    test('anyone who can remove people acts on those ranked below them', () {
      expect(can('@mod:example.org', '@bob:example.org'), isTrue);
      expect(can('@admin:example.org', '@mod:example.org'), isTrue);
      expect(can('@admin:example.org', '@bob:example.org'), isTrue);
    });

    test('nobody acts on an equal, someone above them or themselves', () {
      expect(can('@mod:example.org', '@me:example.org'), isFalse);
      expect(can('@mod:example.org', '@admin:example.org'), isFalse);
      expect(can('@admin:example.org', '@admin:example.org'), isFalse);
    });

    test('a member without the permission acts on nobody', () {
      expect(can('@bob:example.org', '@ann:example.org'), isFalse);
    });

    test('follows the room\'s own "Remove people" level', () async {
      await setPowerLevels(room, {
        'kick': 100,
        'users': {'@admin:example.org': 100, '@mod:example.org': 50},
      });

      expect(can('@mod:example.org', '@bob:example.org'), isFalse);
      expect(can('@admin:example.org', '@bob:example.org'), isTrue);
    });

    test('a creator of a room that makes creators owners outranks every '
        'admin', () async {
      await setCreate(room, creator: '@ann:example.org', version: '12');

      expect(can('@ann:example.org', '@admin:example.org'), isTrue);
      expect(can('@admin:example.org', '@ann:example.org'), isFalse);
    });
  });

  group('canRemoveMember', () {
    test('needs both the remove permission and a higher rank', () async {
      final room = await roomAs('@mod:example.org', {
        '@mod:example.org': 50,
        '@othermod:example.org': 50,
      });
      expect(canRemoveMember(room, '@bob:example.org'), isTrue);
      expect(canRemoveMember(room, '@othermod:example.org'), isFalse);
    });

    test('nobody below the remove level removes anyone', () async {
      final room = await roomAs('@member:example.org', {
        '@member:example.org': 10,
      });
      expect(canRemoveMember(room, '@bob:example.org'), isFalse);
    });
  });

  group('bannedUserIds', () {
    Event member(Room room, String userId, String membership) => buildTestEvent(
      room,
      eventId: '\$member-$userId',
      senderId: '@admin:example.org',
      type: EventTypes.RoomMember,
      stateKey: userId,
      content: {'membership': membership},
    );

    test('lists only banned members, not joined/invited ones', () async {
      final client = buildTestClient(userId: '@admin:example.org');
      final room = buildTestRoom(client);
      await syncRoom(
        room,
        state: [
          User('@alice:example.org', membership: 'join', room: room),
          member(room, '@bob:example.org', 'ban'),
          member(room, '@carol:example.org', 'invite'),
          member(room, '@dave:example.org', 'ban'),
        ],
      );

      expect(
        bannedUserIds(room),
        unorderedEquals(['@bob:example.org', '@dave:example.org']),
      );
    });

    test('an empty room has no banned users', () {
      final client = buildTestClient(userId: '@admin:example.org');
      final room = buildTestRoom(client);
      expect(bannedUserIds(room), isEmpty);
    });
  });

  Future<void> setCreator(Room room, String userId) => syncRoom(
    room,
    state: [
      buildTestEvent(
        room,
        eventId: r'$create',
        senderId: userId,
        type: EventTypes.RoomCreate,
        stateKey: '',
        content: {'creator': userId, 'room_version': '10'},
      ),
    ],
  );

  Future<Room> roomSeenBy(String viewer, {required int level}) async {
    final room = buildTestRoom(buildTestClient(userId: viewer));
    await setCreator(room, '@owner:example.org');
    await setPowerLevels(room, {
      'users': {'@owner:example.org': 100, viewer: level},
    });
    return room;
  }

  group('owners', () {
    test('isRoomOwner reads the create event sender', () async {
      final room = await roomSeenBy('@me:example.org', level: 0);

      expect(isRoomOwner(room, '@owner:example.org'), isTrue);
      expect(isRoomOwner(room, '@me:example.org'), isFalse);
    });

    test(
      'membersOwnerFirst puts owners ahead and keeps the rest in order',
      () async {
        final room = await roomSeenBy('@me:example.org', level: 0);
        final users = [
          User('@bob:example.org', membership: 'join', room: room),
          User('@owner:example.org', membership: 'join', room: room),
          User('@alice:example.org', membership: 'join', room: room),
        ];

        expect(membersOwnerFirst(room, users).map((u) => u.id), [
          '@owner:example.org',
          '@bob:example.org',
          '@alice:example.org',
        ]);
      },
    );

    test('canSeeAdvancedRoomInfo: owners and admins, not moderators', () async {
      expect(
        canSeeAdvancedRoomInfo(
          await roomSeenBy('@owner:example.org', level: 100),
        ),
        isTrue,
      );
      expect(
        canSeeAdvancedRoomInfo(await roomSeenBy('@me:example.org', level: 100)),
        isTrue,
      );
      expect(
        canSeeAdvancedRoomInfo(await roomSeenBy('@me:example.org', level: 50)),
        isFalse,
      );
      expect(
        canSeeAdvancedRoomInfo(await roomSeenBy('@me:example.org', level: 0)),
        isFalse,
      );
    });
  });

  group('memberBadge', () {
    User member(Room room, String id, {String membership = 'join'}) =>
        User(id, membership: membership, room: room);

    String? badge(Room room, User user) =>
        memberBadge(room, user, englishLocalizations);

    test('a moderator sees every role, with the owner as Owner', () async {
      final room = await roomSeenBy('@me:example.org', level: 50);
      await setPowerLevels(room, {
        'users': {
          '@owner:example.org': 100,
          '@me:example.org': 50,
          '@admin:example.org': 100,
        },
      });

      expect(badge(room, member(room, '@owner:example.org')), 'Owner');
      expect(badge(room, member(room, '@admin:example.org')), 'Admin');
      expect(badge(room, member(room, '@me:example.org')), 'Moderator');
      expect(badge(room, member(room, '@bob:example.org')), 'Member');
    });

    test('a member sees only Owner and Invited', () async {
      final room = await roomSeenBy('@me:example.org', level: 0);
      await setPowerLevels(room, {
        'users': {'@owner:example.org': 100, '@admin:example.org': 100},
      });

      expect(badge(room, member(room, '@owner:example.org')), 'Owner');
      expect(badge(room, member(room, '@admin:example.org')), isNull);
      expect(badge(room, member(room, '@bob:example.org')), isNull);
      expect(
        badge(room, member(room, '@new:example.org', membership: 'invite')),
        'Invited',
      );
    });

    test('a banned person has no role to show', () async {
      final room = await roomSeenBy('@me:example.org', level: 100);
      await setPowerLevels(room, {
        'users': {'@me:example.org': 100, '@gone:example.org': 50},
      });

      expect(
        badge(room, member(room, '@gone:example.org', membership: 'ban')),
        isNull,
      );
    });
  });

  group('setUserRoomRole', () {
    late List<http.Request> requests;
    late http.Response Function() server;
    late Room room;

    setUp(() async {
      requests = [];
      server = () => http.Response(jsonEncode({'event_id': r'$pl2'}), 200);
      final client = buildTestClient(
        userId: '@me:example.org',
        httpClient: FakeHttpClient((request) async {
          requests.add(request);
          return server();
        }),
      );
      client.baseUri = Uri.parse('https://example.org');
      client.bearerToken = 'token';
      room = buildTestRoom(client);
      await setPowerLevels(room, {
        'ban': 50,
        'users': {'@me:example.org': 100},
      });
    });

    test('sends the power levels with only that user changed', () async {
      await setUserRoomRole(room, '@bob:example.org', RoomRole.moderator);

      final request = requests.single;
      expect(request.method, 'PUT');
      expect(request.url.path, contains('/state/m.room.power_levels'));
      expect(jsonDecode(request.body), {
        'ban': 50,
        'users': {'@me:example.org': 100, '@bob:example.org': 50},
      });
    });

    test('shows the new role before the server echoes it back', () async {
      await setUserRoomRole(room, '@bob:example.org', RoomRole.readOnly);

      expect(roomRoleOfUser(room, '@bob:example.org'), RoomRole.readOnly);
    });

    test('a room without power levels gets a users map', () async {
      final bare = buildTestRoom(room.client, id: '!bare:example.org');

      await setUserRoomRole(bare, '@bob:example.org', RoomRole.admin);

      expect(jsonDecode(requests.single.body), {
        'users': {'@bob:example.org': 100},
      });
    });

    test('a refused change leaves the role as it was', () async {
      server = () => http.Response(
        jsonEncode({'errcode': 'M_FORBIDDEN', 'error': 'no'}),
        403,
      );

      await expectLater(
        setUserRoomRole(room, '@bob:example.org', RoomRole.admin),
        throwsA(isA<MatrixException>()),
      );
      expect(roomRoleOfUser(room, '@bob:example.org'), RoomRole.member);
    });
  });
}
