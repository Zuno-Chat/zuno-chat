import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';

import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/features/share/presentation/share_picker_page.dart';
import 'package:zuno/features/share/presentation/share_target_list.dart';

import '../../../helpers/fake_matrix.dart';

void main() {
  late Client client;

  setUp(() {
    client = buildTestClient(userId: '@me:example.org');
  });

  List<String> targetIds(List<Room> rooms) => [
    for (final target in shareTargets(rooms, englishLocalizations))
      target.room.id,
  ];

  group('shareTargets', () {
    test('keeps joined rooms in the given order and drops the rest', () async {
      final rooms = [
        await namedRoom(client, '!b:example.org', 'Bob'),
        await namedRoom(
          client,
          '!i:example.org',
          'Invite',
          membership: Membership.invite,
        ),
        await namedRoom(client, '!a:example.org', 'Alice'),
        await namedRoom(
          client,
          '!l:example.org',
          'Left',
          membership: Membership.leave,
        ),
      ];
      expect(targetIds(rooms), ['!b:example.org', '!a:example.org']);
    });

    test('drops communities, which hold no messages', () async {
      final community = buildTestRoom(client, id: '!c:example.org');
      await syncRoom(
        community,
        state: [
          roomState(community, EventTypes.RoomName, {'name': 'Climbing club'}),
          roomState(community, EventTypes.RoomCreate, {'type': 'm.space'}),
        ],
      );
      final rooms = [
        community,
        await namedRoom(client, '!a:example.org', 'Alice'),
      ];

      expect(targetIds(rooms), ['!a:example.org']);
    });

    test('drops rooms the user cannot post in', () async {
      final announcements = buildTestRoom(client, id: '!r:example.org');
      await syncRoom(
        announcements,
        state: [
          roomState(announcements, EventTypes.RoomName, {
            'name': 'Announcements',
          }),
          roomState(announcements, EventTypes.RoomPowerLevels, {
            'events_default': 50,
            'users': {'@admin:example.org': 100},
          }),
        ],
      );
      final rooms = [
        announcements,
        await namedRoom(client, '!a:example.org', 'Alice'),
      ];

      expect(targetIds(rooms), ['!a:example.org']);
    });

    test('drops a direct chat the other person left', () async {
      final left = buildTestRoom(client, id: '!d:example.org');
      client.accountData['m.direct'] = BasicEvent(
        type: 'm.direct',
        content: {
          '@bob:example.org': ['!d:example.org'],
        },
      );
      await syncRoom(
        left,
        state: [
          roomState(left, EventTypes.RoomName, {'name': 'Bob'}),
          User(
            const UserId('@bob:example.org'),
            membership: 'leave',
            room: left,
          ),
        ],
        summary: RoomSummary.fromJson({
          'm.joined_member_count': 1,
          'm.invited_member_count': 0,
        }),
      );
      final rooms = [left, await namedRoom(client, '!a:example.org', 'Alice')];

      expect(targetIds(rooms), ['!a:example.org']);
    });

    test('a chat in a community carries that community', () async {
      final crew = buildTestRoom(client, id: '!crew:example.org');
      final club = buildTestRoom(client, id: '!club:example.org');
      await syncRoom(
        crew,
        state: [
          roomState(crew, EventTypes.RoomName, {'name': 'Belay crew'}),
          roomState(crew, EventTypes.SpaceParent, {
            'via': ['example.org'],
          }, stateKey: club.id),
        ],
      );
      await syncRoom(
        club,
        state: [
          roomState(club, EventTypes.RoomName, {'name': 'Climbing club'}),
          roomState(club, EventTypes.RoomCreate, {'type': 'm.space'}),
          roomState(club, EventTypes.SpaceChild, {
            'via': ['example.org'],
          }, stateKey: crew.id),
        ],
      );
      final other = await namedRoom(client, '!other:example.org', 'Book club');

      final targets = shareTargets([crew, other, club], englishLocalizations);

      expect(targets.map((t) => t.community?.name), ['Climbing club', null]);
    });

    test('a chat its community lists carries it, even when the chat does '
        'not name it back', () async {
      final crew = await namedRoom(client, '!crew:example.org', 'Belay crew');
      final club = buildTestRoom(client, id: '!club:example.org');
      await syncRoom(
        club,
        state: [
          roomState(club, EventTypes.RoomName, {'name': 'Climbing club'}),
          roomState(club, EventTypes.RoomCreate, {'type': 'm.space'}),
          roomState(club, EventTypes.SpaceChild, {
            'via': ['example.org'],
          }, stateKey: crew.id),
        ],
      );

      final targets = shareTargets([crew, club], englishLocalizations);

      expect(targets.single.community?.name, 'Climbing club');
    });
  });

  group('matchingShareTargets', () {
    List<String> matching(List<Room> rooms, String query) => [
      for (final target in matchingShareTargets(
        shareTargets(rooms, englishLocalizations),
        query,
      ))
        target.room.id,
    ];

    test('matches the display name case-insensitively', () async {
      final rooms = [
        await namedRoom(client, '!a:example.org', 'Alice'),
        await namedRoom(client, '!b:example.org', 'Bob'),
      ];
      expect(matching(rooms, ' aLi '), ['!a:example.org']);
      expect(matching(rooms, 'zzz'), isEmpty);
    });

    test('an empty search keeps every target', () async {
      final rooms = [
        await namedRoom(client, '!a:example.org', 'Alice'),
        await namedRoom(client, '!b:example.org', 'Bob'),
      ];
      expect(matching(rooms, '  '), ['!a:example.org', '!b:example.org']);
    });

    test('matches the name shown, such as whom a new chat waits on', () async {
      final waiting = buildTestRoom(client, id: '!w:example.org');
      await syncRoom(
        waiting,
        state: [
          User(
            const UserId('@me:example.org'),
            membership: 'join',
            room: waiting,
          ),
          roomState(waiting, EventTypes.RoomMember, {
            'membership': 'invite',
            'displayname': 'Zed Smith',
          }, stateKey: '@zed:example.org'),
        ],
      );
      final target = shareTargets([waiting], englishLocalizations).single;

      expect(target.title, '@zed');
      expect(matching([waiting], '@zed'), ['!w:example.org']);
      expect(matching([waiting], 'smith'), isEmpty);
    });
  });

  Future<void> pumpPicker(
    WidgetTester tester, {
    void Function(Room room)? onPick,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: SharePickerPage(client: client, onPick: onPick ?? (_) {}),
      ),
    );
    await tester.pump();
  }

  testWidgets('tapping a chat picks it', (tester) async {
    client.rooms = [
      await namedRoom(client, '!a:example.org', 'Alice'),
      await namedRoom(client, '!b:example.org', 'Bob'),
    ];
    Room? picked;
    await pumpPicker(tester, onPick: (room) => picked = room);

    await tester.tap(find.text('Bob'));

    expect(picked?.id, '!b:example.org');
  });

  testWidgets('searching narrows the list', (tester) async {
    client.rooms = [
      await namedRoom(client, '!a:example.org', 'Alice'),
      await namedRoom(client, '!b:example.org', 'Bob'),
    ];
    await pumpPicker(tester);

    await tester.enterText(find.byType(TextField), 'bo');
    await tester.pump();

    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('Alice'), findsNothing);
  });

  testWidgets('no matches shows a calm empty line', (tester) async {
    client.rooms = [await namedRoom(client, '!a:example.org', 'Alice')];
    await pumpPicker(tester);

    await tester.enterText(find.byType(TextField), 'nobody');
    await tester.pump();

    expect(find.text('No chats found'), findsOneWidget);
  });
}
