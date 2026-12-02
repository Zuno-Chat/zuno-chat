import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';

import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/features/room_info/presentation/room_access_label.dart';

import '../../../helpers/fake_matrix.dart';

void main() {
  late Client client;
  late Room room;

  Future<void> put(
    Room target,
    String type,
    Map<String, Object?> content, {
    String key = '',
  }) => syncRoom(
    target,
    state: [
      roomState(
        target,
        type,
        content,
        stateKey: key,
        senderId: '@admin:example.org',
      ),
    ],
  );

  setUp(() {
    client = buildTestClient(userId: '@me:example.org');
    room = buildTestRoom(client, id: '!gear:example.org');
    client.rooms.add(room);
  });

  Future<void> pump(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: RoomAccessLabel.of(room, englishLocalizations)),
    ),
  );

  Future<Room> community(String id, String name) async {
    final space = buildTestRoom(client, id: id);
    await syncRoom(
      space,
      state: [
        roomState(space, EventTypes.RoomCreate, {'type': 'm.space'}),
        roomState(space, EventTypes.RoomName, {'name': name}),
        roomState(space, EventTypes.SpaceChild, {
          'via': ['example.org'],
        }, stateKey: room.id),
      ],
    );
    await put(room, EventTypes.SpaceParent, {
      'via': ['example.org'],
    }, key: id);
    return space;
  }

  Future<void> openTo(List<String> communities) =>
      put(room, EventTypes.RoomJoinRules, {
        'join_rule': 'restricted',
        'allow': [
          for (final id in communities)
            {'type': 'm.room_membership', 'room_id': id},
        ],
      });

  testWidgets('a room open to its community names the community', (
    tester,
  ) async {
    final club = await community('!club:example.org', 'Climbing club');
    await openTo([club.id]);

    await pump(tester);

    expect(find.text('Climbing club'), findsOneWidget);
    expect(find.byIcon(Icons.workspaces_outlined), findsOneWidget);
  });

  testWidgets('names the community whose members can join, not another that '
      'holds the room', (tester) async {
    await community('!hall:example.org', 'Town hall');
    final club = await community('!club:example.org', 'Climbing club');
    await openTo([club.id]);

    await pump(tester);

    expect(find.text('Climbing club'), findsOneWidget);
    expect(find.text('Town hall'), findsNothing);
  });

  testWidgets('a community you are not in is not named', (tester) async {
    await openTo(['!elsewhere:example.org']);

    await pump(tester);

    expect(find.text('Community'), findsOneWidget);
  });

  testWidgets('without a known community it just says Community', (
    tester,
  ) async {
    await setJoinRule(room, JoinRules.restricted);

    await pump(tester);

    expect(find.text('Community'), findsOneWidget);
  });

  testWidgets('a community room people ask to join reads as private, with a '
      'hand', (tester) async {
    await community('!club:example.org', 'Climbing club');
    await setJoinRule(room, JoinRules.knock);

    await pump(tester);

    expect(find.text('Private'), findsOneWidget);
    expect(find.byIcon(Icons.front_hand_outlined), findsOneWidget);
  });

  testWidgets('a room people ask to join outside any community says Ask to '
      'join', (tester) async {
    await setJoinRule(room, JoinRules.knock);

    await pump(tester);

    expect(find.text('Ask to join'), findsOneWidget);
    expect(find.text('Private'), findsNothing);
    expect(find.byIcon(Icons.front_hand_outlined), findsOneWidget);
  });

  testWidgets('an invite-only room inside a community says Invite only', (
    tester,
  ) async {
    await community('!club:example.org', 'Climbing club');
    await setJoinRule(room, JoinRules.invite);

    await pump(tester);

    expect(find.text('Invite only'), findsOneWidget);
    expect(find.text('Private'), findsNothing);
    expect(find.byIcon(Icons.public_off), findsOneWidget);
  });

  testWidgets('an invite-only room naming a community that does not list it '
      'is just private', (tester) async {
    await put(room, EventTypes.SpaceParent, {
      'via': ['example.org'],
    }, key: '!club:example.org');
    await setJoinRule(room, JoinRules.invite);

    await pump(tester);

    expect(find.text('Private'), findsOneWidget);
    expect(find.text('Invite only'), findsNothing);
  });

  testWidgets('public and private keep their globes', (tester) async {
    await setJoinRule(room, JoinRules.public);
    await pump(tester);
    expect(find.byIcon(Icons.public), findsOneWidget);

    await setJoinRule(room, JoinRules.invite);
    await pump(tester);
    expect(find.byIcon(Icons.public_off), findsOneWidget);
    expect(find.text('Private'), findsOneWidget);
  });
}
