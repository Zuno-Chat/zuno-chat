import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:zuno/core/calls/call_audio_route.dart';
import 'package:zuno/core/calls/models/call_engine_participant.dart';
import 'package:zuno/core/calls/models/call_kind.dart';
import 'package:zuno/core/calls/models/call_quality.dart';
import 'package:zuno/core/calls/models/call_status.dart';
import 'package:zuno/core/calls/models/voip_participant_id.dart';
import 'package:zuno/core/errors/global_error_handler.dart';
import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/matrix/client/matrix_client_provider.dart';
import 'package:zuno/core/platform/app_platform.dart';
import 'package:zuno/core/platform/platform_capabilities.dart';
import 'package:zuno/core/settings/app_preferences_provider.dart';
import 'package:zuno/core/ui/corner_snap.dart';
import 'package:zuno/core/ui/zuno_theme.dart';
import 'package:zuno/features/calls/presentation/call_view.dart';
import 'package:zuno/features/chat/presentation/room_page.dart';
import 'package:zuno/features/rooms/presentation/room_list_page.dart';

import '../../test/helpers/fake_matrix.dart';

const _outDir = 'build/screenshots';
const _me = UserId('@me:example.org');
final _shot = GlobalKey();

class ScreenshotDevice {
  final String name;
  final Size size;
  final double ratio;
  final TargetPlatform platform;

  const ScreenshotDevice(this.name, this.size, this.ratio, this.platform);

  AppPlatform get app =>
      platform == TargetPlatform.iOS ? AppPlatform.ios : AppPlatform.android;
}

const iphone69 = ScreenshotDevice(
  'iphone-6.9in',
  Size(440, 956),
  3,
  TargetPlatform.iOS,
);

const androidPhone = ScreenshotDevice(
  'android-phone',
  Size(360, 640),
  3,
  TargetPlatform.android,
);

const ipad13 = ScreenshotDevice(
  'ipad-13in',
  Size(1032, 1376),
  2,
  TargetPlatform.iOS,
);

const androidTablet10 = ScreenshotDevice(
  'android-tablet-10in',
  Size(800, 1280),
  2,
  TargetPlatform.android,
);

Future<void> _loadFont(String family, List<String> paths) async {
  final loader = FontLoader(family);
  for (final path in paths) {
    final bytes = File(path).readAsBytesSync();
    loader.addFont(Future.value(ByteData.sublistView(bytes)));
  }
  await loader.load();
}

Future<void> _loadFonts(ScreenshotDevice device) async {
  final artifacts = File(Platform.resolvedExecutable).parent.parent.parent.path;
  final material = '$artifacts/material_fonts';
  await _loadFont('MaterialIcons', ['$material/MaterialIcons-Regular.otf']);
  await _loadFont('Roboto', [
    for (final weight in ['Light', 'Regular', 'Medium', 'Bold', 'Black'])
      '$material/Roboto-$weight.ttf',
  ]);
  if (device.platform != TargetPlatform.iOS) return;
  for (final family in ['CupertinoSystemText', 'CupertinoSystemDisplay']) {
    await _loadFont(family, ['/System/Library/Fonts/SFNS.ttf']);
  }
}

void _mockChannels() {
  FlutterLocalNotificationsPlatform.instance =
      AndroidFlutterLocalNotificationsPlugin();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final channels = [
    const MethodChannel('dexterous.com/flutter/local_notifications'),
    const MethodChannel('zuno/calls'),
    const MethodChannel('com.llfbandit.record/messages'),
  ];
  for (final channel in channels) {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'initialize' ? true : null,
    );
  }
  const prefs = MethodChannel('plugins.flutter.io/shared_preferences');
  messenger.setMockMethodCallHandler(
    prefs,
    (call) async => call.method == 'getAll' ? <String, Object>{} : true,
  );
  addTearDown(() {
    for (final channel in [...channels, prefs]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });
}

class _ShotDatabase extends StoredEventsFakeDatabaseApi {
  @override
  int get maxFileSize => 0;
}

