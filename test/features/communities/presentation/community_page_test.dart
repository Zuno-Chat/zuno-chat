import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/matrix/client/matrix_client_provider.dart';
import 'package:zuno/core/matrix/rooms/joinable_rooms_feed.dart';
import 'package:zuno/core/navigation/chat_route.dart';
import 'package:zuno/core/settings/app_preferences_provider.dart';
import 'package:zuno/core/settings/matrix_experience.dart';
import 'package:zuno/core/ui/zuno_theme.dart';
import 'package:zuno/features/chat/presentation/room_page.dart';
import 'package:zuno/features/communities/presentation/community_page.dart';
import 'package:zuno/features/rooms/presentation/chat_row.dart';

import '../../../helpers/fake_call_provider_discovery.dart';
import '../../../helpers/fake_http.dart';
import '../../../helpers/fake_matrix.dart';
import '../../../helpers/layout_matrix.dart';
import '../../../helpers/room_opening_channels.dart';
import '../../../helpers/route_launcher.dart';

const _me = '@me:example.org';

class _StoredStateDatabase extends TimelineCapableFakeDatabaseApi
    with MediaCapableDatabase {
  List<Event> states = [];

  @override
  Future<List<Event>> getUnimportantRoomEventStatesForRoom(
    List<String> events,
    Room room,
  ) async => states;
}

