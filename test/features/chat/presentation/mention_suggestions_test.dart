import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';

import 'package:zuno/features/chat/presentation/mention_suggestions.dart';

import '../../../helpers/fake_matrix.dart';

void main() {
  late Room room;
  late TextEditingController controller;
  var loads = 0;
  var fetched = <User>[];

  User member(String id, [String? name]) =>
      User(UserId(id), membership: 'join', displayName: name, room: room);

  Future<void> join(String id, [String? name]) =>
      syncRoom(room, state: [member(id, name)]);

  Future<void> completeSummary() {
    final members = room.getParticipants();
    return syncRoom(
      room,
      summary: RoomSummary.fromJson({
        'm.joined_member_count': members
            .where((u) => u.membership == Membership.join)
            .length,
        'm.invited_member_count': members
            .where((u) => u.membership == Membership.invite)
            .length,
      }),
    );
  }

  setUp(() async {
    final client = buildTestClient(userId: '@me:example.org');
    room = buildTestRoom(client);
    controller = TextEditingController();
    addTearDown(controller.dispose);
    loads = 0;
    fetched = [];
    await syncRoom(
      room,
      state: [
        member('@me:example.org', 'Me'),
        member('@alice:example.org', 'Alice'),
        member('@bob:example.org', 'Bob'),
        User(
          const UserId('@new:example.org'),
          membership: 'invite',
          displayName: 'New',
          room: room,
        ),
      ],
    );
    await completeSummary();
  });

  Future<void> pump(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            MentionSuggestions(
              room: room,
              controller: controller,
              loadMembers: () async {
                loads++;
                return fetched;
              },
            ),
            TextField(controller: controller),
          ],
        ),
      ),
    ),
  );

  void type(String text) => controller.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  );

  testWidgets('stays hidden until two characters follow the @', (tester) async {
    await pump(tester);
    type('@');
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsNothing);

    type('@a');
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsNothing);

    type('@al');
    await tester.pumpAndSettle();
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Bob'), findsNothing);
    expect(find.text('Me'), findsNothing);
    expect(loads, 0);
  });

  testWidgets('narrows as you type and inserts the mention on tap', (
    tester,
  ) async {
    await pump(tester);
    type('hey @bo');
    await tester.pumpAndSettle();

    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('Alice'), findsNothing);

    await tester.tap(find.text('Bob'));
    await tester.pumpAndSettle();

    expect(controller.text, 'hey @Bob ');
    expect(controller.selection.baseOffset, 9);
    expect(find.text('Bob'), findsNothing);
  });

  testWidgets(
    'fetches everyone once when the room is incomplete and a name is typed',
    (tester) async {
      await syncRoom(
        room,
        summary: RoomSummary.fromJson({'m.joined_member_count': 10}),
      );
      fetched = [
        User(
          const UserId('@zed:example.org'),
          membership: 'join',
          displayName: 'Zed',
          room: room,
        ),
      ];
      await pump(tester);

      type('@');
      await tester.pumpAndSettle();
      expect(loads, 0);

      type('@ze');
      await tester.pumpAndSettle();
      expect(loads, 1);
      expect(find.text('Zed'), findsOneWidget);

      type('@zed');
      await tester.pumpAndSettle();
      expect(loads, 1);
    },
  );

  testWidgets('never fetches when everyone is already known', (tester) async {
    await pump(tester);
    type('@zed');
    await tester.pumpAndSettle();

    expect(loads, 0);
    expect(find.byType(ListTile), findsNothing);
  });

  testWidgets('shows at most 30 rows', (tester) async {
    await syncRoom(
      room,
      state: [
        for (var i = 0; i < 40; i++) member('@u$i:example.org', 'User $i'),
      ],
    );
    await completeSummary();
    await pump(tester);
    type('@us');
    await tester.pumpAndSettle();

    final list = tester.widget<ListView>(find.byType(ListView));
    final delegate = list.childrenDelegate as SliverChildBuilderDelegate;
    expect(delegate.childCount, 30);
  });

  testWidgets('someone who joins while you type is offered', (tester) async {
    await pump(tester);
    type('@ca');
    await tester.pump();
    expect(find.byType(ListTile), findsNothing);

    await join('@carol:example.org', 'Carol');
    await completeSummary();
    await tester.pump();
    await tester.pump();

    expect(find.text('Carol'), findsOneWidget);
  });

  testWidgets('someone who leaves is no longer offered', (tester) async {
    await pump(tester);
    type('@al');
    await tester.pump();
    expect(find.text('Alice'), findsOneWidget);

    await syncRoom(
      room,
      state: [
        User(
          const UserId('@alice:example.org'),
          membership: 'leave',
          room: room,
        ),
      ],
    );
    type('@ali');
    await tester.pump();
    await tester.pump();

    expect(find.text('Alice'), findsNothing);
  });
}