class _ShotClient extends Client {
  _ShotClient({required super.database, required super.httpClient})
    : super('screenshots');

  @override
  UserId? get userID => _me;

  @override
  bool get encryptionEnabled => true;
}

class _World {
  final db = _ShotDatabase();
  final httpClient = MockClient(
    (request) async => http.Response(
      request.url.path.endsWith('/versions') ? '{"versions":["v1.11"]}' : '{}',
      200,
      headers: {'content-type': 'application/json'},
    ),
  );
  late final Client client;
  final directChats = <String, List<String>>{};
  final now = DateUtils.dateOnly(DateTime.now())
      .add(const Duration(hours: 9, minutes: 41));

  _World() {
    client = _ShotClient(database: db, httpClient: httpClient);
    client.baseUri = Uri.parse('https://example.org');
    client.bearerToken = 'token';
  }

  Future<Room> room(
    String id, {
    String? name,
    required Map<String, String> members,
    int unread = 0,
    bool direct = false,
    List<MatrixEvent> Function(Room room)? timeline,
    List<BasicEvent> ephemeral = const [],
  }) async {
    final room = buildTestRoom(client, id: id, notificationCount: unread);
    await syncRoom(
      room,
      state: [
        roomState(room, EventTypes.Encryption, {
          'algorithm': AlgorithmTypes.megolmV1AesSha2,
        }),
        if (name != null) roomState(room, EventTypes.RoomName, {'name': name}),
        for (final entry in {_me: 'Alex', ...members}.entries)
          User(
            UserId(entry.key),
            membership: 'join',
            displayName: entry.value,
            room: room,
          ),
      ],
      timeline: timeline?.call(room) ?? const [],
      ephemeral: ephemeral,
      summary: RoomSummary.fromJson({
        'm.joined_member_count': members.length + 1,
        'm.heroes': members.keys.toList(),
      }),
    );
    if (direct) directChats[members.keys.single] = [id];
    return room;
  }

  Event message(
    Room room,
    String id,
    String sender,
    Map<String, Object?> content, {
    required Duration ago,
  }) => buildTestEvent(
    room,
    eventId: id,
    senderId: sender,
    originServerTs: now.subtract(ago),
    status: EventStatus.synced,
    content: content,
    encrypted: true,
  );

  Event text(
    Room room,
    String id,
    String sender,
    String body, {
    required Duration ago,
    String? replyTo,
  }) => message(room, id, sender, {
    'msgtype': 'm.text',
    'body': body,
    if (replyTo != null)
      'm.relates_to': {
        'm.in_reply_to': {'event_id': replyTo},
      },
  }, ago: ago);

  void finish() {
    client.accountData['m.direct'] = BasicEvent(
      type: 'm.direct',
      content: directChats,
    );
  }
}

