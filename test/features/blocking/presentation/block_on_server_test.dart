import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';
import 'package:zuno/features/blocking/presentation/block_person.dart';

import '../../../helpers/fake_http.dart';
import '../../../helpers/fake_matrix.dart';
import '../../../helpers/fake_sync_server.dart';

void main() {
  late List<http.Request> requests;
  final ended = <String>[];
  Future<void> endCallsIn(Iterable<String> roomIds) async =>
      ended.addAll(roomIds);
  late Client client;
  var refuseAccountData = false;

  setUp(() {
    ended.clear();
    requests = [];
    refuseAccountData = false;
    client = buildTestClient(
      userId: '@me:example.org',
      database: SyncingFakeDatabaseApi(),
      httpClient: FakeHttpClient((request) {
        if (request.url.path.endsWith('/sync')) {
          return Completer<http.Response>().future;
        }
        if (request.url.path.endsWith('/filter')) {
          return Future.value(
            http.Response(jsonEncode({'filter_id': '1'}), 200),
          );
        }
        requests.add(request);
        if (refuseAccountData && request.url.path.contains('/account_data/')) {
          return Future.value(
            http.Response(jsonEncode({'errcode': 'M_UNKNOWN'}), 500),
          );
        }
        return Future.value(http.Response('{}', 200));
      }),
    )..homeserver = Uri.parse('https://example.org');
    client.bearerToken = 'token';
    addTearDown(client.abortSync);
  });

  Room addRoom(String id, Membership membership) {
    final room = buildTestRoom(client, id: id, membership: membership);
    client.rooms.add(room);
    return room;
  }

  Future<void> inviteFrom(Room room, String sender) => syncRoom(
    room,
    state: [
      buildTestEvent(
        room,
        eventId: '\$invite-${room.id}',
        senderId: sender,
        type: EventTypes.RoomMember,
        stateKey: '@me:example.org',
        content: {'membership': 'invite'},
      ),
    ],
  );

  Iterable<String> leftRooms() => requests
      .where((r) => r.url.path.endsWith('/leave'))
      .map((r) => Uri.decodeComponent(r.url.pathSegments[4]));

  test('stores the person in the blocked list on the server', () async {
    await blockOnServer(
      client,
      const UserId('@ann:example.org'),
      endCallsIn: endCallsIn,
    );

    final stored = requests.singleWhere(
      (r) => r.url.path.endsWith('/account_data/m.ignored_user_list'),
    );
    expect(stored.method, 'PUT');
    expect(jsonDecode(stored.body), {
      'ignored_users': {'@ann:example.org': <String, Object?>{}},
    });
  });

  test('a refusal from the server surfaces', () async {
    refuseAccountData = true;

    await expectLater(
      blockOnServer(
        client,
        const UserId('@ann:example.org'),
        endCallsIn: endCallsIn,
      ),
      throwsA(isA<MatrixException>()),
    );
  });

  test('leaves the chat with them and declines their invitation, '
      'and nothing else', () async {
    addRoom('!chat:example.org', Membership.join);
    client.accountData['m.direct'] = BasicEvent(
      type: 'm.direct',
      content: {
        '@ann:example.org': ['!chat:example.org'],
      },
    );
    await inviteFrom(
      addRoom('!invite:example.org', Membership.invite),
      '@ann:example.org',
    );
    await inviteFrom(
      addRoom('!other:example.org', Membership.invite),
      '@ben:example.org',
    );
    addRoom('!shared:example.org', Membership.join);

    await blockOnServer(
      client,
      const UserId('@ann:example.org'),
      endCallsIn: endCallsIn,
    );

    expect(
      leftRooms(),
      unorderedEquals(['!chat:example.org', '!invite:example.org']),
    );
  });

  test('ends a call in the chat with them before leaving it', () async {
    addRoom('!chat:example.org', Membership.join);
    addRoom('!shared:example.org', Membership.join);
    client.accountData['m.direct'] = BasicEvent(
      type: 'm.direct',
      content: {
        '@ann:example.org': ['!chat:example.org'],
      },
    );
    final leftWhenEnding = <String>[];

    await blockOnServer(
      client,
      const UserId('@ann:example.org'),
      endCallsIn: (roomIds) async {
        ended.addAll(roomIds);
        leftWhenEnding.addAll(leftRooms());
      },
    );

    expect(ended, ['!chat:example.org']);
    expect(leftWhenEnding, isEmpty);
  });
}
