import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';
import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/matrix/rooms/membership/room_invite.dart';

import '../../../../helpers/fake_http.dart';
import '../../../../helpers/fake_matrix.dart';

class _MemberDatabase extends TimelineCapableFakeDatabaseApi {
  final Map<String, User Function(Room)> members;

  _MemberDatabase(this.members);

  @override
  Future<User?> getUser(String userId, Room room) async =>
      members[userId]?.call(room);
}

void main() {
  late Client client;
  late Room room;

  setUp(() {
    client = buildTestClient(userId: '@me:example.org');
    room = buildTestRoom(client);
  });

  StrippedStateEvent invite(
    String userId, {
    String? displayName,
    String? avatarUrl,
    String senderId = '@me:example.org',
  }) => roomState(
    room,
    EventTypes.RoomMember,
    {
      'membership': 'invite',
      'displayname': ?displayName,
      'avatar_url': ?avatarUrl,
    },
    stateKey: userId,
    senderId: senderId,
  );

  Future<void> setRoomName(String name) => syncRoom(
    room,
    state: [
      roomState(room, EventTypes.RoomName, {'name': name}),
    ],
  );

  group('a chat this user started, still unanswered', () {
    setUp(() async {
      await syncRoom(
        room,
        state: [
          User('@me:example.org', membership: 'join', room: room),
          invite(
            '@bob:example.org',
            displayName: 'Bob Bobson',
            avatarUrl: 'mxc://example.org/bob',
          ),
        ],
      );
    });

    test('is awaiting acceptance', () {
      expect(isAwaitingInviteAcceptance(room), isTrue);
      expect(pendingInvitees(room).single.id, '@bob:example.org');
    });

    test('shows the Matrix ID, never the invitee\'s profile', () {
      final display = roomInviteDisplay(room, englishLocalizations);

      expect(display.awaitingAcceptance, isTrue);
      expect(display.title, '@bob');
      expect(display.title, isNot(contains('Bobson')));
      expect(display.avatarUrl, isNull);
    });

    test('names who is being waited on', () {
      expect(
        pendingInviteSubtitle(room, englishLocalizations),
        'Waiting for @bob to accept',
      );
    });

    test('counts several people being waited on', () async {
      await syncRoom(room, state: [invite('@carol:example.org')]);

      expect(
        pendingInviteSubtitle(room, englishLocalizations),
        'Waiting for 2 people to accept',
      );
    });

    test('keeps a named group\'s own name and avatar', () async {
      await setRoomName('Weekend plans');

      final display = roomInviteDisplay(room, englishLocalizations);

      expect(display.awaitingAcceptance, isTrue);
      expect(display.title, 'Weekend plans');
    });
  });

  test('stops being pending once the invitee joins', () async {
    await syncRoom(
      room,
      state: [
        User('@me:example.org', membership: 'join', room: room),
        User(
          '@bob:example.org',
          membership: 'join',
          displayName: 'Bob',
          room: room,
        ),
      ],
    );

    expect(isAwaitingInviteAcceptance(room), isFalse);
    final display = roomInviteDisplay(room, englishLocalizations);
    expect(display.awaitingAcceptance, isFalse);
    expect(display.title, room.getLocalizedDisplayname());
    expect(display.avatarUrl, room.avatar);
  });

  test('a group where one of two invitees joined is not pending', () async {
    await syncRoom(
      room,
      state: [
        User('@me:example.org', membership: 'join', room: room),
        User(
          '@bob:example.org',
          membership: 'join',
          displayName: 'Bob',
          room: room,
        ),
        invite('@carol:example.org'),
      ],
    );

    expect(isAwaitingInviteAcceptance(room), isFalse);
  });

  test('an ordinary chat with nobody invited is not pending', () async {
    await syncRoom(
      room,
      state: [User('@me:example.org', membership: 'join', room: room)],
    );

    expect(isAwaitingInviteAcceptance(room), isFalse);
    expect(pendingInvitees(room), isEmpty);
    expect(
      pendingInviteSubtitle(room, englishLocalizations),
      'Waiting for them to accept',
    );
  });

  group('an invitation waiting on this user', () {
    setUp(() async {
      room = buildTestRoom(client, membership: Membership.invite);
      await syncRoom(
        room,
        state: [
          invite('@me:example.org', senderId: '@alice:example.org'),
          User(
            '@alice:example.org',
            membership: 'join',
            displayName: 'Alice',
            room: room,
          ),
        ],
      );
    });

    test('is an incoming invite, not an outgoing one', () {
      expect(isIncomingInvite(room), isTrue);
      expect(isAwaitingInviteAcceptance(room), isFalse);
    });

    test('knows who sent it', () {
      expect(inviterId(room), '@alice:example.org');
    });

    test('nothing is withheld from the person deciding', () {
      final display = roomInviteDisplay(room, englishLocalizations);

      expect(display.awaitingAcceptance, isFalse);
      expect(display.title, room.getLocalizedDisplayname());
      expect(display.avatarUrl, room.avatar);
    });

    test('an unnamed chat is shown as the person who sent it', () {
      final view = incomingInviteView(room, englishLocalizations);

      expect(view.inviterId, '@alice:example.org');
      expect(view.inviterName, 'Alice');
      expect(view.inviterNamed, isTrue);
      expect(view.name, 'Alice');
      expect(view.group, isFalse);
      expect(view.community, isFalse);
    });

    test('a named group is shown by its own name', () async {
      await setRoomName('Book club');

      final view = incomingInviteView(room, englishLocalizations);

      expect(view.name, 'Book club');
      expect(view.inviterName, 'Alice');
      expect(view.group, isTrue);
    });
  });

  test('an invitation from nobody known reads as from someone', () {
    room = buildTestRoom(client, membership: Membership.invite);

    final view = incomingInviteView(room, englishLocalizations);

    expect(view.inviterId, isNull);
    expect(view.inviterName, 'Someone');
    expect(view.inviterNamed, isFalse);
  });

  group('restored from disk, with no member state loaded', () {
    setUp(() {
      room = Room(
        id: '!room:example.org',
        client: client,
        membership: Membership.invite,
        summary: RoomSummary.fromJson({
          'm.heroes': ['@alice:example.org'],
          'm.joined_member_count': 1,
          'm.invited_member_count': 1,
        }),
      );
    });

    test('still knows who invited us, from the summary heroes', () {
      expect(inviterId(room), '@alice:example.org');
    });

    test('reads a profile-substituted member event as not loaded', () async {
      await syncRoom(
        room,
        state: [User('@me:example.org', membership: 'invite', room: room)],
      );

      expect(ownInviteMember(room), isNull);
      expect(isDirectInvite(room), isFalse);
      expect(inviterId(room), '@alice:example.org');
    });

    test(
      'loadInviteMembers restores the invitation from the database',
      () async {
        client.database = _MemberDatabase({
          '@me:example.org': (r) => User.fromState(
            stateKey: '@me:example.org',
            senderId: '@alice:example.org',
            typeKey: EventTypes.RoomMember,
            content: {'membership': 'invite', 'is_direct': true},
            room: r,
          ),
          '@alice:example.org': (r) =>
              User('@alice:example.org', displayName: 'Alice', room: r),
        });

        await loadInviteMembers(room);

        expect(ownInviteMember(room)?.senderId, '@alice:example.org');
        expect(isDirectInvite(room), isTrue);
        expect(
          room
              .unsafeGetUserFromMemoryOrFallback('@alice:example.org')
              .displayName,
          'Alice',
        );
      },
    );

    test('loadInviteMembers survives a database that has nothing', () async {
      client.database = _MemberDatabase({});

      await loadInviteMembers(room);

      expect(ownInviteMember(room), isNull);
      expect(isDirectInvite(room), isFalse);
    });
  });

  group("the sender's pending indicator, restored from disk", () {
    setUp(() {
      room = Room(
        id: '!room:example.org',
        client: client,
        summary: RoomSummary.fromJson({
          'm.heroes': ['@bob:example.org'],
          'm.joined_member_count': 1,
          'm.invited_member_count': 1,
        }),
      );
    });

    test('is still pending with no member state at all', () {
      expect(isAwaitingInviteAcceptance(room), isTrue);
      expect(pendingInviteeIds(room), ['@bob:example.org']);
      expect(roomInviteDisplay(room, englishLocalizations).title, '@bob');
      expect(roomInviteDisplay(room, englishLocalizations).avatarUrl, isNull);
      expect(
        pendingInviteSubtitle(room, englishLocalizations),
        'Waiting for @bob to accept',
      );
    });

    test('stops being pending once the summary shows two joined', () async {
      await syncRoom(
        room,
        summary: RoomSummary.fromJson({
          'm.heroes': ['@bob:example.org'],
          'm.joined_member_count': 2,
          'm.invited_member_count': 0,
        }),
      );

      expect(isAwaitingInviteAcceptance(room), isFalse);
    });
  });

  late List<String> requests;

  Client recordingClient({
    Map<String, User Function(Room)> members = const {},
    http.Response? Function(http.Request request)? answer,
  }) {
    requests = [];
    final httpClient = FakeHttpClient((request) async {
      requests.add('${request.method} ${request.url.path}');
      return answer?.call(request) ?? http.Response('{}', 200);
    });
    return Client(
        'test',
        database: _MemberDatabase(members),
        httpClient: httpClient,
      )
      ..userID = '@me:example.org'
      ..homeserver = Uri.parse('https://example.org')
      ..accessToken = 'test-token';
  }

  group('inviting someone', () {
    late http.Response inviteAnswer;

    setUp(() {
      inviteAnswer = http.Response('{}', 200);
      final client = recordingClient(
        answer: (request) => request.url.path.endsWith('/invite')
            ? inviteAnswer
            : notAMemberAnswer(request),
      );
      room = buildTestRoom(client);
      client.rooms.add(room);
    });

    String? membershipOf(String userId) =>
        room.getState(EventTypes.RoomMember, userId)?.content['membership']
            as String?;

    test('sends an invitation to someone not in the room', () async {
      expect(await inviteToRoom(room, '@bob:example.org'), InviteOutcome.sent);
      expect(requests.where((r) => r.endsWith('/invite')), hasLength(1));
    });

    test('shows the person as invited at once', () async {
      await inviteToRoom(room, '@bob:example.org');

      expect(membershipOf('@bob:example.org'), 'invite');
    });

    test('invites someone who left again', () async {
      await syncRoom(
        room,
        state: [User('@bob:example.org', membership: 'leave', room: room)],
      );

      expect(await inviteToRoom(room, '@bob:example.org'), InviteOutcome.sent);
    });

    test('sends nothing to someone already in the room', () async {
      await syncRoom(
        room,
        state: [User('@bob:example.org', membership: 'join', room: room)],
      );

      expect(
        await inviteToRoom(room, '@bob:example.org'),
        InviteOutcome.alreadyMember,
      );
      expect(requests, isEmpty);
    });

    test('sends nothing to someone already invited', () async {
      await syncRoom(room, state: [invite('@bob:example.org')]);

      expect(
        await inviteToRoom(room, '@bob:example.org'),
        InviteOutcome.alreadyInvited,
      );
      expect(requests, isEmpty);
    });

    test('a refused invitation fails and shows nobody as invited', () async {
      inviteAnswer = http.Response(
        '{"errcode": "M_FORBIDDEN", "error": "Not allowed"}',
        403,
      );

      await expectLater(
        inviteToRoom(room, '@bob:example.org'),
        throwsA(isA<MatrixException>()),
      );
      expect(membershipOf('@bob:example.org'), isNull);
    });

    test('an unknown username fails', () async {
      inviteAnswer = http.Response(
        '{"errcode": "M_NOT_FOUND", "error": "Unknown user"}',
        404,
      );

      await expectLater(
        inviteToRoom(room, '@nobody:example.org'),
        throwsA(isA<MatrixException>()),
      );
    });
  });

  group('accepting an invitation', () {
    Room invitedRoom(Client client) =>
        buildTestRoom(client, membership: Membership.invite, partial: true);

    test('restores the inviter, then joins', () async {
      final client = recordingClient(
        answer: (request) => request.url.path.endsWith('/join')
            ? http.Response('{"room_id":"!room:example.org"}', 200)
            : null,
        members: {
          '@me:example.org': (r) => User.fromState(
            stateKey: '@me:example.org',
            senderId: '@bob:example.org',
            typeKey: EventTypes.RoomMember,
            content: const {'membership': 'invite'},
            room: r,
          ),
        },
      );
      final room = invitedRoom(client);

      await acceptInvite(room);

      expect(ownInviteMember(room)?.senderId, '@bob:example.org');
      expect(requests.where((r) => r.endsWith('/join')), hasLength(1));
    });

    test('a refused join fails', () async {
      final client = recordingClient(
        answer: (request) => request.url.path.endsWith('/join')
            ? http.Response('{"errcode":"M_FORBIDDEN","error":"no"}', 403)
            : null,
      );

      await expectLater(
        acceptInvite(invitedRoom(client)),
        throwsA(isA<MatrixException>()),
      );
    });
  });

  group('declining an invitation', () {
    Future<Room> invitedRoom(Client client, {required bool isDirect}) async {
      final room = buildTestRoom(client, membership: Membership.invite);
      await syncRoom(
        room,
        state: [
          roomState(
            room,
            EventTypes.RoomMember,
            {'membership': 'invite', if (isDirect) 'is_direct': true},
            stateKey: '@me:example.org',
            senderId: '@bob:example.org',
          ),
        ],
      );
      return room;
    }

    test('a declined direct chat is left and then forgotten', () async {
      final client = recordingClient();

      await declineInvite(await invitedRoom(client, isDirect: true));

      expect(requests.where((r) => r.endsWith('/leave')), hasLength(1));
      expect(requests.where((r) => r.endsWith('/forget')), hasLength(1));
      expect(
        requests.indexWhere((r) => r.endsWith('/leave')),
        lessThan(requests.indexWhere((r) => r.endsWith('/forget'))),
      );
    });

    test('a declined group invitation is left but kept', () async {
      final client = recordingClient();

      await declineInvite(await invitedRoom(client, isDirect: false));

      expect(requests.where((r) => r.endsWith('/leave')), hasLength(1));
      expect(requests.where((r) => r.endsWith('/forget')), isEmpty);
    });

    test('a restored invitation is still recognised as direct', () async {
      final client = recordingClient(
        members: {
          '@me:example.org': (r) => User.fromState(
            stateKey: '@me:example.org',
            senderId: '@bob:example.org',
            typeKey: EventTypes.RoomMember,
            content: const {'membership': 'invite', 'is_direct': true},
            room: r,
          ),
        },
      );

      await declineInvite(
        buildTestRoom(client, membership: Membership.invite, partial: true),
      );

      expect(requests.where((r) => r.endsWith('/forget')), hasLength(1));
    });
  });
}
