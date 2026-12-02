import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';

import 'package:zuno/core/platform/platform_capabilities.dart';
import 'package:zuno/features/chat/presentation/message_tile.dart';
import 'package:zuno/features/chat/presentation/room_page.dart';

import '../../../helpers/fake_matrix.dart';
import '../../../helpers/platform_capabilities.dart';
import '../../../helpers/route_launcher.dart';
import 'room_page_harness.dart';

void main() {
  late RoomPageHarness harness;
  late SendingFakeDatabaseApi db;
  late List<MethodCall> shortcutCalls;
  late Object? shortcutAnswer;
  late bool refuse;

  setUp(() {
    shortcutCalls = [];
    shortcutAnswer = true;
    refuse = false;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const shortcuts = MethodChannel('zuno/shortcuts');
    messenger.setMockMethodCallHandler(shortcuts, (call) async {
      shortcutCalls.add(call);
      final answer = shortcutAnswer;
      if (answer is Exception) throw answer;
      return answer;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(shortcuts, null));
  });

  Future<RoomPageHarness> makeHarness({
    PlatformCapabilities? capabilities,
    Membership membership = Membership.join,
  }) async {
    db = SendingFakeDatabaseApi();
    final harness = await RoomPageHarness.create(
      db: db,
      capabilities: capabilities,
      membership: membership,
    );
    harness.respond = (request) {
      final path = request.url.path;
      if (refuse && (path.endsWith('/invite') || path.endsWith('/leave'))) {
        return http.Response(
          jsonEncode({'errcode': 'M_FORBIDDEN', 'error': 'no'}),
          403,
        );
      }
      if (path.contains('/thumbnail/')) {
        return http.Response.bytes([1, 2, 3], 200);
      }
      if (path.endsWith('/messages')) {
        return refuse
            ? http.Response('{"errcode":"M_UNKNOWN"}', 502)
            : http.Response('{"start":"t_now","chunk":[]}', 200);
      }
      return null;
    };
    harness.db.events = [harness.message(r'$m1')];
    return harness;
  }

  Future<void> openRoom(WidgetTester tester) async {
    harness = await makeHarness();
    await harness.pumpRoomPage(tester);
  }

  Future<void> openPushedRoom(WidgetTester tester) async {
    harness = await makeHarness();
    await tester.pumpWidget(
      await harness.app(
        home: routeLauncher((_) => RoomPage(room: harness.room)),
      ),
    );
    await tester.tap(find.text('open'));
    await harness.settle(tester);
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> pick(WidgetTester tester, String item) async {
    await openMenu(tester);
    await tester.tap(find.text(item));
    await harness.settle(tester);
  }

  Iterable<http.Request> requestsEndingWith(String end) =>
      harness.httpRequests.where((r) => r.url.path.endsWith(end));

  group('Add members', () {
    Future<void> invite(WidgetTester tester, String username) async {
      await pick(tester, 'Add members');
      expect(find.text('Add members'), findsOneWidget);
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        username,
      );
      await tester.tap(find.widgetWithText(TextButton, 'Invite'));
      await harness.settle(tester);
    }

    testWidgets('invites a username on this server', (tester) async {
      await openRoom(tester);

      await invite(tester, 'carol');

      final request = requestsEndingWith('/invite').single;
      expect(jsonDecode(request.body), {'user_id': '@carol:example.org'});
      expect(find.text('Invitation sent'), findsOneWidget);
      expect(
        harness.room
            .getState(EventTypes.RoomMember, '@carol:example.org')
            ?.content['membership'],
        'invite',
      );
    });

    testWidgets('a refused invitation says so', (tester) async {
      refuse = true;
      await openRoom(tester);

      await invite(tester, 'carol');

      expect(find.text('Invitation not sent. Try again.'), findsOneWidget);
    });

    testWidgets('a username with no account says so', (tester) async {
      await openRoom(tester);
      final respond = harness.respond;
      harness.respond = (request) => request.url.path.endsWith('/invite')
          ? http.Response(
              jsonEncode({'errcode': 'M_NOT_FOUND', 'error': 'Unknown user'}),
              404,
            )
          : respond?.call(request);

      await invite(tester, 'nobody');

      expect(
        find.text('No account has this username. Check it and try again.'),
        findsOneWidget,
      );
    });

    testWidgets('Cancel invites nobody', (tester) async {
      await openRoom(tester);

      await pick(tester, 'Add members');
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await harness.settle(tester);

      expect(requestsEndingWith('/invite'), isEmpty);
    });

    testWidgets('a direct chat has no Add members', (tester) async {
      harness = await makeHarness();
      harness.client.accountData['m.direct'] = BasicEvent(
        type: 'm.direct',
        content: {
          '@bob:example.org': [harness.room.id],
        },
      );
      await harness.pumpRoomPage(tester);

      await openMenu(tester);

      expect(find.text('Add members'), findsNothing);
      expect(find.text('Chat info'), findsOneWidget);
      expect(find.text('Delete chat'), findsOneWidget);
    });
  });

  group('Add to home screen', () {
    testWidgets('asks the launcher to pin the room', (tester) async {
      await openRoom(tester);

      await pick(tester, 'Add to home screen');

      final pin = shortcutCalls.single;
      expect(pin.method, 'pinShortcut');
      final args = pin.arguments as Map;
      expect(args['roomId'], harness.room.id);
      expect(args['iconBytes'], isNull);
      expect(
        find.text('Confirm on your home screen to finish adding it'),
        findsOneWidget,
      );
    });

    testWidgets('carries the room picture as the icon', (tester) async {
      harness = await makeHarness();
      await syncRoom(
        harness.room,
        state: [
          buildTestEvent(
            harness.room,
            eventId: r'$avatar',
            senderId: '@bob:example.org',
            type: EventTypes.RoomAvatar,
            stateKey: '',
            content: {'url': 'mxc://example.org/pic'},
          ),
        ],
      );
      await harness.pumpRoomPage(tester);

      await pick(tester, 'Add to home screen');

      expect((shortcutCalls.single.arguments as Map)['iconBytes'], [1, 2, 3]);
    });

    testWidgets('a launcher without shortcuts says so', (tester) async {
      shortcutAnswer = false;
      await openRoom(tester);

      await pick(tester, 'Add to home screen');

      expect(
        find.text('This launcher does not support home screen shortcuts'),
        findsOneWidget,
      );
    });

    testWidgets('a failure says so', (tester) async {
      shortcutAnswer = PlatformException(code: 'boom');
      await openRoom(tester);

      await pick(tester, 'Add to home screen');

      expect(find.text('Shortcut not added. Try again.'), findsOneWidget);
    });

    testWidgets('iOS does not offer it', (tester) async {
      harness = await makeHarness(capabilities: iosCapabilities);
      await harness.pumpRoomPage(tester);

      await openMenu(tester);

      expect(find.text('Add to home screen'), findsNothing);
      expect(find.text('Reload messages'), findsOneWidget);
    });
  });

  group('Reload messages', () {
    testWidgets('asks first, then reloads from the server', (tester) async {
      await openRoom(tester);

      await pick(tester, 'Reload messages');
      expect(find.text('Reload messages?'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Reload'));
      await harness.settle(tester);

      expect(requestsEndingWith('/messages'), isNotEmpty);
      expect(db.deletedTimelines, [harness.room.id]);
      expect(find.text('Messages not reloaded. Try again.'), findsNothing);
      expect(find.byType(MessageTile), findsOneWidget);
    });

    testWidgets('Cancel keeps what is there', (tester) async {
      await openRoom(tester);

      await pick(tester, 'Reload messages');
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await harness.settle(tester);

      expect(db.deletedTimelines, isEmpty);
      expect(find.byType(MessageTile), findsOneWidget);
    });

    testWidgets('a room you are no longer in does not offer it', (
      tester,
    ) async {
      harness = await makeHarness(membership: Membership.leave);
      await harness.pumpRoomPage(tester);

      await openMenu(tester);

      expect(find.text('Reload messages'), findsNothing);
    });

    testWidgets('a failure says so and keeps the messages', (tester) async {
      refuse = true;
      await openRoom(tester);

      await pick(tester, 'Reload messages');
      await tester.tap(find.widgetWithText(TextButton, 'Reload'));
      await harness.settle(tester);

      expect(tester.takeException(), isNull);
      expect(find.text('Messages not reloaded. Try again.'), findsOneWidget);
      expect(db.deletedTimelines, isEmpty);
      expect(find.byType(MessageTile), findsOneWidget);
    });
  });

  group('Leave room', () {
    testWidgets('asks first, leaves, and closes the room', (tester) async {
      await openPushedRoom(tester);

      await pick(tester, 'Leave room');
      expect(find.text('Leave room?'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Leave'));
      await harness.settle(tester);
      await harness.settle(tester);

      expect(requestsEndingWith('/leave'), hasLength(1));
      expect(find.byType(RoomPage), findsNothing);
    });

    testWidgets('Cancel stays in the room', (tester) async {
      await openPushedRoom(tester);

      await pick(tester, 'Leave room');
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await harness.settle(tester);

      expect(requestsEndingWith('/leave'), isEmpty);
      expect(find.byType(RoomPage), findsOneWidget);
    });

    testWidgets('a refusal stays in the room', (tester) async {
      refuse = true;
      await openPushedRoom(tester);

      await pick(tester, 'Leave room');
      await tester.tap(find.widgetWithText(TextButton, 'Leave'));
      await harness.settle(tester);

      expect(find.byType(RoomPage), findsOneWidget);
    });
  });
}
