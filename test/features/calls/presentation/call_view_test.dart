import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';

import 'package:zuno/core/calls/call_audio_route.dart';
import 'package:zuno/core/calls/models/call_engine_participant.dart';
import 'package:zuno/core/calls/models/call_kind.dart';
import 'package:zuno/core/calls/models/call_quality.dart';
import 'package:zuno/core/calls/models/call_status.dart';
import 'package:zuno/core/calls/models/voip_participant_id.dart';
import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/matrix/media/avatars/mxc_avatar.dart';
import 'package:zuno/core/ui/corner_snap.dart';
import 'package:zuno/core/ui/zuno_theme.dart';
import 'package:zuno/features/calls/presentation/call_controls.dart';
import 'package:zuno/features/calls/presentation/call_stage.dart';
import 'package:zuno/features/calls/presentation/call_status_line.dart';
import 'package:zuno/features/calls/presentation/call_status_widgets.dart';
import 'package:zuno/features/calls/presentation/call_view.dart';
import 'package:zuno/features/calls/presentation/participant_tile.dart';

import '../../../helpers/fake_matrix.dart';
import '../../../helpers/layout_matrix.dart';

const _encryptingHint =
    'Still encrypting. If this continues, hang up and try again.';

void main() {
  late Room room;
  late List<String> pressed;
  late List<SnapCorner> corners;

  setUp(() async {
    final client = buildTestClient(userId: '@me:example.org');
    room = buildTestRoom(client);
    await syncRoom(
      room,
      state: [
        roomState(room, EventTypes.RoomName, {'name': 'Weekend hike'}),
        for (final name in ['Me', 'Ann', 'Ben', 'Bob', 'Cat', 'Dan', 'Eve'])
          User(
            UserId.fromParts(name.toLowerCase(), 'example.org'),
            membership: 'join',
            displayName: name,
            room: room,
          ),
      ],
    );
    pressed = [];
    corners = [];
  });

  CallViewParticipant person(
    String name, {
    bool local = false,
    bool encrypted = true,
    bool encrypting = false,
    bool muted = false,
    bool weak = false,
    bool camera = false,
  }) {
    final userId = UserId.fromParts(name.toLowerCase(), 'example.org');
    return CallViewParticipant(
      participant: CallEngineParticipant(
        id: VoipParticipantId(userId: userId, deviceId: 'D'),
        isLocal: local,
        encrypted: encrypted,
        audioMuted: muted,
        weakConnection: weak,
        videoEnabled: camera,
      ),
      renderer: null,
      user: room.unsafeGetUserFromMemoryOrFallback(userId),
      encrypting: encrypting,
    );
  }

  Future<void> pump(
    WidgetTester tester, {
    CallKind kind = CallKind.voice,
    bool connecting = false,
    CallStatus? status,
    bool withLocal = true,
    bool localCamera = false,
    bool localEncrypting = false,
    List<CallViewParticipant> remote = const [],
    bool reconnecting = false,
    CallQuality quality = CallQuality.good,
    Size size = const Size(360, 640),
    String? confirmName,
    String? unvouchedDeviceWarning,
    SnapCorner selfCorner = SnapCorner.topRight,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
    addTearDown(tester.view.reset);
    final plainStatus = switch ((connecting, remote.isEmpty)) {
      (true, _) => CallStatus.connecting,
      (false, true) => CallStatus.waiting,
      (false, false) => CallStatus.talking,
    };
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: zunoDarkTheme,
        home: CallView(
          room: room,
          kind: kind,
          connecting: connecting,
          status: status ?? plainStatus,
          local: withLocal
              ? person(
                  'Me',
                  local: true,
                  camera: localCamera,
                  encrypting: localEncrypting,
                )
              : null,
          remote: remote,
          talkingSince: remote.isEmpty ? null : DateTime(2026, 9, 20),
          reconnecting: reconnecting,
          quality: quality,
          audioRoute: CallAudioRoute.earpiece,
          onToggleMute: () => pressed.add('mute'),
          onToggleCamera: () => pressed.add('camera'),
          onSwitchCamera: () => pressed.add('flip'),
          onToggleSpeaker: () => pressed.add('speaker'),
          onHangUp: () => pressed.add('end'),
          onMinimize: () => pressed.add('minimize'),
          confirmName: confirmName,
          onConfirmPerson: confirmName == null
              ? null
              : () => pressed.add('confirm'),
          unvouchedDeviceWarning: unvouchedDeviceWarning,
          selfCorner: selfCorner,
          onSelfCornerChanged: corners.add,
        ),
      ),
    );
    await tester.pump();
  }

  CallStatus shownStatus(WidgetTester tester) =>
      tester.widget<CallStatusLine>(find.byType(CallStatusLine)).status;

  group('before anyone has joined', () {
    testWidgets('the caller sees who is being called on the voice stage, not '
        'an empty video, and every button works before the call connects', (
      tester,
    ) async {
      await pump(
        tester,
        kind: CallKind.video,
        connecting: true,
        status: CallStatus.calling,
      );

      expect(find.byType(VoiceCallStage), findsOneWidget);
      expect(find.byType(VideoCallHeader), findsNothing);
      expect(find.text('Weekend hike'), findsOneWidget);
      expect(find.text('Calling…'), findsOneWidget);
      for (final tooltip in [
        'Mute',
        'Turn camera on',
        'Turn speaker on',
        'End call',
      ]) {
        await tester.tap(find.byTooltip(tooltip));
      }
      expect(pressed, ['mute', 'camera', 'speaker', 'end']);
    });

    testWidgets('until your own state is known only End call works', (
      tester,
    ) async {
      await pump(
        tester,
        connecting: true,
        status: CallStatus.calling,
        withLocal: false,
      );

      await tester.tap(find.byTooltip('Mute'), warnIfMissed: false);
      await tester.tap(find.byTooltip('End call'));
      expect(pressed, ['end']);
    });

    testWidgets('your own camera view waits until the call connects', (
      tester,
    ) async {
      await pump(
        tester,
        kind: CallKind.video,
        connecting: true,
        status: CallStatus.calling,
        localCamera: true,
      );

      expect(find.byType(ParticipantTile), findsNothing);
      expect(find.byTooltip('Switch camera'), findsOneWidget);
    });

    testWidgets('a call that has ended says so on the voice stage, showing '
        'nobody the engine still lists', (tester) async {
      await pump(
        tester,
        kind: CallKind.video,
        status: CallStatus.ended,
        localCamera: true,
        remote: [person('Ann', camera: true)],
      );

      expect(find.byType(VoiceCallStage), findsOneWidget);
      expect(find.text('Call ended'), findsOneWidget);
      expect(find.text('Ann'), findsNothing);
      expect(find.byType(ParticipantTile), findsNothing);
    });

    testWidgets('the person answering sees Connecting, and nobody the engine '
        'already lists', (tester) async {
      await pump(tester, connecting: true, remote: [person('Ann')]);

      expect(shownStatus(tester), CallStatus.connecting);
      expect(find.text('Ann'), findsNothing);
    });

    testWidgets('a direct call keeps their colour while connecting, talking '
        'and leaving', (tester) async {
      room.client.accountData['m.direct'] = BasicEvent(
        type: 'm.direct',
        content: {
          '@ann:example.org': [room.id],
        },
      );
      String? shownTone() => tester
          .widget<MxcAvatar>(
            find.descendant(
              of: find.byType(VoiceCallStage),
              matching: find.byType(MxcAvatar),
            ),
          )
          .toneSeed;

      await pump(tester, connecting: true, remote: [person('Ann')]);
      expect(shownTone(), '@ann:example.org');

      await pump(tester, remote: [person('Ann')]);
      expect(shownTone(), '@ann:example.org');

      await pump(tester);
      expect(shownTone(), '@ann:example.org');
    });
  });

  group('a voice call with one person', () {
    testWidgets('shows them, the lock and the clock once both sides are '
        'encrypted', (tester) async {
      await pump(tester, remote: [person('Ann')]);

      expect(find.text('Ann'), findsOneWidget);
      expect(shownStatus(tester), CallStatus.talking);
      expect(find.byIcon(Icons.lock_outline), findsOneWidget);
      expect(find.byType(CallTimer), findsOneWidget);
    });

    testWidgets('warns over the buttons when someone is on an unapproved '
        'device, in full on a narrow phone', (tester) async {
      const warning = '@robin is on a device they have not approved';
      await pump(
        tester,
        remote: [person('Ann')],
        quality: CallQuality.degraded,
        size: const Size(320, 640),
        unvouchedDeviceWarning: warning,
      );

      expect(find.text(warning), findsOneWidget);
      expect(tester.widget<Text>(find.text(warning)).maxLines, 2);
      expect(
        tester.getBottomLeft(find.text(warning)).dy,
        lessThan(tester.getTopLeft(find.text('Weak connection')).dy),
      );
    });

    testWidgets('says Encrypting while either side still lacks the keys', (
      tester,
    ) async {
      await pump(
        tester,
        remote: [person('Ann', encrypting: true)],
        status: CallStatus.encrypting,
      );
      expect(shownStatus(tester), CallStatus.encrypting);
      expect(find.byType(CallTimer), findsNothing);

      await tester.pump(const Duration(seconds: 8));
      expect(find.text(_encryptingHint), findsOneWidget);
    });

    testWidgets('the buttons sit under the stage, clear of the navigation '
        'bar', (tester) async {
      await pump(tester, remote: [person('Ann')]);

      final dock = tester.getRect(find.byType(CallControls));
      expect(dock.bottom, lessThanOrEqualTo(640 - 48));
      expect(
        dock.top,
        greaterThanOrEqualTo(
          tester.getRect(find.byType(VoiceCallStage)).bottom,
        ),
      );
    });
  });

  group('a video call with one person', () {
    testWidgets('their picture fills the screen, under the system bars, with '
        'the header, your view and the buttons over it', (tester) async {
      await pump(
        tester,
        kind: CallKind.video,
        remote: [person('Ann', muted: true, weak: true)],
      );

      final tiles = find.byType(ParticipantTile);
      expect(tiles, findsNWidgets(2));
      expect(tester.getRect(tiles.first), const Rect.fromLTWH(0, 0, 360, 640));
      expect(find.byType(VideoCallHeader), findsOneWidget);
      expect(find.bySemanticsLabel('Ann is muted'), findsOneWidget);
      expect(find.text('Weak connection'), findsOneWidget);

      final header = tester.getRect(find.byType(VideoCallHeader));
      final self = tester.getRect(tiles.last);
      final dock = tester.getRect(find.byType(CallControls));
      expect(header.top, greaterThanOrEqualTo(24));
      expect(header.right, lessThanOrEqualTo(self.left));
      expect(self.size, const Size(100, 140));
      expect(dock.bottom, lessThanOrEqualTo(640 - 48));
      expect(header.bottom, lessThan(dock.top));
    });

    testWidgets('the remote tile carries no badge of its own: the header '
        'says Encrypting', (tester) async {
      await pump(
        tester,
        kind: CallKind.video,
        remote: [person('Ann', encrypting: true)],
        status: CallStatus.encrypting,
      );

      expect(find.text('Encrypting…'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(VideoCallHeader),
          matching: find.text('Encrypting…'),
        ),
        findsOneWidget,
      );
    });
  });

  group('your view', () {
    final self = find.byKey(const ValueKey('self'));
    final minimizeButton = find.ancestor(
      of: find.byTooltip('Minimize call'),
      matching: find.byType(IconButton),
    );

    Future<void> video(
      WidgetTester tester, {
      SnapCorner corner = SnapCorner.topRight,
      CallQuality quality = CallQuality.good,
      String? confirmName,
      bool weak = false,
    }) => pump(
      tester,
      kind: CallKind.video,
      localCamera: true,
      remote: [person('Ann', camera: true, weak: weak)],
      selfCorner: corner,
      quality: quality,
      confirmName: confirmName,
    );

    testWidgets('dragged toward another corner, it asks to move there', (
      tester,
    ) async {
      await video(tester);

      await tester.drag(self, const Offset(-200, 400));
      await tester.pump();

      expect(corners, [SnapCorner.bottomLeft]);
    });

    testWidgets('in a bottom corner it sits just above the buttons', (
      tester,
    ) async {
      await video(tester, corner: SnapCorner.bottomLeft);

      final view = tester.getRect(self);
      final dock = tester.getRect(find.byType(CallControls));
      expect(view.left, 12);
      expect(view.bottom, lessThanOrEqualTo(dock.top));
      expect(view.bottom, greaterThan(dock.top - 24));
      expect(tester.getRect(find.byType(VideoCallHeader)).left, 12);
    });

    for (final (offer, quality, confirmName, pill) in [
      ('a weak connection', CallQuality.poor, null, ConnectionQualityPill),
      ('an offer to confirm', CallQuality.good, '@ann', ConfirmPersonPill),
    ]) {
      testWidgets('in a bottom corner it stays clear of $offer', (
        tester,
      ) async {
        await video(
          tester,
          corner: SnapCorner.bottomRight,
          quality: quality,
          confirmName: confirmName,
        );

        expect(
          tester.getRect(self).bottom,
          lessThanOrEqualTo(tester.getRect(find.byType(pill)).top),
        );
      });
    }

    testWidgets('in the top left corner it sits just below Minimize, which '
        'stays put', (tester) async {
      await video(tester);
      final header = tester.getRect(find.byType(VideoCallHeader));
      final minimize = tester.getRect(minimizeButton);

      await video(tester, corner: SnapCorner.topLeft);
      await tester.pump(const Duration(seconds: 1));

      expect(tester.getRect(find.byType(VideoCallHeader)), header);
      expect(tester.getRect(minimizeButton), minimize);
      final view = tester.getRect(self);
      expect(view.left, 12);
      expect(view.top, minimize.bottom + 12);
    });

    testWidgets('in the top left corner it moves down as the header grows', (
      tester,
    ) async {
      await video(tester, corner: SnapCorner.topLeft);
      final before = tester.getRect(self).top;

      await video(tester, corner: SnapCorner.topLeft, weak: true);

      final view = tester.getRect(self);
      expect(view.top, greaterThan(before));
      expect(view.top, tester.getRect(minimizeButton).bottom + 12);
    });

    testWidgets('it passes under the header and the buttons, never over them', (
      tester,
    ) async {
      await video(tester);
      final gesture = await tester.startGesture(tester.getCenter(self));
      await gesture.moveBy(const Offset(-20, 0));
      await gesture.moveTo(tester.getCenter(minimizeButton));
      await tester.pump();

      await tester.tap(minimizeButton, warnIfMissed: false);
      expect(pressed, ['minimize']);
      await gesture.up();
    });

    testWidgets('a screen reader hears it as you', (tester) async {
      final semantics = tester.ensureSemantics();
      await video(tester);

      expect(tester.getSemantics(self), isSemantics(label: 'You'));
      semantics.dispose();
    });
  });

  group('a video call that is still ringing', () {
    testWidgets('shows your own camera view, so Switch camera has something '
        'to switch', (tester) async {
      await pump(
        tester,
        kind: CallKind.video,
        status: CallStatus.calling,
        localCamera: true,
      );

      expect(find.byType(VoiceCallStage), findsOneWidget);
      expect(find.text('Calling…'), findsOneWidget);
      final self = find.byType(ParticipantTile);
      expect(self, findsOneWidget);
      expect(tester.getSize(self), const Size(100, 140));
      expect(tester.getRect(self).right, closeTo(360 - 12, 0.5));
    });

    testWidgets('with your camera off it shows your own picture', (
      tester,
    ) async {
      await pump(tester, kind: CallKind.video, status: CallStatus.calling);

      final self = tester.widget<ParticipantTile>(find.byType(ParticipantTile));
      expect(self.user?.id, '@me:example.org');
      expect(
        find.descendant(
          of: find.byType(ParticipantTile),
          matching: find.byType(MxcAvatar),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a voice call has no such view', (tester) async {
      await pump(tester, status: CallStatus.calling);

      expect(find.byType(ParticipantTile), findsNothing);
    });

    testWidgets('your view stays put when the other side joins', (
      tester,
    ) async {
      await pump(
        tester,
        kind: CallKind.video,
        status: CallStatus.calling,
        localCamera: true,
      );
      final before = tester.state(find.byType(ParticipantTile));

      await pump(
        tester,
        kind: CallKind.video,
        localCamera: true,
        remote: [person('Ann', camera: true)],
      );
      expect(tester.state(find.byType(ParticipantTile).last), same(before));
    });
  });

  group('the buttons stay where they are', () {
    testWidgets('a press on End call that started before a notice appeared '
        'still ends the call', (tester) async {
      for (final kind in CallKind.values) {
        pressed = [];
        await tester.pumpWidget(const SizedBox());
        await pump(tester, kind: kind, remote: [person('Ann')]);
        final gesture = await tester.startGesture(
          tester.getCenter(find.byTooltip('End call')),
        );
        await pump(
          tester,
          kind: kind,
          remote: [person('Ann')],
          reconnecting: true,
        );
        await gesture.up();
        await tester.pump();

        expect(pressed, ['end'], reason: '$kind');
      }
    });

    testWidgets('the same buttons survive every change of layout', (
      tester,
    ) async {
      await pump(tester, remote: [person('Ann')]);
      final controls = tester.element(find.byType(CallControls));

      await pump(tester, remote: [person('Ann', camera: true)]);
      await pump(tester, kind: CallKind.video, remote: [person('Ann')]);
      await pump(
        tester,
        kind: CallKind.video,
        remote: [person('Ann'), person('Ben')],
        quality: CallQuality.poor,
      );

      expect(tester.element(find.byType(CallControls)), same(controls));
    });
  });

  group('the Encrypting advice', () {
    testWidgets('keeps counting when a weak-connection notice appears', (
      tester,
    ) async {
      final ann = person('Ann', encrypting: true);
      await pump(
        tester,
        kind: CallKind.video,
        remote: [ann],
        status: CallStatus.encrypting,
      );
      await tester.pump(const Duration(seconds: 6));

      await pump(
        tester,
        kind: CallKind.video,
        remote: [ann],
        quality: CallQuality.poor,
        status: CallStatus.encrypting,
      );
      await tester.pump(const Duration(seconds: 3));

      expect(find.text(_encryptingHint), findsOneWidget);
    });
  });

  group('when only the other side has a camera on', () {
    testWidgets('a voice call still shows their picture full screen, without '
        'a view of your own', (tester) async {
      await pump(tester, remote: [person('Ann', camera: true)]);

      expect(find.byType(VoiceCallStage), findsNothing);
      expect(find.byType(VideoCallHeader), findsOneWidget);
      expect(find.byType(ParticipantTile), findsOneWidget);
      expect(
        tester.getRect(find.byType(ParticipantTile)),
        const Rect.fromLTWH(0, 0, 360, 640),
      );
    });
  });

  group('a group call', () {
    testWidgets('puts everyone in the grid, you last, each tile named, and '
        'the buttons under it', (tester) async {
      await pump(
        tester,
        kind: CallKind.video,
        remote: [
          person('Ann'),
          person('Ben', muted: true),
          person('Cat', encrypting: true),
        ],
        status: CallStatus.encrypting,
      );

      expect(find.byType(CallGrid), findsOneWidget);
      final names = tester
          .widgetList<ParticipantTile>(find.byType(ParticipantTile))
          .map((tile) => tile.name)
          .toList();
      expect(names, ['Ann', 'Ben', 'Cat', 'You']);
      expect(find.text('Weekend hike'), findsOneWidget);
      expect(find.byType(CallTimer), findsOneWidget);
      expect(find.bySemanticsLabel('Ben is muted'), findsOneWidget);
      expect(find.text('Encrypting…'), findsOneWidget);

      final grid = tester.getRect(find.byType(CallGrid));
      final dock = tester.getRect(find.byType(CallControls));
      expect(dock.top, greaterThanOrEqualTo(grid.bottom));
      expect(dock.bottom, lessThanOrEqualTo(640 - 48));
    });

    testWidgets('six people and five buttons fit a small phone', (
      tester,
    ) async {
      await pump(
        tester,
        kind: CallKind.video,
        remote: [
          for (final n in ['Ann', 'Ben', 'Cat', 'Dan', 'Eve']) person(n),
        ],
        localCamera: true,
        size: const Size(320, 568),
      );

      expect(tester.takeException(), isNull);
      expect(find.byType(ParticipantTile), findsNWidgets(6));
      expect(find.byTooltip('Switch camera'), findsOneWidget);
      expect(
        tester.getSize(find.byTooltip('End call')).width,
        greaterThanOrEqualTo(48),
      );
    });
  });

  group('trouble on the line', () {
    testWidgets('reconnecting covers the stage and says so', (tester) async {
      await pump(tester, remote: [person('Ann')], reconnecting: true);

      expect(find.byType(ReconnectingNotice), findsOneWidget);
      expect(find.byType(ConnectionQualityPill), findsNothing);
    });

    for (final kind in CallKind.values) {
      testWidgets('End call still works while reconnecting, $kind', (
        tester,
      ) async {
        await pump(
          tester,
          kind: kind,
          remote: [person('Ann')],
          reconnecting: true,
        );

        await tester.tap(find.byTooltip('End call'));
        expect(pressed, ['end']);
      });
    }

    testWidgets('in a group the weak-connection notice covers no name', (
      tester,
    ) async {
      await pump(
        tester,
        kind: CallKind.video,
        remote: [person('Ann'), person('Ben')],
        quality: CallQuality.poor,
      );

      final pill = tester.getRect(find.byType(ConnectionQualityPill));
      for (final name in ['Ann', 'Ben', 'You']) {
        expect(
          pill.overlaps(tester.getRect(find.text(name))),
          isFalse,
          reason: name,
        );
      }
      expect(
        pill.top,
        greaterThanOrEqualTo(tester.getRect(find.byType(CallGrid)).bottom),
      );
    });

    testWidgets('a weak connection shows above the buttons, not while '
        'connecting', (tester) async {
      await pump(
        tester,
        kind: CallKind.video,
        remote: [person('Ann')],
        quality: CallQuality.poor,
      );
      final pill = tester.getRect(find.byType(ConnectionQualityPill));
      expect(
        pill.bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(CallControls)).top),
      );

      await pump(tester, connecting: true, quality: CallQuality.poor);
      expect(find.byType(ConnectionQualityPill), findsNothing);
    });

    for (final (call, kind, camera, label) in [
      ('a voice call', CallKind.voice, false, 'Poor connection'),
      (
        'a video call with the camera on',
        CallKind.video,
        true,
        'Poor connection',
      ),
    ]) {
      testWidgets('a poor connection in $call says "$label"', (tester) async {
        await pump(
          tester,
          kind: kind,
          localCamera: camera,
          remote: [person('Ann')],
          quality: CallQuality.poor,
        );

        expect(find.text(label), findsOneWidget);
      });
    }
  });

  group('offering to confirm the other person', () {
    const label = 'Confirm it is really @ann';

    for (final kind in CallKind.values) {
      testWidgets('a $kind call shows it above the buttons and it answers a '
          'tap', (tester) async {
        await pump(
          tester,
          kind: kind,
          remote: [person('Ann')],
          confirmName: '@ann',
        );

        final pill = tester.getRect(find.byType(ConfirmPersonPill));
        final end = tester.getRect(find.byTooltip('End call'));
        expect(pill.bottom, lessThanOrEqualTo(end.top));

        await tester.tap(find.text(label));
        expect(pressed, ['confirm']);
      });
    }

    testWidgets('the stage ends above it, even with large text', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pump(
        tester,
        localEncrypting: true,
        remote: [person('Ann')],
        status: CallStatus.encrypting,
        confirmName: '@ann',
      );

      expect(
        tester.getRect(find.byType(VoiceCallStage)).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(ConfirmPersonPill)).top),
      );
    });

    testWidgets('it steps aside for a weak connection', (tester) async {
      await pump(
        tester,
        remote: [person('Ann')],
        quality: CallQuality.poor,
        confirmName: '@ann',
      );

      expect(find.byType(ConnectionQualityPill), findsOneWidget);
      expect(find.text(label), findsNothing);
    });

    testWidgets('not while reconnecting', (tester) async {
      await pump(
        tester,
        remote: [person('Ann')],
        reconnecting: true,
        confirmName: '@ann',
      );

      expect(find.text(label), findsNothing);
    });

    testWidgets('not before anyone has joined', (tester) async {
      await pump(tester, connecting: true, confirmName: '@ann');

      expect(find.text(label), findsNothing);
    });

    testWidgets('not in a group', (tester) async {
      await pump(
        tester,
        remote: [person('Ann'), person('Ben')],
        confirmName: '@ann',
      );

      expect(find.text(label), findsNothing);
    });

    testWidgets('it is one button to a screen reader', (tester) async {
      final semantics = tester.ensureSemantics();
      await pump(tester, remote: [person('Ann')], confirmName: '@ann');

      expect(
        tester.getSemantics(find.byType(ConfirmPersonPill)),
        isSemantics(label: label, isButton: true, hasTapAction: true),
      );
      semantics.dispose();
    });
  });

  group('on any phone, font size, orientation and direction', () {
    CallView view({
      required CallKind kind,
      required List<String> others,
      CallQuality quality = CallQuality.poor,
      String? confirmName,
    }) => CallView(
      room: room,
      kind: kind,
      connecting: false,
      status: CallStatus.encrypting,
      local: person('Me', local: true, muted: true),
      remote: [
        for (final name in others)
          person(name, encrypting: name == 'Ann', muted: true, weak: true),
      ],
      talkingSince: DateTime(2026, 9, 20),
      reconnecting: false,
      quality: quality,
      audioRoute: CallAudioRoute.speaker,
      onToggleMute: () {},
      onToggleCamera: () {},
      onSwitchCamera: () {},
      onToggleSpeaker: () {},
      onHangUp: () {},
      onMinimize: () {},
      confirmName: confirmName,
      onConfirmPerson: confirmName == null ? null : () {},
      selfCorner: SnapCorner.topRight,
      onSelfCornerChanged: (_) {},
    );

    Future<void> endCallReachable(
      WidgetTester tester,
      String name,
      AppLocalizations l10n,
    ) async {
      final end = tester.getRect(find.byTooltip(l10n.callsEndCall));
      final screen = tester.view.physicalSize;
      final stages = find.byType(VoiceCallStage);
      if (stages.evaluate().isNotEmpty) {
        final stage = tester.getRect(stages);
        final status = tester.getRect(find.byType(CallStatusLine));
        expect(status.top, greaterThanOrEqualTo(stage.top), reason: name);
        expect(status.bottom, lessThanOrEqualTo(stage.bottom), reason: name);
      }
      expect(end.left, greaterThanOrEqualTo(0), reason: name);
      expect(end.right, lessThanOrEqualTo(screen.width), reason: name);
      expect(end.bottom, lessThanOrEqualTo(screen.height), reason: name);
    }

    testWidgets('a voice call holds, End call always on screen', (
      tester,
    ) async {
      await expectSurvivesLayoutMatrix(
        tester,
        () => view(kind: CallKind.voice, others: ['Ann']),
        theme: zunoDarkTheme,
        afterEach: (name, l10n) => endCallReachable(tester, name, l10n),
      );
    });

    testWidgets('a video call holds, End call always on screen', (
      tester,
    ) async {
      await expectSurvivesLayoutMatrix(
        tester,
        () => view(kind: CallKind.video, others: ['Ann']),
        theme: zunoDarkTheme,
        afterEach: (name, l10n) => endCallReachable(tester, name, l10n),
      );
    });

    testWidgets('a full group call holds, End call always on screen', (
      tester,
    ) async {
      await expectSurvivesLayoutMatrix(
        tester,
        () => view(
          kind: CallKind.video,
          others: ['Ann', 'Ben', 'Cat', 'Dan', 'Eve'],
        ),
        theme: zunoDarkTheme,
        afterEach: (name, l10n) => endCallReachable(tester, name, l10n),
      );
    });

    for (final kind in [CallKind.voice, CallKind.video]) {
      testWidgets('a $kind call offering to confirm holds, End call always '
          'on screen', (tester) async {
        await expectSurvivesLayoutMatrix(
          tester,
          () => view(
            kind: kind,
            others: ['Ann'],
            quality: CallQuality.good,
            confirmName: '@samantha.rivera',
          ),
          theme: zunoDarkTheme,
          afterEach: (name, l10n) => endCallReachable(tester, name, l10n),
        );
      });
    }
  });

  group('minimizing', () {
    final minimizeButton = find.ancestor(
      of: find.byTooltip('Minimize call'),
      matching: find.byType(IconButton),
    );

    testWidgets('in a video call it sits right under their name, which keeps '
        'the very left', (tester) async {
      await pump(
        tester,
        kind: CallKind.video,
        localCamera: true,
        remote: [person('Ann', camera: true)],
      );

      final header = tester.getRect(find.byType(VideoCallHeader));
      final minimize = tester.getRect(minimizeButton);
      expect(header.left, 12);
      expect(minimize.left, 12);
      expect(minimize.top, header.bottom + 8);
      expect(
        minimize.right,
        lessThan(tester.getRect(find.byKey(const ValueKey('self'))).left),
      );
    });

    testWidgets('in a voice call it takes the top left corner', (tester) async {
      await pump(tester, remote: [person('Ann')]);

      expect(tester.getTopLeft(minimizeButton), const Offset(12, 24));
    });

    testWidgets('in a group the title follows it, like a page title after '
        'Back', (tester) async {
      await pump(tester, remote: [person('Ann'), person('Bob')]);

      final title = tester.getRect(find.text('Weekend hike'));
      final minimize = tester.getRect(minimizeButton);
      expect(minimize.left, 12);
      expect(title.left, greaterThanOrEqualTo(minimize.right));
    });

    testWidgets('it shows arrows pointing inward on a filled circle', (
      tester,
    ) async {
      await pump(tester, remote: [person('Ann')]);

      final icon = find.descendant(
        of: find.byTooltip('Minimize call'),
        matching: find.byIcon(Icons.close_fullscreen),
      );
      expect(icon, findsOneWidget);
      final button = tester.widget<IconButton>(
        find.ancestor(of: icon, matching: find.byType(IconButton)),
      );
      expect(
        button.style?.backgroundColor?.resolve({}),
        zunoDarkTheme.colorScheme.surfaceContainerHighest,
      );
    });
  });
}