Future<void> _seedChatList(_World w) async {
  List<MatrixEvent> Function(Room room) last(
    String sender,
    String body,
    Duration ago,
  ) =>
      (room) => [w.text(room, '\$${room.id}-last', sender, body, ago: ago)];

  await w.room(
    '!maya:example.org',
    members: {'@maya:example.org': 'Maya Chen'},
    unread: 2,
    direct: true,
    timeline: last(
      '@maya:example.org',
      'Landed. Call you after dinner?',
      const Duration(minutes: 2),
    ),
  );

  await w.room(
    '!hike:example.org',
    name: 'Weekend hike',
    members: {
      '@priya:example.org': 'Priya',
      '@sam:example.org': 'Sam',
      '@lena:example.org': 'Lena',
    },
    unread: 4,
    timeline: last(
      '@lena:example.org',
      'Thank you, see you then',
      const Duration(minutes: 7),
    ),
  );

  await w.room(
    '!family:example.org',
    name: 'Family',
    members: {
      '@dad:example.org': 'Dad',
      '@mum:example.org': 'Mum',
      '@leo:example.org': 'Leo',
    },
    unread: 1,
    timeline: last(
      '@mum:example.org',
      'Dinner at ours on Sunday, 6 pm',
      const Duration(minutes: 34),
    ),
  );

  await w.room(
    '!jonas:example.org',
    members: {'@jonas:example.org': 'Jonas Weber'},
    direct: true,
    timeline: last(
      _me,
      'Sounds good, see you at 8',
      const Duration(hours: 1, minutes: 12),
    ),
  );

  await w.room(
    '!books:example.org',
    name: 'Book club',
    members: {
      '@ines:example.org': 'Ines',
      '@marco:example.org': 'Marco',
      '@ruth:example.org': 'Ruth',
    },
    timeline: last(
      '@ines:example.org',
      'Chapters 9 and 10 for Thursday',
      const Duration(hours: 1, minutes: 40),
    ),
  );

  await w.room(
    '!lena:example.org',
    members: {'@lena:example.org': 'Lena Okafor'},
    direct: true,
    timeline: (room) => [
      w.message(room, r'$lena-voice', '@lena:example.org', {
        'msgtype': 'm.audio',
        'body': 'Voice message',
        'url': 'mxc://example.org/voice',
        'info': {'duration': 14000, 'mimetype': 'audio/ogg'},
        'org.matrix.msc3245.voice': <String, Object?>{},
      }, ago: const Duration(hours: 2, minutes: 10)),
    ],
  );

  await w.room(
    '!flat:example.org',
    name: 'Flat 4B',
    members: {'@kai:example.org': 'Kai', '@zoe:example.org': 'Zoe'},
    timeline: last(
      '@kai:example.org',
      'Rent is in. Whose turn is it for the bins?',
      const Duration(hours: 15),
    ),
  );

  await w.room(
    '!rosa:example.org',
    members: {'@rosa:example.org': 'Grandma Rosa'},
    direct: true,
    timeline: last(
      '@rosa:example.org',
      'Thank you for the flowers, they are lovely',
      const Duration(days: 1, hours: 2),
    ),
  );

  await w.room(
    '!climb:example.org',
    name: 'Climbing',
    members: {'@omar:example.org': 'Omar', '@jess:example.org': 'Jess'},
    timeline: last(
      '@omar:example.org',
      'The wall is open until 10 tonight',
      const Duration(days: 1, hours: 5),
    ),
  );

  await w.room(
    '!tom:example.org',
    members: {'@tom:example.org': 'Tom Alvarez'},
    direct: true,
    timeline: (room) => [
      w.message(room, r'$tom-photo', '@tom:example.org', {
        'msgtype': 'm.image',
        'body': 'IMG_2041.jpg',
        'url': 'mxc://example.org/photo',
        'info': {'w': 1200, 'h': 900, 'mimetype': 'image/jpeg'},
      }, ago: const Duration(days: 2)),
    ],
  );

  await w.room(
    '!garden:example.org',
    name: 'Community garden',
    members: {
      '@hana:example.org': 'Hana',
      '@eli:example.org': 'Eli',
      '@ade:example.org': 'Ade',
    },
    timeline: last(
      '@hana:example.org',
      'Tomatoes are ready to pick',
      const Duration(days: 3),
    ),
  );

  await w.room(
    '!ana:example.org',
    members: {'@ana:example.org': 'Ana Ribeiro'},
    direct: true,
    timeline: last(
      _me,
      'Happy birthday. Have a great day',
      const Duration(days: 4),
    ),
  );

  await w.room(
    '!noah:example.org',
    members: {'@noah:example.org': 'Noah Kim'},
    direct: true,
    timeline: last(
      '@noah:example.org',
      'Did you get the tickets?',
      const Duration(days: 5),
    ),
  );

  await w.room(
    '!run:example.org',
    name: 'Sunday run',
    members: {'@ben:example.org': 'Ben', '@cleo:example.org': 'Cleo'},
    timeline: last(
      '@ben:example.org',
      '10 km, easy pace, meet at the park gate',
      const Duration(days: 6),
    ),
  );

  await w.room(
    '!mia:example.org',
    members: {'@mia:example.org': 'Mia Novak'},
    direct: true,
    timeline: last(
      '@mia:example.org',
      'Can you send me that soup recipe?',
      const Duration(days: 7),
    ),
  );

  await w.room(
    '!choir:example.org',
    name: 'Choir',
    members: {'@ida:example.org': 'Ida', '@raf:example.org': 'Raf'},
    timeline: last(
      '@ida:example.org',
      'Rehearsal moves to Wednesday this week',
      const Duration(days: 8),
    ),
  );

  await w.room(
    '!dev:example.org',
    members: {'@dev:example.org': 'Dev Patel'},
    direct: true,
    timeline: last(
      _me,
      'Thanks for the help with the move',
      const Duration(days: 9),
    ),
  );
}

