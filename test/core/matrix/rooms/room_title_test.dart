import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/matrix/rooms/membership/room_invite.dart';
import 'package:zuno/core/matrix/rooms/permissions/room_permission.dart';
import 'package:zuno/core/matrix/rooms/room_title.dart';

import '../../../helpers/fake_matrix.dart';

void main() {
  late Client client;
  late Room room;

  setUp(() {
    client = buildTestClient(userId: '@me:example.org');
    room = buildTestRoom(client);
  });

  void markDirectWith(String userId) {
    client.accountData['m.direct'] = BasicEvent(
      type: 'm.direct',
      content: {
        userId: [room.id],
      },
    );
  }

  Future<void> nameRoom(String name) => syncRoom(
    room,
    state: [
      roomState(room, EventTypes.RoomName, {'name': name}),
    ],
  );

  Future<void> setSummary({
    List<String>? heroes,
    int? joined,
    int invited = 0,
  }) => syncRoom(
    room,
    summary: RoomSummary.fromJson({
      'm.heroes': ?heroes,
      if (joined != null) ...{
        'm.joined_member_count': joined,
        'm.invited_member_count': invited,
      },
    }),
  );

  Future<void> abandonedBy(String userId, {String? displayName}) async {
    markDirectWith(userId);
    await syncRoom(
      room,
      state: [
        User(
          UserId(userId),
          membership: 'leave',
          displayName: displayName,
          room: room,
        ),
      ],
    );
    await setSummary(joined: 1);
  }

  group('roomTitle', () {
    test('an abandoned direct chat keeps the name of who left', () async {
      await abandonedBy('@bob:example.org', displayName: 'Bob');

      expect(room.isAbandonedDMRoom, isTrue);
      expect(roomTitle(room, englishLocalizations), 'Bob');
    });

    test('a live direct chat is unchanged', () async {
      markDirectWith('@bob:example.org');
      await syncRoom(
        room,
        state: [
          User(
            UserId('@bob:example.org'),
            membership: 'join',
            displayName: 'Bob',
            room: room,
          ),
        ],
      );
      await setSummary(joined: 2);

      expect(room.isAbandonedDMRoom, isFalse);
      expect(
        roomTitle(room, englishLocalizations),
        room.getLocalizedDisplayname(),
      );
    });

    test('a named room is unchanged', () async {
      await nameRoom('Team');
      await setSummary(joined: 1);

      expect(roomTitle(room, englishLocalizations), 'Team');
    });

    test('an emptied unnamed group reads as an empty chat, not a dangling '
        'group', () async {
      await setSummary(heroes: ['@me:example.org'], joined: 1);

      expect(roomTitle(room, englishLocalizations), 'Empty chat');
    });

    test('an unnamed chat still waiting on its invitee is titled by their '
        'Matrix ID, never their profile', () async {
      await syncRoom(
        room,
        state: [
          User(UserId('@me:example.org'), membership: 'join', room: room),
          User(
            UserId('@bob:example.org'),
            membership: 'invite',
            displayName: 'Bob Bobson',
            room: room,
          ),
        ],
      );

      expect(roomTitle(room, englishLocalizations), '@bob');
    });

    test('an unnamed chat waiting on several invitees counts them', () async {
      await syncRoom(
        room,
        state: [
          User(UserId('@me:example.org'), membership: 'join', room: room),
          User(UserId('@bob:example.org'), membership: 'invite', room: room),
          User(UserId('@carol:example.org'), membership: 'invite', room: room),
        ],
      );

      expect(roomTitle(room, englishLocalizations), '2 people invited');
    });

    test('a named chat waiting on its invitee keeps its name', () async {
      await syncRoom(
        room,
        state: [
          User(UserId('@me:example.org'), membership: 'join', room: room),
          User(
            UserId('@bob:example.org'),
            membership: 'invite',
            displayName: 'Bob Bobson',
            room: room,
          ),
        ],
      );
      await nameRoom('Weekend plans');

      expect(roomTitle(room, englishLocalizations), 'Weekend plans');
    });

    test('the chat list title and the room title are the same', () async {
      await syncRoom(
        room,
        state: [
          User(UserId('@me:example.org'), membership: 'join', room: room),
          User(
            UserId('@bob:example.org'),
            membership: 'invite',
            displayName: 'Bob Bobson',
            room: room,
          ),
        ],
      );

      expect(
        roomInviteDisplay(room, englishLocalizations).title,
        roomTitle(room, englishLocalizations),
      );
    });
  });

  group('loadRoomNameMembers', () {
    late StoredMembersFakeDatabaseApi db;

    setUp(() {
      db = StoredMembersFakeDatabaseApi();
      client = buildTestClient(userId: '@me:example.org', database: db);
      room = buildTestRoom(client, partial: true);
    });

    test('names a direct chat after its partner as stored, not their '
        'username', () async {
      markDirectWith('@test2:example.org');
      db.displayNames['@test2:example.org'] = 'George';

      await loadRoomNameMembers(room);

      expect(roomTitle(room, englishLocalizations), 'George');
    });

    test('names an unnamed group after its stored members', () async {
      await setSummary(heroes: ['@ann:example.org', '@ben:example.org']);
      db.displayNames.addAll({
        '@ann:example.org': 'Ann Lee',
        '@ben:example.org': 'Ben Ode',
      });

      await loadRoomNameMembers(room);

      expect(
        roomTitle(room, englishLocalizations),
        allOf(contains('Ann Lee'), contains('Ben Ode')),
      );
    });

    test('a chat with a name still loads its partner, but not its other '
        'members', () async {
      markDirectWith('@test2:example.org');
      await nameRoom('Bridged');
      await setSummary(heroes: ['@ann:example.org']);
      db.displayNames['@test2:example.org'] = 'George';

      await loadRoomNameMembers(room);

      expect(db.lookups, ['@test2:example.org']);
      expect(
        room
            .unsafeGetUserFromMemoryOrFallback(UserId('@test2:example.org'))
            .calcDisplayname(),
        'George',
      );
    });

    test('looks nobody up for a room with a name', () async {
      await nameRoom('Team');
      await setSummary(heroes: ['@ann:example.org']);

      await loadRoomNameMembers(room);

      expect(db.lookups, isEmpty);
    });

    test('looks up neither me nor a member already loaded', () async {
      await setSummary(heroes: ['@me:example.org', '@ann:example.org']);
      db.displayNames['@ann:example.org'] = 'Ann Lee';
      await room.requestUser(
        UserId('@ann:example.org'),
        requestState: false,
        requestProfile: false,
      );
      db.lookups.clear();

      await loadRoomNameMembers(room);

      expect(db.lookups, isEmpty);
    });

    test('a partner missing from storage keeps the fallback name', () async {
      markDirectWith('@test2:example.org');

      await loadRoomNameMembers(room);

      expect(db.lookups, ['@test2:example.org']);
      expect(roomTitle(room, englishLocalizations), isNot(contains('George')));
    });
  });

  group('partnerLeft', () {
    test('is set once the other person has left a direct chat', () async {
      await abandonedBy('@bob:example.org', displayName: 'Bob');

      final display = roomInviteDisplay(room, englishLocalizations);

      expect(display.partnerLeft, isTrue);
      expect(display.title, 'Bob');
    });
  });

  group('canPostInRoom', () {
    test('is false once the other person has left', () async {
      await abandonedBy('@bob:example.org', displayName: 'Bob');

      expect(room.canSendDefaultMessages, isTrue);
      expect(canPostInRoom(room), isFalse);
    });

    test('is true in a live direct chat', () async {
      markDirectWith('@bob:example.org');
      await syncRoom(
        room,
        state: [
          User(
            UserId('@bob:example.org'),
            membership: 'join',
            displayName: 'Bob',
            room: room,
          ),
        ],
      );
      await setSummary(joined: 2);

      expect(canPostInRoom(room), isTrue);
    });
  });

  group('listedRoomTitle', () {
    PublishedRoomsChunk listed({String? name, RoomAlias? alias}) =>
        PublishedRoomsChunk(
          roomId: const RoomId('!abc123:example.org'),
          name: name,
          canonicalAlias: alias,
          numJoinedMembers: 3,
          guestCanJoin: false,
          worldReadable: false,
        );

    test('uses the name', () {
      expect(
        listedRoomTitle(listed(name: ' Beginners '), englishLocalizations),
        'Beginners',
      );
    });

    test('without a name, the address without its server', () {
      expect(
        listedRoomTitle(
          listed(name: '  ', alias: const RoomAlias('#beginners:example.org')),
          englishLocalizations,
        ),
        '#beginners',
      );
    });

    test('with neither, says it is unnamed', () {
      expect(listedRoomTitle(listed(), englishLocalizations), 'Unnamed room');
    });
  });
}
