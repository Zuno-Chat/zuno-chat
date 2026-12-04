import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';
import 'package:zuno/core/matrix/rooms/permissions/room_permission.dart';
import 'package:zuno/core/matrix/rooms/permissions/room_roles.dart';
import 'package:zuno/core/matrix/rooms/room_access.dart';

import '../../../helpers/fake_http.dart';
import '../../../helpers/fake_matrix.dart';

void main() {
  group('roomAccessOf', () {
    for (final (name, rule, access) in [
      (
        'reads a public join rule as public',
        JoinRules.public,
        RoomAccess.public,
      ),
      (
        'reads an invite join rule as private',
        JoinRules.invite,
        RoomAccess.private,
      ),
      (
        'reads a join rule restricted to a community as community',
        JoinRules.restricted,
        RoomAccess.community,
      ),
      (
        'reads knock-restricted as community too',
        JoinRules.knockRestricted,
        RoomAccess.community,
      ),
      ('reads knock as ask to join', JoinRules.knock, RoomAccess.askToJoin),
      ('treats a missing join rule as private', null, RoomAccess.private),
    ]) {
      test(name, () async {
        final room = buildTestRoom(buildTestClient(userId: '@me:example.org'));
        if (rule != null) await setJoinRule(room, rule);

        expect(roomAccessOf(room), access);
      });
    }
  });

  group('allowedRoomIdsOf', () {
    test('reads the rooms whose members may join, skipping anything '
        'else', () async {
      final room = buildTestRoom(buildTestClient(userId: '@me:example.org'));
      await syncRoom(
        room,
        state: [
          roomState(room, EventTypes.RoomJoinRules, {
            'join_rule': 'restricted',
            'allow': [
              {'type': 'm.room_membership', 'room_id': '!club:example.org'},
              {'type': 'org.example.other', 'room_id': '!other:example.org'},
              {'type': 'm.room_membership'},
              'junk',
              {'type': 'm.room_membership', 'room_id': '!hall:example.org'},
            ],
          }, senderId: '@admin:example.org'),
        ],
      );

      expect(allowedRoomIdsOf(room), [
        '!club:example.org',
        '!hall:example.org',
      ]);
    });

    test('a room without an allow list allows no room', () async {
      final room = buildTestRoom(buildTestClient(userId: '@me:example.org'));
      await setJoinRule(room, JoinRules.public);

      expect(allowedRoomIdsOf(room), isEmpty);
    });
  });

  group('listedRoomAccess', () {
    test('reads a listed join rule the way a room reads its own', () {
      expect(listedRoomAccess('public'), RoomAccess.public);
      expect(listedRoomAccess('restricted'), RoomAccess.community);
      expect(listedRoomAccess('knock_restricted'), RoomAccess.community);
      expect(listedRoomAccess('knock'), RoomAccess.askToJoin);
      expect(listedRoomAccess('invite'), RoomAccess.private);
    });

    test('a listing without a join rule means public', () {
      expect(listedRoomAccess(null), RoomAccess.public);
    });

    test('an unknown join rule is private', () {
      expect(listedRoomAccess('org.example.secret'), RoomAccess.private);
    });
  });

  group('canChangeRoomAccess', () {
    test('admins of a group can', () async {
      final room = buildTestRoom(buildTestClient(userId: '@me:example.org'));
      await setPowerLevels(room, {
        'users': {'@me:example.org': 100},
      });

      expect(canChangeRoomAccess(room), isTrue);
    });

    test('moderators cannot', () async {
      final room = buildTestRoom(buildTestClient(userId: '@me:example.org'));
      await setPowerLevels(room, {
        'users': {'@me:example.org': 50},
      });

      expect(canChangeRoomAccess(room), isFalse);
    });

    test('nobody can in a direct chat', () async {
      final client = buildTestClient(userId: '@me:example.org');
      final room = buildTestRoom(client);
      await setPowerLevels(room, {
        'users': {'@me:example.org': 100},
      });
      client.accountData['m.direct'] = BasicEvent(
        type: 'm.direct',
        content: {
          '@bob:example.org': [room.id],
        },
      );

      expect(canChangeRoomAccess(room), isFalse);
    });
  });

  group('setRoomAccess', () {
    late List<http.Request> requests;
    late Room room;
    http.Response? listingResponse;

    setUp(() {
      requests = [];
      listingResponse = null;
      final client = buildTestClient(
        userId: '@me:example.org',
        httpClient: FakeHttpClient((request) async {
          requests.add(request);
          final refusal = listingResponse;
          if (refusal != null &&
              request.url.pathSegments.contains('directory')) {
            return refusal;
          }
          return http.Response(jsonEncode({'event_id': r'$evt'}), 200);
        }),
      );
      client.baseUri = Uri.parse('https://example.org');
      client.bearerToken = 'test-token';
      room = buildTestRoom(client);
      client.rooms.add(room);
    });

    Future<Room> addListingCommunity(
      String id, {
      required String sender,
    }) async {
      final community = buildTestRoom(room.client, id: id);
      await syncRoom(
        community,
        state: [
          buildTestEvent(
            community,
            eventId: r'$create',
            senderId: sender,
            type: EventTypes.RoomCreate,
            stateKey: '',
            content: {'type': 'm.space'},
          ),
          buildTestEvent(
            community,
            eventId: r'$child',
            senderId: sender,
            type: EventTypes.SpaceChild,
            stateKey: room.id,
            content: {
              'via': ['example.org'],
            },
          ),
        ],
      );
      return community;
    }

    test('public lists the room, then sets the join rule', () async {
      await setRoomAccess(room, RoomAccess.public);

      expect(requests, hasLength(2));
      expect(requests[0].url.pathSegments, contains('directory'));
      expect(requests[0].url.pathSegments.last, '!room:example.org');
      expect(jsonDecode(requests[0].body), {'visibility': 'public'});
      expect(requests[1].url.pathSegments, contains('m.room.join_rules'));
      expect(jsonDecode(requests[1].body), {'join_rule': 'public'});
      expect(roomAccessOf(room), RoomAccess.public);
    });

    test('private sets an invite join rule, then unlists the room', () async {
      await setJoinRule(room, JoinRules.public);

      await setRoomAccess(room, RoomAccess.private);

      expect(requests[0].url.pathSegments, contains('m.room.join_rules'));
      expect(jsonDecode(requests[0].body), {'join_rule': 'invite'});
      expect(requests[1].url.pathSegments, contains('directory'));
      expect(jsonDecode(requests[1].body), {'visibility': 'private'});
      expect(roomAccessOf(room), RoomAccess.private);
    });

    test('community opens the room to members of its communities, then '
        'unlists it', () async {
      final club = await addListingCommunity(
        '!club:example.org',
        sender: '@me:example.org',
      );
      await syncRoom(
        room,
        state: [
          buildTestEvent(
            room,
            eventId: r'$parent',
            senderId: '@me:example.org',
            type: EventTypes.SpaceParent,
            stateKey: club.id,
            content: {
              'via': ['example.org'],
            },
          ),
        ],
      );
      await setJoinRule(room, JoinRules.public);

      await setRoomAccess(room, RoomAccess.community);

      expect(requests[0].url.pathSegments, contains('m.room.join_rules'));
      expect(jsonDecode(requests[0].body), {
        'join_rule': 'restricted',
        'allow': [
          {'type': 'm.room_membership', 'room_id': '!club:example.org'},
        ],
      });
      expect(requests[1].url.pathSegments, contains('directory'));
      expect(jsonDecode(requests[1].body), {'visibility': 'private'});
      expect(roomAccessOf(room), RoomAccess.community);
    });

    test('ask to join lets people knock, then unlists the room', () async {
      await setJoinRule(room, JoinRules.restricted);

      await setRoomAccess(room, RoomAccess.askToJoin);

      expect(requests[0].url.pathSegments, contains('m.room.join_rules'));
      expect(jsonDecode(requests[0].body), {'join_rule': 'knock'});
      expect(requests[1].url.pathSegments, contains('directory'));
      expect(jsonDecode(requests[1].body), {'visibility': 'private'});
      expect(roomAccessOf(room), RoomAccess.askToJoin);
    });

    test('community is refused for a room no community holds', () async {
      await expectLater(
        setRoomAccess(room, RoomAccess.community),
        throwsA(isA<StateError>()),
      );
      expect(requests, isEmpty);
    });

    test('a community listing the room without the room naming it is never '
        'let in', () async {
      await addListingCommunity(
        '!mallory:example.org',
        sender: '@mallory:example.org',
      );

      await expectLater(
        setRoomAccess(room, RoomAccess.community),
        throwsA(isA<StateError>()),
      );
      expect(requests, isEmpty);
    });

    test(
      'leaves the room private when the server refuses to list it',
      () async {
        listingResponse = http.Response(
          jsonEncode({
            'errcode': 'M_UNKNOWN',
            'error': 'Not allowed to publish room',
          }),
          403,
        );

        await expectLater(
          setRoomAccess(room, RoomAccess.public),
          throwsA(isA<RoomListingRefused>()),
        );

        expect(requests, hasLength(1));
        expect(roomAccessOf(room), RoomAccess.private);
      },
    );

    test('passes other listing errors through unchanged', () async {
      listingResponse = http.Response(
        jsonEncode({'errcode': 'M_UNKNOWN', 'error': 'Internal error'}),
        500,
      );

      await expectLater(
        setRoomAccess(room, RoomAccess.public),
        throwsA(isA<MatrixException>()),
      );

      expect(roomAccessOf(room), RoomAccess.private);
    });
  });

  group('createGroupRoom', () {
    late List<http.Request> requests;
    late Client client;
    http.Response? createResponse;

    Map<String, Object?> createBody() =>
        jsonDecode(requests.single.body) as Map<String, Object?>;

    Object? historyOf(Map<String, Object?> body) => [
      for (final state in body['initial_state'] as List)
        if ((state as Map)['type'] == EventTypes.HistoryVisibility)
          state['content'],
    ].single;

    Object? callsLevel(Map<String, Object?> body) =>
        ((body['power_level_content_override'] as Map)['events']
            as Map)['m.call.member'];

    setUp(() {
      requests = [];
      createResponse = null;
      client = buildTestClient(
        userId: '@me:example.org',
        httpClient: FakeHttpClient((request) async {
          requests.add(request);
          return createResponse ??
              http.Response(jsonEncode({'room_id': '!new:example.org'}), 200);
        }),
      );
      client.baseUri = Uri.parse('https://example.org');
      client.bearerToken = 'test-token';
      client.rooms.add(buildTestRoom(client, id: '!new:example.org'));
    });

    test('private creates an unlisted, invite-only, encrypted room', () async {
      final roomId = await createGroupRoom(
        client,
        name: 'Book club',
        access: RoomAccess.private,
      );

      expect(roomId, '!new:example.org');
      expect(requests.single.url.pathSegments.last, 'createRoom');
      final body = createBody();
      expect(body['name'], 'Book club');
      expect(body['preset'], 'private_chat');
      expect(body.containsKey('visibility'), isFalse);
      expect(
        (body['initial_state'] as List).map((s) => (s as Map)['type']),
        contains(EventTypes.Encryption),
      );
      expect(body['power_level_content_override'], defaultGroupPowerLevels());
      expect(callsLevel(body), RoomRole.member.powerLevel);
      expect(historyOf(body), {'history_visibility': 'invited'});
    });

    test(
      'public creates a listed, open room that is still encrypted',
      () async {
        await createGroupRoom(
          client,
          name: 'Chess club',
          access: RoomAccess.public,
        );

        final body = createBody();
        expect(body['preset'], 'public_chat');
        expect(body['visibility'], 'public');
        expect(
          (body['initial_state'] as List).map((s) => (s as Map)['type']),
          contains(EventTypes.Encryption),
        );
        expect(
          body['power_level_content_override'],
          defaultGroupPowerLevels(public: true),
        );
        expect(callsLevel(body), RoomRole.moderator.powerLevel);
        expect(historyOf(body), {'history_visibility': 'invited'});
      },
    );

    test('a direct chat is encrypted and readable from the invite', () async {
      final roomId = await startEncryptedDirectChat(
        client,
        UserId('@bob:example.org'),
      );

      expect(roomId, '!new:example.org');
      final create = jsonDecode(requests.first.body) as Map<String, Object?>;
      expect(create['is_direct'], isTrue);
      expect(create['invite'], ['@bob:example.org']);
      expect(
        (create['initial_state'] as List).map((s) => (s as Map)['type']),
        contains(EventTypes.Encryption),
      );
      expect(historyOf(create), {'history_visibility': 'invited'});
    });

    test('a server that refuses to list rooms creates nothing and says '
        'so', () async {
      createResponse = http.Response(
        jsonEncode({
          'errcode': 'M_FORBIDDEN',
          'error': 'Not allowed to publish room',
        }),
        403,
      );

      await expectLater(
        createGroupRoom(client, name: 'Chess club', access: RoomAccess.public),
        throwsA(isA<RoomListingRefused>()),
      );
      expect(requests, hasLength(1));
    });

    test('passes other create errors through unchanged', () async {
      createResponse = http.Response(
        jsonEncode({'errcode': 'M_UNKNOWN', 'error': 'Internal error'}),
        500,
      );

      await expectLater(
        createGroupRoom(client, name: 'Chess club', access: RoomAccess.public),
        throwsA(isA<MatrixException>()),
      );
    });
  });
}