Future<Room> _seedRoom(_World w) async {
  const priya = '@priya:example.org';
  const sam = '@sam:example.org';
  const lena = '@lena:example.org';
  final lines = <(String, String, Duration, String?)>[
    (
      lena,
      'Found the photos from the ridge in June.',
      const Duration(hours: 17, minutes: 5),
      null,
    ),
    (priya, 'That view is still my favorite.', const Duration(hours: 17), null),
    (
      _me,
      'We should go back before it gets cold.',
      const Duration(hours: 16, minutes: 52),
      null,
    ),
    (
      sam,
      'Agreed. Let me check the weather.',
      const Duration(hours: 16, minutes: 48),
      null,
    ),
    (
      sam,
      'Who is up for a hike this weekend?',
      const Duration(hours: 15),
      null,
    ),
    (
      priya,
      'Me. I have wanted to do the lake loop for weeks.',
      const Duration(hours: 14, minutes: 56),
      null,
    ),
    (
      _me,
      'Same. Saturday or Sunday?',
      const Duration(hours: 14, minutes: 51),
      null,
    ),
    (
      sam,
      'Saturday looks dry. Sunday is meant to rain.',
      const Duration(hours: 14, minutes: 47),
      null,
    ),
    (priya, 'Saturday then.', const Duration(hours: 14, minutes: 46), null),
    (lena, 'Just saw this. Can I join?', const Duration(minutes: 52), null),
    (sam, 'Of course. Trailhead at 8.', const Duration(minutes: 49), null),
    (
      _me,
      '8 works. I will bring the big thermos.',
      const Duration(minutes: 47),
      null,
    ),
    (lena, 'How long is the loop?', const Duration(minutes: 31), null),
    (
      priya,
      'About 14 km, with one steep bit near the lake.',
      const Duration(minutes: 29),
      null,
    ),
    (
      priya,
      'There is a cafe at the top that opens at 11.',
      const Duration(minutes: 28),
      null,
    ),
    (_me, 'Perfect timing for a break.', const Duration(minutes: 24), null),
    (
      lena,
      'Can someone give me a lift? My car is in the shop.',
      const Duration(minutes: 12),
      null,
    ),
    (sam, 'I can pick you up at 7:30', const Duration(minutes: 9), r'$hike-16'),
    (lena, 'Thank you, see you then', const Duration(minutes: 7), null),
  ];
  return w.room(
    '!hike:example.org',
    name: 'Weekend hike',
    members: {priya: 'Priya', sam: 'Sam', lena: 'Lena'},
    timeline: (room) {
      final events = [
        for (final (i, (sender, body, ago, replyTo)) in lines.indexed)
          w.text(room, '\$hike-$i', sender, body, ago: ago, replyTo: replyTo),
      ];
      w.db.events = events.reversed.toList();
      return [events.last];
    },
    ephemeral: [
      BasicEvent(
        type: 'm.typing',
        content: {
          'user_ids': [priya],
        },
      ),
    ],
  );
}

