import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/matrix/client/matrix_client_provider.dart';
import 'package:zuno/core/settings/app_preferences_provider.dart';
import 'package:zuno/core/settings/matrix_experience.dart';
import 'package:zuno/features/blocking/presentation/block_person.dart';
import 'package:zuno/features/communities/presentation/community_page.dart';
import 'package:zuno/features/rooms/presentation/room_invite_page.dart';

import '../../../helpers/fake_http.dart';
import '../../../helpers/fake_local_notifications.dart';
import '../../../helpers/fake_matrix.dart';
import '../../../helpers/route_launcher.dart';

void main() {
  late List<http.Request> requests;
  late bool refuseReports;
  late bool refuseJoins;
  late bool offline;
  late Client client;
  late Room room;

  setUp(() {
    installFakeLocalNotifications();
    requests = [];
    refuseReports = false;
    refuseJoins = false;
    offline = false;
    client = buildTestClient(
      userId: '@me:example.org',
      database: TimelineCapableFakeDatabaseApi(),
      httpClient: FakeHttpClient((request) async {
        requests.add(request);
        if (offline) {
          throw http.ClientException('Failed host lookup', request.url);
        }
        if (refuseJoins && request.url.path.endsWith('/join')) {
          return http.Response(
            jsonEncode({
              'errcode': 'M_FORBIDDEN',
              'error': 'You are not invited to this room.',
            }),
            403,
          );
        }
        if (refuseReports && request.url.path.endsWith('/report')) {
          return http.Response(
            jsonEncode({'errcode': 'M_LIMIT_EXCEEDED', 'error': 'Slow down'}),
            429,
          );
        }
        if (request.url.path.endsWith('/join')) {
          return http.Response(jsonEncode({'room_id': room.id}), 200);
        }
        return http.Response('{}', 200);
      }),
    )..homeserver = Uri.parse('https://example.org');
    client.bearerToken = 'token';
    room = buildTestRoom(client, membership: Membership.invite);
    client.rooms.add(room);
  });

  Future<void> setMember(
    String userId,
    String membership, {
    required String sender,
    bool isDirect = false,
  }) async {
    await syncRoom(
      room,
      state: [
        buildTestEvent(
          room,
          eventId: '\$member-$userId',
          senderId: sender,
          type: EventTypes.RoomMember,
          stateKey: userId,
          content: {
            'membership': membership,
            'displayname': userId,
            if (isDirect) 'is_direct': true,
          },
        ),
      ],
    );
  }

  Future<void> inviteFromBob({bool isDirect = false}) async {
    await setMember('@bob:example.org', 'join', sender: '@bob:example.org');
    await setMember(
      '@me:example.org',
      'invite',
      sender: '@bob:example.org',
      isDirect: isDirect,
    );
  }

  Future<void> openInvite(
    WidgetTester tester, {
    BlockPerson? blockPerson,
    bool overChat = false,
    bool matrixExperience = false,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          matrixClientProvider.overrideWithValue(client),
          sharedPreferencesProvider.overrideWithValue(prefs),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              MatrixExperience(on: matrixExperience, child: child!),
          home: Scaffold(
            body: routeLauncher(
              (_) => overChat
                  ? Scaffold(
                      body: routeLauncher(
                        (_) => RoomInvitePage(
                          room: room,
                          blockPerson: blockPerson,
                        ),
                        label: 'open invitation',
                      ),
                    )
                  : RoomInvitePage(room: room, blockPerson: blockPerson),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    if (overChat) {
      await tester.tap(find.text('open invitation'));
      await tester.pumpAndSettle();
    }
  }

  Iterable<String> requestedPaths() => requests.map((r) => r.url.path);

  final sheetSendButton = find.widgetWithText(
    FilledButton,
    'Report and decline',
  );

  testWidgets('a community invitation says so, and joining opens the '
      'community once the join has synced', (tester) async {
    await syncRoom(
      room,
      state: [
        buildTestEvent(
          room,
          eventId: r'$create',
          senderId: '@bob:example.org',
          type: EventTypes.RoomCreate,
          stateKey: '',
          content: {'type': 'm.space'},
        ),
        buildTestEvent(
          room,
          eventId: r'$name',
          senderId: '@bob:example.org',
          type: EventTypes.RoomName,
          stateKey: '',
          content: {'name': 'Climbing club'},
        ),
      ],
    );
    await inviteFromBob();
    await openInvite(tester);

    expect(find.text('Climbing club'), findsOneWidget);
    expect(
      find.textContaining('invited you to this community.'),
      findsOneWidget,
    );

    Future<void> settleJoin() async {
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    await tester.tap(find.widgetWithText(FilledButton, 'Join'));
    await settleJoin();

    expect(requestedPaths().any((p) => p.endsWith('/join')), isTrue);
    expect(find.byType(CommunityPage), findsNothing);
    expect(find.byType(RoomInvitePage), findsOneWidget);

    await syncRoom(room, membership: Membership.join);
    await tester.pump();
    client.onSyncStatus.add(SyncStatusUpdate(SyncStatus.finished));
    await settleJoin();

    expect(find.byType(CommunityPage), findsOneWidget);
  });

  testWidgets('reports the inviter, then declines', (tester) async {
    await inviteFromBob();
    await openInvite(tester);

    await tester.tap(find.widgetWithText(TextButton, 'Report and decline'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Spam'));
    await tester.pump();
    await tester.tap(sheetSendButton);
    await tester.pumpAndSettle();

    final report = requests.firstWhere((r) => r.url.path.endsWith('/report'));
    expect(
      report.url.path,
      '/_matrix/client/v3/users/${Uri.encodeComponent('@bob:example.org')}'
      '/report',
    );
    expect(jsonDecode(report.body), {'reason': 'spam (room ${room.id})'});
    expect(requestedPaths().where((p) => p.endsWith('/leave')), hasLength(1));
    expect(find.byType(RoomInvitePage), findsNothing);
  });

  testWidgets('declining a chat invitation forgets it', (tester) async {
    await inviteFromBob(isDirect: true);
    await openInvite(tester);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Decline'));
    await tester.pumpAndSettle();

    expect(
      requestedPaths()
          .map((path) => path.split('/').last)
          .where((last) => last == 'leave' || last == 'forget'),
      ['leave', 'forget'],
    );
    expect(find.byType(RoomInvitePage), findsNothing);
  });

  testWidgets('declining a room invitation leaves it without forgetting', (
    tester,
  ) async {
    await inviteFromBob();
    await openInvite(tester);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Decline'));
    await tester.pumpAndSettle();

    expect(requestedPaths().where((p) => p.endsWith('/leave')), hasLength(1));
    expect(requestedPaths().where((p) => p.endsWith('/forget')), isEmpty);
  });

  testWidgets('reporting a chat invitation forgets it once declined', (
    tester,
  ) async {
    await inviteFromBob(isDirect: true);
    await openInvite(tester);

    await tester.tap(find.widgetWithText(TextButton, 'Report and decline'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Spam'));
    await tester.pump();
    await tester.tap(sheetSendButton);
    await tester.pumpAndSettle();

    expect(requestedPaths().where((p) => p.endsWith('/leave')), hasLength(1));
    expect(requestedPaths().where((p) => p.endsWith('/forget')), hasLength(1));
  });

  testWidgets('a refused report leaves the invitation alone', (tester) async {
    await inviteFromBob();
    refuseReports = true;
    await openInvite(tester);

    await tester.tap(find.widgetWithText(TextButton, 'Report and decline'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Spam'));
    await tester.pump();
    await tester.tap(sheetSendButton);
    await tester.pumpAndSettle();

    expect(find.text('The report was not sent. Try again.'), findsOneWidget);
    expect(requestedPaths().where((p) => p.endsWith('/leave')), isEmpty);
    expect(find.byType(RoomInvitePage), findsOneWidget);
  });

  testWidgets('closing the sheet neither reports nor declines', (tester) async {
    await inviteFromBob();
    await openInvite(tester);

    await tester.tap(find.widgetWithText(TextButton, 'Report and decline'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(requestedPaths().where((p) => p.endsWith('/report')), isEmpty);
    expect(requestedPaths().where((p) => p.endsWith('/leave')), isEmpty);
    expect(find.byType(RoomInvitePage), findsOneWidget);
  });

  testWidgets('an invitation from nobody known cannot be reported', (
    tester,
  ) async {
    await openInvite(tester);

    expect(find.text('Decline'), findsOneWidget);
    expect(find.text('Report and decline'), findsNothing);
    expect(find.text('Block and decline'), findsNothing);
  });

  testWidgets('blocks the inviter, which declines, and leaves the page', (
    tester,
  ) async {
    await inviteFromBob();
    final blocked = <String>[];
    await openInvite(tester, blockPerson: (id) async => blocked.add(id));

    await tester.tap(find.widgetWithText(TextButton, 'Block and decline'));
    await tester.pumpAndSettle();
    expect(find.text('Block @bob:example.org?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Block'));
    await tester.pumpAndSettle();

    expect(blocked, ['@bob:example.org']);
    expect(find.byType(RoomInvitePage), findsNothing);
  });

  testWidgets('blocking from an invitation opened over a chat returns to the '
      'chat list, since the block makes that chat stale', (tester) async {
    await inviteFromBob();
    await openInvite(tester, blockPerson: (_) async {}, overChat: true);

    await tester.tap(find.widgetWithText(TextButton, 'Block and decline'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Block'));
    await tester.pumpAndSettle();

    expect(find.byType(RoomInvitePage), findsNothing);
    expect(find.text('open invitation'), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('backing out of the block keeps the invitation open', (
    tester,
  ) async {
    await inviteFromBob();
    final blocked = <String>[];
    await openInvite(tester, blockPerson: (id) async => blocked.add(id));

    await tester.tap(find.widgetWithText(TextButton, 'Block and decline'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(blocked, isEmpty);
    expect(requestedPaths().where((p) => p.endsWith('/leave')), isEmpty);
    expect(find.byType(RoomInvitePage), findsOneWidget);
  });

  testWidgets('a refused join says so, without the server error', (
    tester,
  ) async {
    await inviteFromBob();
    refuseJoins = true;
    await openInvite(tester);

    await tester.tap(find.widgetWithText(FilledButton, 'Join'));
    await tester.pumpAndSettle();

    expect(find.text('Could not join. Try again.'), findsOneWidget);
    expect(find.textContaining('M_FORBIDDEN'), findsNothing);
    expect(find.textContaining('Exception'), findsNothing);
    expect(find.byType(RoomInvitePage), findsOneWidget);
  });

  testWidgets('declining while offline says to check the connection', (
    tester,
  ) async {
    await inviteFromBob();
    await openInvite(tester);
    offline = true;

    await tester.tap(find.widgetWithText(OutlinedButton, 'Decline'));
    await tester.pumpAndSettle();

    expect(
      find.text('Could not decline. Check your connection and try again.'),
      findsOneWidget,
    );
    expect(find.textContaining('Exception'), findsNothing);
    expect(find.byType(RoomInvitePage), findsOneWidget);
  });

  testWidgets('with the Matrix experience on, a room invitation shows the '
      'room address under its name', (tester) async {
    await syncRoom(
      room,
      state: [
        roomState(room, EventTypes.RoomName, {'name': 'Chess'}),
        roomState(room, EventTypes.RoomCanonicalAlias, {
          'alias': '#chess:example.org',
        }),
      ],
    );
    await inviteFromBob();
    await openInvite(tester, matrixExperience: true);

    expect(find.text('#chess:example.org'), findsOneWidget);
  });
}
