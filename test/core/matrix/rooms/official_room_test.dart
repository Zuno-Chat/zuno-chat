import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';

import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/matrix/rooms/official_room.dart';

import '../../../helpers/fake_matrix.dart';

Future<Room> _room({required String creator, bool tagged = true}) async {
  final client = buildTestClient(userId: '@alice:zuno.chat');
  final room = Room(
    id: RoomId('!room:zuno.chat'),
    client: client,
    roomAccountData: tagged
        ? {
            'm.tag': BasicEvent(
              type: 'm.tag',
              content: {
                'tags': {'m.server_notice': <String, Object?>{}},
              },
            ),
          }
        : {},
  );
  await syncRoom(
    room,
    state: [
      roomState(room, EventTypes.RoomCreate, {
        'creator': creator,
      }, senderId: creator),
    ],
  );
  return room;
}

void main() {
  test('the server notice room from the notices account is official', () async {
    expect(
      isOfficialZunoRoom(await _room(creator: officialNoticesUserId)),
      isTrue,
    );
  });

  test('a room someone else created and tagged themselves is not', () async {
    expect(
      isOfficialZunoRoom(await _room(creator: '@mallory:zuno.chat')),
      isFalse,
    );
  });

  test('an untagged room from the notices account is not', () async {
    expect(
      isOfficialZunoRoom(
        await _room(creator: officialNoticesUserId, tagged: false),
      ),
      isFalse,
    );
  });

  testWidgets('the badge names Zuno as the sender', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: OfficialBadge()),
      ),
    );

    expect(find.text('Official'), findsOneWidget);
  });
}