Future<Widget> _voiceCall(_World w) async {
  const maya = UserId('@maya:example.org');
  final room = await w.room(
    '!maya:example.org',
    members: {maya: 'Maya Chen'},
    direct: true,
  );
  CallViewParticipant person(UserId userId, {required bool local}) =>
      CallViewParticipant(
        participant: CallEngineParticipant(
          id: VoipParticipantId(userId: userId, deviceId: 'DEVICE'),
          isLocal: local,
          encrypted: true,
        ),
        renderer: null,
        user: local ? null : room.unsafeGetUserFromMemoryOrFallback(userId),
        encrypting: false,
      );
  return Theme(
    data: zunoDarkTheme,
    child: CallView(
      room: room,
      kind: CallKind.voice,
      connecting: false,
      status: CallStatus.talking,
      local: person(_me, local: true),
      remote: [person(maya, local: false)],
      talkingSince: DateTime.now().subtract(
        const Duration(minutes: 4, seconds: 12),
      ),
      reconnecting: false,
      quality: CallQuality.good,
      audioRoute: CallAudioRoute.earpiece,
      onToggleMute: () {},
      onToggleCamera: () {},
      onSwitchCamera: () {},
      onToggleSpeaker: () {},
      onHangUp: () {},
      onMinimize: () {},
      selfCorner: SnapCorner.topRight,
      onSelfCornerChanged: (_) {},
    ),
  );
}

Future<void> _capture(
  WidgetTester tester,
  ScreenshotDevice device,
  String name,
) async {
  final boundary =
      _shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: device.ratio);
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final rgb = img.Image.fromBytes(
      width: image.width,
      height: image.height,
      bytes: data!.buffer,
      numChannels: 4,
    ).convert(numChannels: 3);
    File('$_outDir/${device.name}-$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(img.encodePng(rgb));
  });
}

Future<void> _pump(
  WidgetTester tester,
  ScreenshotDevice device,
  _World w,
  Widget home,
  ThemeMode mode, {
  Widget? pushed,
}) async {
  _mockChannels();
  w.finish();
  tester.view.physicalSize = device.size * device.ratio;
  tester.view.devicePixelRatio = device.ratio;
  addTearDown(tester.view.reset);
  final prefs = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [
      matrixClientProvider.overrideWithValue(w.client),
      sharedPreferencesProvider.overrideWithValue(prefs),
      platformCapabilitiesProvider.overrideWithValue(
        capabilitiesFor(device.app),
      ),
    ],
  );
  addTearDown(container.dispose);
  final navigator = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    RepaintBoundary(
      key: _shot,
      child: UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          debugShowCheckedModeBanner: false,
          theme: zunoLightTheme,
          darkTheme: zunoDarkTheme,
          themeMode: mode,
          scaffoldMessengerKey: globalScaffoldMessengerKey,
          navigatorKey: navigator,
          home: home,
        ),
      ),
    ),
  );
  if (pushed != null) {
    await tester.pump();
    unawaited(
      navigator.currentState!.push(MaterialPageRoute(builder: (_) => pushed)),
    );
  }
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  await tester.pump(const Duration(seconds: 2));
}

void screenshotTests(ScreenshotDevice device) {
  setUpAll(() => _loadFonts(device));
  final variant = TargetPlatformVariant.only(device.platform);

  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    final suffix = mode == ThemeMode.light ? 'light' : 'dark';

    testWidgets('${device.name} chat list $suffix', variant: variant, (
      tester,
    ) async {
      final w = _World();
      await _seedChatList(w);
      await _pump(tester, device, w, const RoomListPage(), mode);
      await _capture(tester, device, 'chat-list-$suffix');
    });

    testWidgets('${device.name} room $suffix', variant: variant, (
      tester,
    ) async {
      final w = _World();
      final room = await _seedRoom(w);
      await _pump(
        tester,
        device,
        w,
        const Scaffold(),
        mode,
        pushed: RoomPage(room: room),
      );
      await _capture(tester, device, 'room-$suffix');
      await tester.pump(w.client.typingIndicatorTimeout);
    });
  }

  testWidgets('${device.name} voice call', variant: variant, (tester) async {
    final w = _World();
    await _pump(tester, device, w, await _voiceCall(w), ThemeMode.dark);
    await _capture(tester, device, 'voice-call');
  });

  tearDownAll(() {
    if (kDebugMode) debugPrint('Screenshots written to $_outDir');
  });
}