void main() {
  late Client client;
  late _StoredStateDatabase stored;
  late Room club;
  late List<http.Request> requests;
  late Completer<List<SpaceRoomsChunk$2>> more;
  late int loads;
  late bool offline;
  bool Function(String path)? refuse;
  Completer<void>? holdPushRules;
  Completer<void>? holdJoin;
  Room? opened;

  Event stateEvent(
    Room room,
    String type,
    Map<String, Object?> content, {
    String stateKey = '',
  }) => buildTestEvent(
    room,
    eventId: '\$$type-${room.id}-$stateKey',
    senderId: _me,
    type: type,
    stateKey: stateKey,
    content: content,
    originServerTs: DateTime(2026),
  );

  Future<void> putState(
    Room room,
    String type,
    Map<String, Object?> content, {
    String stateKey = '',
  }) => syncRoom(
    room,
    state: [stateEvent(room, type, content, stateKey: stateKey)],
  );

  Future<Room> member(
    String id,
    String name, {
    bool namesCommunity = true,
    int notificationCount = 0,
  }) async {
    final room = buildTestRoom(
      client,
      id: id,
      notificationCount: notificationCount,
    );
    await syncRoom(
      room,
      state: [
        stateEvent(room, EventTypes.Encryption, {
          'algorithm': AlgorithmTypes.megolmV1AesSha2,
        }),
        stateEvent(room, EventTypes.RoomName, {'name': name}),
        if (namesCommunity)
          stateEvent(room, EventTypes.SpaceParent, {
            'via': ['example.org'],
          }, stateKey: club.id),
      ],
      timeline: [
        buildTestEvent(
          room,
          eventId: '\$msg-$id',
          senderId: '@maya:example.org',
          content: {'msgtype': 'm.text', 'body': 'Spare shoes in 41'},
          originServerTs: clock.now(),
        ),
      ],
    );
    await putState(club, EventTypes.SpaceChild, {
      'via': ['example.org'],
    }, stateKey: id);
    return room;
  }

  const adminLevels = {
    'users': {_me: 100},
    'events_default': 100,
    'state_default': 100,
    'events': {EventTypes.SpaceChild: 50},
  };
  const clubTopic = {'topic': 'Bouldering on Saturdays'};

  Future<void> makeAdmin() =>
      putState(club, EventTypes.RoomPowerLevels, adminLevels);

  Future<Room> buildClub({bool coldStart = false}) async {
    final room = buildTestRoom(
      client,
      id: '!club:example.org',
      partial: coldStart,
    );
    await syncRoom(
      room,
      state: [
        stateEvent(room, EventTypes.RoomCreate, {'type': 'm.space'}),
        stateEvent(room, EventTypes.RoomName, {'name': 'Climbing club'}),
        stateEvent(room, EventTypes.RoomTopic, clubTopic),
        stateEvent(room, EventTypes.RoomJoinRules, {'join_rule': 'invite'}),
        stateEvent(room, EventTypes.RoomPowerLevels, {
          'users': {_me: 0},
          'events_default': 100,
          'state_default': 100,
          'invite': 0,
          'events': {EventTypes.SpaceChild: 50},
        }),
        stateEvent(room, EventTypes.SpaceChild, {
          'via': ['example.org'],
        }, stateKey: '!beginners:example.org'),
      ],
      summary: RoomSummary.fromJson({'m.joined_member_count': 24}),
    );
    return room;
  }

  SpaceRoomsChunk$2 chunk(
    String id,
    String name, {
    int members = 8,
    String? joinRule,
    String topic = 'Start here if you are new',
    String? alias,
    String? encryption,
    List<String>? allowed,
  }) => SpaceRoomsChunk$2.fromJson({
    'room_id': id,
    'name': name,
    'topic': topic,
    'num_joined_members': members,
    'guest_can_join': false,
    'world_readable': false,
    'children_state': <Object>[],
    'join_rule': ?joinRule,
    'canonical_alias': ?alias,
    'encryption': ?encryption,
    'allowed_room_ids': ?allowed,
  });

  Finder inSheet(Finder finder) =>
      find.descendant(of: find.byType(BottomSheet), matching: finder);

  Future<List<Override>> overrides({List<String> asked = const []}) async {
    SharedPreferences.setMockInitialValues({
      if (asked.isNotEmpty) 'communities.asked.$_me': asked,
    });
    final prefs = await SharedPreferences.getInstance();
    return [
      matrixClientProvider.overrideWithValue(client),
      sharedPreferencesProvider.overrideWithValue(prefs),
      fakeCallDiscoveryOverride(),
    ];
  }

  setUp(() async {
    requests = [];
    loads = 0;
    opened = null;
    offline = false;
    refuse = null;
    holdPushRules = null;
    holdJoin = null;
    stored = _StoredStateDatabase();
    client = buildTestClient(
      userId: _me,
      database: stored,
      httpClient: FakeHttpClient((request) async {
        requests.add(request);
        final path = Uri.decodeComponent(request.url.path);
        if (offline) {
          throw http.ClientException('Failed host lookup', request.url);
        }
        if (path.contains('/pushrules/')) await holdPushRules?.future;
        if (refuse?.call(path) ?? false) {
          return http.Response(
            jsonEncode({'errcode': 'M_FORBIDDEN', 'error': 'no'}),
            403,
          );
        }
        if (path.endsWith('/versions')) {
          return http.Response(
            jsonEncode({
              'versions': ['v1.11'],
            }),
            200,
          );
        }
        if (path.endsWith('/members')) {
          return http.Response(
            jsonEncode({
              'chunk': [
                for (final user in club.getParticipants())
                  {
                    'type': EventTypes.RoomMember,
                    'state_key': user.id,
                    'sender': user.id,
                    'event_id': '\$member-${user.id}',
                    'origin_server_ts': 0,
                    'content': {
                      'membership': user.membership.name,
                      'displayname': ?user.displayName,
                    },
                  },
              ],
            }),
            200,
          );
        }
        if (path.contains('/knock/')) {
          return http.Response(
            jsonEncode({'room_id': path.split('/').last}),
            200,
          );
        }
        if (path.contains('/join/')) {
          await holdJoin?.future;
          final id = path.split('/join/').last;
          if (client.getRoomById(RoomId(id)) case final room?) {
            await syncRoom(room, membership: Membership.join);
          }
          return http.Response(jsonEncode({'room_id': id}), 200);
        }
        if (path.endsWith('/createRoom')) {
          return http.Response(
            jsonEncode({'room_id': '!new:example.org'}),
            200,
          );
        }
        if (notAMemberAnswer(request) case final answer?) return answer;
        if (path.contains('/state/')) {
          return http.Response(jsonEncode({'event_id': r'$state'}), 200);
        }
        return http.Response('{}', 200);
      }),
    );
    client.baseUri = Uri.parse('https://example.org');
    client.bearerToken = 'test-token';
    club = await buildClub();
  });

  GetSpaceHierarchyResponse page(
    List<SpaceRoomsChunk$2> rooms, {
    String? next,
  }) => GetSpaceHierarchyResponse(rooms: rooms, nextBatch: next);

  Future<void> pump(
    WidgetTester tester, {
    CommunityRoomsPageLoader? loadRooms,
    bool matrixExperience = false,
  }) async {
    more = Completer();
    final scope = await overrides();
    await tester.pumpWidget(
      ProviderScope(
        overrides: scope,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: zunoLightTheme,
          builder: (context, child) =>
              MatrixExperience(on: matrixExperience, child: child!),
          home: CommunityPage(
            community: club,
            loadRooms:
                loadRooms ??
                (_, {from}) {
                  loads++;
                  return more.future.then(page);
                },
            openRoom: (_, room) => opened = room,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> pushPage(WidgetTester tester, {String? overChat}) async {
    final scope = await overrides();
    final chats = OpenChatObserver();
    addTearDown(chats.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: scope,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: zunoLightTheme,
          navigatorObservers: [chats],
          home: routeLauncher(
            (_) => CommunityPage(
              community: club,
              loadRooms: (_, {from}) async => page(const []),
            ),
            chat: overChat,
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('shows the community, its members and access, and the rooms '
      'you are in', (tester) async {
    await member('!gear:example.org', 'Gear swap');

    await pump(tester);

    expect(find.text('Climbing club'), findsOneWidget);
    expect(find.text('Private'), findsOneWidget);
    expect(find.text('24 members'), findsOneWidget);
    expect(find.text('Bouldering on Saturdays'), findsOneWidget);
    expect(find.text('Your rooms'), findsOneWidget);
    expect(find.text('Gear swap'), findsOneWidget);
    expect(find.byType(ChatRow), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('after a cold start, the rest of the community is read from '
      'this device', (tester) async {
    client.rooms.remove(club);
    club = await buildClub(coldStart: true);
    stored.states = [
      stateEvent(club, EventTypes.RoomJoinRules, {'join_rule': 'invite'}),
      stateEvent(club, EventTypes.RoomTopic, clubTopic),
      stateEvent(club, EventTypes.RoomPowerLevels, adminLevels),
    ];

    await pump(tester);
    await tester.pump();

    expect(club.partial, isFalse);
    expect(find.text('Bouldering on Saturdays'), findsOneWidget);
    expect(find.text('New room'), findsOneWidget);
    expect(requests, isEmpty);
  });

  testWidgets('rooms you can join load once the page opens, without the ones '
      'you are in', (tester) async {
    await member('!gear:example.org', 'Gear swap');
    await pump(tester);

    more.complete([
      chunk('!gear:example.org', 'Gear swap'),
      chunk('!beginners:example.org', 'Beginners'),
    ]);
    await tester.pump();

    expect(loads, 1);
    expect(find.text('More rooms'), findsOneWidget);
    expect(find.text('Beginners'), findsOneWidget);
    expect(find.text('8 members · Start here if you are new'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Join'), findsOneWidget);
  });

  testWidgets('a room you can join keeps its button on its row, topic and '
      'all', (tester) async {
    await pump(tester);

    more.complete([chunk('!beginners:example.org', 'Beginners')]);
    await tester.pump();

    final name = tester.getRect(find.text('Beginners'));
    final topic = tester.getRect(
      find.text('8 members · Start here if you are new'),
    );
    final join = tester.getRect(find.widgetWithText(FilledButton, 'Join'));
    expect(join.left, greaterThan(topic.right));
    expect(join.top, lessThan(name.bottom));
  });

  testWidgets('joining a room joins it through the servers the community lists '
      'and opens it', (tester) async {
    await putState(club, EventTypes.SpaceChild, {
      'via': ['other.example'],
    }, stateKey: '!beginners:example.org');
    await pump(tester);
    final beginners = buildTestRoom(
      client,
      id: '!beginners:example.org',
      membership: Membership.invite,
    );
    client.rooms.add(beginners);
    more.complete([chunk(beginners.id, 'Beginners')]);
    await tester.pump();

    await tester.tap(find.widgetWithText(FilledButton, 'Join'));
    await tester.pump();

    final join = requests.firstWhere(
      (r) => Uri.decodeComponent(r.url.path).contains('/join/'),
    );
    expect(
      Uri.decodeComponent(join.url.path),
      '/_matrix/client/v3/join/!beginners:example.org',
    );
    expect(join.url.queryParametersAll['via'], ['other.example']);
    expect(opened, beginners);
  });

  group('a room you can join, tapped', () {
    testWidgets('shows its details: address, access, members, encryption '
        'and the whole topic', (tester) async {
      const topic =
          'Start here if you are new. We meet on Saturdays at the north '
          'wall, bring chalk, and ask anything about routes or gear.';
      await pump(tester);
      more.complete([
        chunk(
          '!beginners:example.org',
          'Beginners',
          members: 12,
          topic: topic,
          alias: '#beginners:example.org',
          encryption: 'm.megolm.v1.aes-sha2',
        ),
      ]);
      await tester.pump();

      await tester.tap(find.text('Beginners'));
      await tester.pumpAndSettle();

      expect(inSheet(find.text('Beginners')), findsOneWidget);
      expect(inSheet(find.text('#beginners')), findsOneWidget);
      expect(inSheet(find.text('Public')), findsOneWidget);
      expect(inSheet(find.text('12 members')), findsOneWidget);
      expect(inSheet(find.text('Encrypted')), findsOneWidget);
      expect(inSheet(find.text(topic)), findsOneWidget);
      expect(
        inSheet(find.widgetWithText(FilledButton, 'Join')),
        findsOneWidget,
      );
      expect(requests.where((r) => r.url.path.contains('/join/')), isEmpty);
    });

    testWidgets('Join in the details joins the room and opens it', (
      tester,
    ) async {
      await pump(tester);
      final beginners = buildTestRoom(
        client,
        id: '!beginners:example.org',
        membership: Membership.invite,
      );
      client.rooms.add(beginners);
      more.complete([chunk(beginners.id, 'Beginners')]);
      await tester.pump();

      await tester.tap(find.text('Beginners'));
      await tester.pumpAndSettle();
      await tester.tap(inSheet(find.widgetWithText(FilledButton, 'Join')));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsNothing);
      expect(
        requests.map((r) => Uri.decodeComponent(r.url.path)),
        contains('/_matrix/client/v3/join/!beginners:example.org'),
      );
      expect(opened, beginners);
    });

    testWidgets('a room open to the community names it', (tester) async {
      await pump(tester);
      more.complete([
        chunk(
          '!beginners:example.org',
          'Beginners',
          joinRule: 'restricted',
          allowed: [club.id],
        ),
      ]);
      await tester.pump();

      await tester.tap(find.text('Beginners'));
      await tester.pumpAndSettle();

      expect(inSheet(find.text('Climbing club')), findsOneWidget);
      expect(inSheet(find.text('Encrypted')), findsNothing);
    });

    testWidgets('a room that asks for joining offers Ask, which sends the '
        'request', (tester) async {
      await pump(tester);
      more.complete([
        chunk('!coaches:example.org', 'Coaches', joinRule: 'knock'),
      ]);
      await tester.pump();

      await tester.tap(find.text('Coaches'));
      await tester.pumpAndSettle();
      expect(inSheet(find.text('Private')), findsOneWidget);
      await tester.tap(inSheet(find.widgetWithText(FilledButton, 'Ask')));
      await tester.pumpAndSettle();

      expect(
        requests.map((r) => Uri.decodeComponent(r.url.path)),
        contains('/_matrix/client/v3/knock/!coaches:example.org'),
      );
      expect(find.widgetWithText(OutlinedButton, 'Requested'), findsOneWidget);
      expect(opened, isNull);
    });

    testWidgets('a room being joined opens no details until the join ends', (
      tester,
    ) async {
      await pump(tester);
      final beginners = buildTestRoom(
        client,
        id: '!beginners:example.org',
        membership: Membership.invite,
      );
      client.rooms.add(beginners);
      more.complete([chunk(beginners.id, 'Beginners')]);
      await tester.pump();
      holdJoin = Completer();

      await tester.tap(find.widgetWithText(FilledButton, 'Join'));
      await tester.pump();
      await tester.tap(find.text('Beginners'));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsNothing);

      holdJoin!.complete();
      await tester.pumpAndSettle();

      expect(opened, beginners);
    });

    testWidgets('closing the details does nothing', (tester) async {
      await pump(tester);
      more.complete([chunk('!beginners:example.org', 'Beginners')]);
      await tester.pump();

      await tester.tap(find.text('Beginners'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsNothing);
      expect(requests.where((r) => r.url.path.contains('/join/')), isEmpty);
      expect(opened, isNull);
    });
  });

  testWidgets('a room the community lists shows under Your rooms even when '
      'it does not name the community back', (tester) async {
    await member('!lounge:example.org', 'Lounge', namesCommunity: false);
    await pump(tester);

    expect(find.text('Your rooms'), findsOneWidget);
    expect(find.text('Lounge'), findsOneWidget);
  });

  testWidgets('tapping a room you are in opens it', (tester) async {
    final gear = await member('!gear:example.org', 'Gear swap');
    await pump(tester);

    await tester.tap(find.text('Gear swap'));

    expect(opened, gear);
  });

  testWidgets('a room the client rebuilt opens as the new room', (
    tester,
  ) async {
    final gear = await member('!gear:example.org', 'Gear swap');
    await pump(tester);
    more.complete(const []);

    client.rooms.remove(gear);
    final rebuilt = await member('!gear:example.org', 'Gear swap');
    await tester.pump();
    await tester.tap(find.text('Gear swap'));

    expect(opened, same(rebuilt));
  });

  testWidgets('rooms that fail to load say so and try again', (tester) async {
    await pump(tester);
    more.completeError(Exception('offline'));
    await tester.pump();

    expect(find.text('Could not load more rooms.'), findsOneWidget);

    more = Completer();
    await tester.tap(find.text('Try again'));
    await tester.pump();
    more.complete([chunk('!trips:example.org', 'Trips')]);
    await tester.pump();

    expect(loads, 2);
    expect(find.text('Trips'), findsOneWidget);
    expect(find.text('Could not load more rooms.'), findsNothing);
  });

  group('more rooms than one page', () {
    late List<String?> asked;

    CommunityRoomsPageLoader pages(
      FutureOr<GetSpaceHierarchyResponse> Function(String? from) answer,
    ) => (_, {from}) async {
      asked.add(from);
      return answer(from);
    };

    setUp(() => asked = []);

    testWidgets('scrolling to the end loads the next rooms', (tester) async {
      await pump(
        tester,
        loadRooms: pages(
          (from) => from == null
              ? page([
                  for (var i = 1; i <= 20; i++)
                    chunk('!room$i:example.org', 'Room $i'),
                ], next: 'p2')
              : page([chunk('!room21:example.org', 'Room 21')]),
        ),
      );
      await tester.pump();
      expect(find.text('Room 1'), findsOneWidget);
      expect(asked, [null]);

      await tester.scrollUntilVisible(
        find.text('Room 21'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();

      expect(asked, [null, 'p2']);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('a later page that fails keeps the rooms shown and tries '
        'again', (tester) async {
      var later = 0;
      await pump(
        tester,
        loadRooms: pages(
          (from) => switch (from) {
            null => page([
              chunk('!beginners:example.org', 'Beginners'),
            ], next: 'p2'),
            _ when later++ == 0 => throw Exception('offline'),
            _ => page([chunk('!trips:example.org', 'Trips')]),
          },
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('Beginners'), findsOneWidget);
      expect(find.text('Could not load more rooms.'), findsOneWidget);

      await tester.tap(find.text('Try again'));
      await tester.pump();

      expect(asked, [null, 'p2', 'p2']);
      expect(find.text('Beginners'), findsOneWidget);
      expect(find.text('Trips'), findsOneWidget);
      expect(find.text('Could not load more rooms.'), findsNothing);
    });

    testWidgets('pulling down starts the list over', (tester) async {
      var starts = 0;
      await pump(
        tester,
        loadRooms: pages(
          (_) => starts++ == 0
              ? page([chunk('!beginners:example.org', 'Beginners')])
              : page([chunk('!trips:example.org', 'Trips')]),
        ),
      );
      await tester.pump();
      expect(find.text('Beginners'), findsOneWidget);

      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(0, 400),
        1000,
      );
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 300));
      }

      expect(asked, [null, null]);
      expect(find.text('Beginners'), findsNothing);
      expect(find.text('Trips'), findsOneWidget);
    });
  });

  testWidgets('a community with no rooms says so', (tester) async {
    await pump(tester);
    more.complete(const []);
    await tester.pump();

    expect(find.text('No rooms here yet'), findsOneWidget);
    expect(find.text('Your rooms'), findsNothing);
    expect(find.text('More rooms'), findsNothing);
  });

  testWidgets('a member can invite but not add rooms or change settings', (
    tester,
  ) async {
    await pump(tester);
    more.complete(const []);

    expect(find.text('Invite'), findsOneWidget);
    expect(find.text('New room'), findsNothing);

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();

    expect(find.text('Community settings'), findsNothing);
    expect(find.text('Roles & permissions'), findsNothing);
    expect(find.text('Leave community'), findsOneWidget);
  });

  testWidgets('an admin can add rooms and change settings', (tester) async {
    await makeAdmin();
    await pump(tester);
    more.complete(const []);

    expect(find.text('New room'), findsOneWidget);

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();

    expect(find.text('Community settings'), findsOneWidget);
  });

  testWidgets('a new room is open to the community and opens once made', (
    tester,
  ) async {
    await makeAdmin();
    await pump(tester);
    more.complete(const []);
    final created = buildTestRoom(client, id: '!new:example.org');

    await tester.tap(find.text('New room'));
    await tester.pumpAndSettle();
    Finder inDialog(String text) => find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text(text),
    );
    expect(inDialog('Anyone in Climbing club can join'), findsOneWidget);
    expect(inDialog('Private'), findsOneWidget);
    expect(inDialog('Members see it and can ask to join'), findsOneWidget);
    expect(inDialog('Invite only'), findsOneWidget);
    expect(inDialog('Hidden from the community'), findsOneWidget);
    expect(inDialog('Public'), findsNothing);

    await tester.enterText(find.byType(TextField), 'Gear swap');
    client.rooms.add(created);
    await tester.tap(find.text('Create'));
    await tester.pump();

    expect(
      requests.map((r) => r.url.path),
      contains('/_matrix/client/v3/createRoom'),
    );
    expect(opened?.id, created.id);
  });

  testWidgets('a room made to ask for joining is created that way', (
    tester,
  ) async {
    await makeAdmin();
    await pump(tester);
    more.complete(const []);
    client.rooms.add(buildTestRoom(client, id: '!new:example.org'));

    await tester.tap(find.text('New room'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Coaches');
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Private'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create'));
    await tester.pump();

    final create = requests.firstWhere(
      (r) => r.url.path.endsWith('/createRoom'),
    );
    final initial = (jsonDecode(create.body) as Map)['initial_state'] as List;
    expect(
      initial.firstWhere(
        (state) => (state as Map)['type'] == EventTypes.RoomJoinRules,
      )['content'],
      {'join_rule': 'knock'},
    );
  });

  testWidgets('being removed from the community closes its page', (
    tester,
  ) async {
    await pushPage(tester);
    expect(find.byType(CommunityPage), findsOneWidget);

    client.onSync.add(
      SyncUpdate(
        nextBatch: 'unrelated',
        rooms: RoomsUpdate(
          join: {'!elsewhere:example.org': JoinedRoomUpdate()},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(CommunityPage), findsOneWidget);

    await syncRoom(club, membership: Membership.leave);
    await tester.pumpAndSettle();

    expect(find.byType(CommunityPage), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  group('what can go wrong', () {
    testWidgets('a join that fails says so and keeps the room offered', (
      tester,
    ) async {
      await pump(tester);
      more.complete([chunk('!trips:example.org', 'Trips')]);
      await tester.pump();
      offline = true;

      await tester.tap(find.widgetWithText(FilledButton, 'Join'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Could not join the room. Check your connection and try again.',
        ),
        findsOneWidget,
      );
      expect(find.widgetWithText(FilledButton, 'Join'), findsOneWidget);
    });

    testWidgets('a request that cannot be sent says so', (tester) async {
      await pump(tester);
      more.complete([
        chunk('!coaches:example.org', 'Coaches', joinRule: 'knock'),
      ]);
      await tester.pump();
      offline = true;

      await tester.tap(find.widgetWithText(FilledButton, 'Ask'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Could not send the request. Check your connection and try again.',
        ),
        findsOneWidget,
      );
      expect(find.widgetWithText(FilledButton, 'Ask'), findsOneWidget);
    });

    testWidgets('a room made while the community refuses it is still opened '
        'and the gap named', (tester) async {
      await makeAdmin();
      await pump(tester);
      more.complete(const []);
      client.rooms.add(buildTestRoom(client, id: '!new:example.org'));
      refuse = (path) => path.contains('/state/');

      await tester.tap(find.text('New room'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Gear swap');
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();

      expect(
        find.text('Room created, but not added to Climbing club.'),
        findsOneWidget,
      );
      expect(opened?.id, '!new:example.org');
    });

    testWidgets('a room that cannot be made says so', (tester) async {
      await makeAdmin();
      await pump(tester);
      more.complete(const []);
      offline = true;

      await tester.tap(find.text('New room'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Gear swap');
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Could not create the room. Check your connection and try '
          'again.',
        ),
        findsOneWidget,
      );
      expect(opened, isNull);
    });
  });

  group('inviting', () {
    Future<void> invite(WidgetTester tester) async {
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'sam');
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Invite'),
        ),
      );
      await tester.pump();
    }

    testWidgets('sends the invitation to someone on this server', (
      tester,
    ) async {
      await pump(tester);
      more.complete(const []);

      await invite(tester);

      final sent = requests.lastWhere((r) => r.url.path.endsWith('/invite'));
      expect(jsonDecode(sent.body), {'user_id': '@sam:example.org'});
      expect(find.text('Invitation sent'), findsOneWidget);
    });

    testWidgets('an invitation lost to the connection says to check it', (
      tester,
    ) async {
      await pump(tester);
      more.complete(const []);
      offline = true;

      await invite(tester);

      expect(
        find.text('Invitation not sent. Check your connection and try again.'),
        findsOneWidget,
      );
    });
  });

  testWidgets('news in one of its rooms shows at once', (tester) async {
    final gear = await member('!gear:example.org', 'Gear swap');
    await pump(tester);
    more.complete(const []);

    await syncRoom(
      gear,
      timeline: [
        buildTestEvent(
          gear,
          eventId: r'$newer',
          senderId: '@leo:example.org',
          content: {'msgtype': 'm.text', 'body': 'Chalk bags on sale'},
          originServerTs: clock.now(),
        ),
      ],
    );
    await tester.pump();

    expect(find.text('Chalk bags on sale'), findsOneWidget);
  });

  testWidgets('a room you are in opens in the chat by default', (tester) async {
    installRoomOpeningChannels();
    final gear = await member('!gear:example.org', 'Gear swap');
    final container = ProviderContainer(overrides: await overrides());
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: zunoLightTheme,
          home: CommunityPage(
            community: club,
            loadRooms: (_, {from}) async => page(const []),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Gear swap'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(tester.widget<RoomPage>(find.byType(RoomPage)).room, gear);
  });

  testWidgets('a room whose chat is open under the community goes back to '
      'that chat', (tester) async {
    final gear = await member('!gear:example.org', 'Gear swap');
    await pushPage(tester, overChat: gear.id);

    await tester.tap(find.text('Gear swap'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.byType(RoomPage, skipOffstage: false), findsNothing);
    expect(find.byType(CommunityPage, skipOffstage: false), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  group('rooms that ask for joining', () {
    testWidgets('offer Ask, which sends the request and shows Requested', (
      tester,
    ) async {
      await pump(tester);
      more.complete([
        chunk('!coaches:example.org', 'Coaches', joinRule: 'knock'),
      ]);
      await tester.pump();

      expect(
        find.text('Private · 8 members · Start here if you are new'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Ask'));
      await tester.pump();

      expect(
        requests.map((r) => Uri.decodeComponent(r.url.path)),
        contains('/_matrix/client/v3/knock/!coaches:example.org'),
      );
      expect(find.widgetWithText(OutlinedButton, 'Requested'), findsOneWidget);
      expect(opened, isNull);
    });

    testWidgets('Requested offers to withdraw, which leaves', (tester) async {
      await pump(tester);
      more.complete([
        chunk('!coaches:example.org', 'Coaches', joinRule: 'knock'),
      ]);
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Ask'));
      await tester.pump();

      await tester.tap(find.widgetWithText(OutlinedButton, 'Requested'));
      await tester.pumpAndSettle();
      expect(find.text('Withdraw your request?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(requests.where((r) => r.url.path.endsWith('/leave')), isEmpty);
      expect(find.widgetWithText(OutlinedButton, 'Requested'), findsOneWidget);

      await tester.tap(find.widgetWithText(OutlinedButton, 'Requested'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Withdraw'));
      await tester.pump();

      expect(
        requests.map((r) => Uri.decodeComponent(r.url.path)),
        contains('/_matrix/client/v3/rooms/!coaches:example.org/leave'),
      );
      expect(find.widgetWithText(FilledButton, 'Ask'), findsOneWidget);
    });
  });

  group('people and rules', () {
    Future<void> person(String id, String name, {String membership = 'join'}) =>
        syncRoom(
          club,
          state: [
            User(
              UserId(id),
              membership: membership,
              displayName: name,
              room: club,
            ),
          ],
        );

    Future<void> openMembers(WidgetTester tester) async {
      await tester.tap(find.text('24 members'));
      await tester.pumpAndSettle();
    }

    setUp(() async {
      await person(_me, 'Me');
      await person('@maya:example.org', 'Maya');
    });

    testWidgets('admins open Roles & permissions from the menu', (
      tester,
    ) async {
      await makeAdmin();
      await pump(tester);
      more.complete(const []);

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Roles & permissions'));
      await tester.pumpAndSettle();

      expect(find.text('Community defaults'), findsOneWidget);
      expect(find.text('Add rooms'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Climbing club'), findsOneWidget);
    });

    testWidgets('admins open the community settings from the menu', (
      tester,
    ) async {
      await makeAdmin();
      await pump(tester);
      more.complete(const []);

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Community settings'));
      await tester.pumpAndSettle();

      expect(find.text('Community name'), findsOneWidget);
      expect(find.text('Description'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Bouldering on Saturdays'), findsOneWidget);
    });

    testWidgets('banning someone asks first, then bans', (tester) async {
      await makeAdmin();
      await pump(tester);
      more.complete(const []);
      await openMembers(tester);
      await tester.tap(find.text('Maya'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Ban from community'));
      await tester.pumpAndSettle();
      expect(find.text('Ban Maya?'), findsOneWidget);
      await tester.tap(find.text('Ban'));
      await tester.pumpAndSettle();

      expect(requests.map((r) => r.url.path), contains(endsWith('/ban')));
    });

    testWidgets('a role change that fails says so', (tester) async {
      await makeAdmin();
      await pump(tester);
      more.complete(const []);
      await openMembers(tester);
      await tester.tap(find.text('Maya'));
      await tester.pumpAndSettle();
      offline = true;

      await tester.tap(find.text('Change role'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Moderator').last);
      await tester.pumpAndSettle();

      expect(
        find.text('Role not changed. Check your connection and try again.'),
        findsOneWidget,
      );
    });

    testWidgets('a removal that fails says so', (tester) async {
      await makeAdmin();
      await pump(tester);
      more.complete(const []);
      await openMembers(tester);
      await tester.tap(find.text('Maya'));
      await tester.pumpAndSettle();
      offline = true;

      await tester.tap(find.text('Remove from community'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();

      expect(
        find.text('Not removed. Check your connection and try again.'),
        findsOneWidget,
      );
    });

    testWidgets('an admin gives someone a role', (tester) async {
      await makeAdmin();
      await pump(tester);
      more.complete(const []);
      await openMembers(tester);

      await tester.tap(find.text('Maya'));
      await tester.pumpAndSettle();
      expect(find.text('Remove from community'), findsOneWidget);
      expect(find.text('Ban from community'), findsOneWidget);
      await tester.tap(find.text('Change role'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Moderator').last);
      await tester.pumpAndSettle();

      final levels = requests.lastWhere(
        (r) => r.url.path.contains('m.room.power_levels'),
      );
      expect(
        ((jsonDecode(levels.body) as Map)['users'] as Map)['@maya:example.org'],
        50,
      );
    });

    testWidgets('removing someone asks first and says they keep their '
        'rooms', (tester) async {
      await makeAdmin();
      await pump(tester);
      more.complete(const []);
      await openMembers(tester);
      await tester.tap(find.text('Maya'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Remove from community'));
      await tester.pumpAndSettle();
      expect(find.text('Remove Maya?'), findsOneWidget);
      expect(
        find.textContaining('They stay in rooms they already joined.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();

      expect(requests.map((r) => r.url.path), contains(endsWith('/kick')));
    });

    testWidgets('offline, the members already known still show', (
      tester,
    ) async {
      await pump(tester);
      more.complete(const []);
      offline = true;

      await openMembers(tester);

      expect(find.text('Maya'), findsOneWidget);
    });

    testWidgets('the member count opens the members, whom a member cannot '
        'manage', (tester) async {
      await pump(tester);
      more.complete(const []);
      await openMembers(tester);
      expect(find.text('Maya'), findsOneWidget);

      await tester.tap(find.text('Maya'));
      await tester.pumpAndSettle();

      expect(find.text('Change role'), findsNothing);
      expect(find.text('Remove from community'), findsNothing);
    });
  });

  group('long-pressing a room you are in', () {
    Future<void> openRoomMenu(WidgetTester tester) async {
      await member('!gear:example.org', 'Gear swap', notificationCount: 2);
      await pump(tester);
      more.complete(const []);
      await tester.longPress(find.text('Gear swap'));
      await tester.pumpAndSettle();
    }

    testWidgets('offers the same menu as on the home page', (tester) async {
      await openRoomMenu(tester);

      expect(find.text('Mark as read'), findsOneWidget);
      expect(find.text('Mute'), findsOneWidget);
      expect(find.text('Leave room'), findsOneWidget);
    });

    testWidgets('Mute shows the room muted at once, and a refusal shows it '
        'unmuted again', (tester) async {
      final answer = holdPushRules = Completer<void>();
      refuse = (path) => path.contains('/pushrules/');
      Finder mutedBell() => find.descendant(
        of: find.byType(ChatRow),
        matching: find.byIcon(Icons.notifications_off_outlined),
      );
      await openRoomMenu(tester);

      await tester.tap(find.text('Mute'));
      await tester.pumpAndSettle();
      expect(mutedBell(), findsOneWidget);

      answer.complete();
      await tester.pumpAndSettle();

      expect(mutedBell(), findsNothing);
      expect(find.textContaining('Not muted.'), findsOneWidget);
    });
  });

  testWidgets('leaving from the menu asks first, then leaves and closes the '
      'page', (tester) async {
    await pushPage(tester);

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Leave community'));
    await tester.pumpAndSettle();
    expect(find.text('Leave community?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Leave'));
    await tester.pumpAndSettle();

    expect(requests.where((r) => r.url.path.endsWith('/leave')), isNotEmpty);
    expect(find.byType(CommunityPage), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('survives the layout matrix', (tester) async {
    await member(
      '!gear:example.org',
      'Gear swap for shoes, harnesses, ropes and everything else',
    );
    await putState(club, EventTypes.RoomName, {
      'name': 'The Saturday morning bouldering and climbing club of Lisbon',
    });
    await makeAdmin();
    final scope = await overrides(asked: ['!coaches:example.org']);

    await expectSurvivesLayoutMatrix(
      tester,
      () => ProviderScope(
        overrides: scope,
        child: CommunityPage(
          community: club,
          loadRooms: (_, {from}) async => page([
            chunk(
              '!beginners:example.org',
              'Beginners who have never climbed before',
              members: 12345,
            ),
            chunk(
              '!setters:example.org',
              'Route setters and everyone who wants to learn',
              joinRule: 'knock',
            ),
            chunk(
              '!coaches:example.org',
              'Coaches for the youth team on weekday evenings',
              joinRule: 'knock',
            ),
          ]),
          openRoom: (_, _) {},
        ),
      ),
      theme: zunoLightTheme,
      afterEach: (name, l10n) async {
        await tester.pump();
        for (final label in [
          l10n.commonJoin,
          l10n.communitiesAsk,
          l10n.communitiesRequested,
        ]) {
          await tester.scrollUntilVisible(
            find.text(label),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.text(label), findsOneWidget, reason: name);
          expect(tester.takeException(), isNull, reason: name);
        }
      },
    );
  });

  testWidgets('with the Matrix experience on, the community shows its '
      'address under its name', (tester) async {
    await putState(club, EventTypes.RoomCanonicalAlias, {
      'alias': '#climbing:example.org',
    });
    await pump(tester, matrixExperience: true);

    expect(find.text('#climbing:example.org'), findsOneWidget);
  });
}
