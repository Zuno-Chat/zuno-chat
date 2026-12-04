import 'dart:async';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';

import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/location/geo_uri.dart';
import 'package:zuno/core/location/live_location_availability.dart';
import 'package:zuno/core/location/live_location_capture.dart';
import 'package:zuno/core/location/live_location_notice.dart';
import 'package:zuno/core/location/live_location_policy.dart';
import 'package:zuno/core/location/live_location_protocol.dart';
import 'package:zuno/core/location/live_location_recipients.dart';
import 'package:zuno/core/location/live_location_sharing.dart';
import 'package:zuno/core/notifications/settings/notification_preview.dart';

import '../../helpers/caught_reports.dart';
import '../../helpers/fake_device_keys.dart';
import '../../helpers/fake_live_location.dart';
import '../../helpers/fake_matrix.dart';
import '../../helpers/test_clock.dart';

void main() {
  const here = GeoUri(latitude: 52.5, longitude: 13.4, uncertaintyMeters: 3);
  late LiveLocationTestClient client;
  late LiveLocationTestRoom room;
  late FakeLiveLocationCapture capture;
  late DateTime now;
  late bool offline;
  late List<DeviceKeys> recipients;
  late NotificationPreview preview;
  late LiveLocationSharing sharing;
  final testClock = Clock(() => now);

  final clockedTest = testsOnClock(() => now);

  GeoUri northBy(double meters) => GeoUri(
    latitude: here.latitude + meters / 111319.49,
    longitude: here.longitude,
    uncertaintyMeters: 3,
  );

  LivePosition at(GeoUri geo) => LivePosition(geo: geo, at: now);

  Future<LiveLocationTestRoom> addRoom(String id) async {
    final added = LiveLocationTestRoom(id: RoomId(id), client: client)
      ..partial = false;
    await syncRoom(
      added,
      state: [
        for (final userId in ['@me:x', '@alex:x', '@bea:x'])
          User(UserId(userId), membership: 'join', room: added),
      ],
    );
    return added;
  }

  LiveLocationSharing build() => LiveLocationSharing(
    client: client,
    capture: capture,
    isOffline: () => offline,
    previewLevel: () => preview,
    recipients: (_) async => recipients,
  );

  setUp(() async {
    client = LiveLocationTestClient();
    now = DateTime.utc(2026, 10, 7, 12);
    room = await addRoom('!family:x');
    capture = FakeLiveLocationCapture();
    offline = false;
    preview = NotificationPreview.full;
    setSelfSignedTestDevices(client, '@alex:x', ['PHONE']);
    setSelfSignedTestDevices(client, '@bea:x', ['TABLET']);
    setSelfSignedTestDevices(client, '@eve:x', ['LAPTOP']);
    recipients = [
      client.userDeviceKeys['@alex:x']!.deviceKeys['PHONE']!,
      client.userDeviceKeys['@bea:x']!.deviceKeys['TABLET']!,
    ];
    sharing = withClock(testClock, build);
  });

  tearDown(() => sharing.dispose());

  ToDeviceEvent watch({
    String sender = '@bea:x',
    String? senderKey = 'curve-TABLET',
    String roomId = '!family:x',
    String? shareId,
    bool active = true,
  }) => ToDeviceEvent(
    sender: UserId(sender),
    type: liveLocationWatchType,
    content: liveWatchContent(
      roomId: roomId,
      shareId: shareId ?? sharing.shares.value.single.shareId,
      active: active,
    ),
    encryptedContent: senderKey == null ? null : {'sender_key': senderKey},
  );

  void sync({
    String? roomId,
    List<MatrixEvent> state = const [],
    List<MatrixEvent> timeline = const [],
  }) => client.onSync.add(
    SyncUpdate(
      nextBatch: 'batch',
      rooms: roomId == null
          ? null
          : RoomsUpdate(
              join: {
                roomId: JoinedRoomUpdate(
                  state: state,
                  timeline: TimelineUpdate(events: timeline),
                ),
              },
            ),
    ),
  );

  MatrixEvent ownStateEvent(
    Map<String, Object?> content, {
    String id = r'$s',
  }) => MatrixEvent(
    type: liveLocationStateType,
    stateKey: '@me:x',
    senderId: UserId('@me:x'),
    eventId: EventId(id),
    originServerTs: now,
    content: content,
  );

  Future<void> ownShareFrom(
    String deviceId, {
    String shareId = 'old',
    Duration lasting = const Duration(hours: 1),
  }) async {
    final content = LiveShareState(
      shareId: shareId,
      deviceId: deviceId,
      endsAt: now.add(lasting),
    ).toContent();
    client.serverState[room.id] = content;
    await syncRoom(
      room,
      state: [
        Event(
          type: liveLocationStateType,
          stateKey: '@me:x',
          senderId: UserId('@me:x'),
          eventId: EventId('\$own-$shareId'),
          originServerTs: now,
          content: content,
          room: room,
        ),
      ],
    );
  }

  Future<void> startSharing({
    LiveLocationTestRoom? into,
    LiveLocationDuration duration = LiveLocationDuration.hour,
  }) async {
    await sharing.start(into ?? room, duration, at(here));
    await pumpEventQueue();
  }

  List<LiveToDeviceSend> positions() =>
      client.toDevice.where((m) => m.type == liveLocationPositionType).toList();

  group('starting', () {
    clockedTest(
      'publishes the share, announces it and sends the first position',
      () async {
        await startSharing();

        final share = sharing.shares.value.single;
        expect(share.roomId, '!family:x');
        expect(share.endsAt, now.add(const Duration(hours: 1)));
        expect(capture.mode, LiveLocationMode.coarse);
        expect(capture.notice?.text, 'In Family');
        expect(client.stateWrites.single.stateKey, '@me:x');
        expect(client.stateWrites.single.content, {
          'share_id': share.shareId,
          'device_id': 'MINE',
          'ends_ts': share.endsAt.millisecondsSinceEpoch,
        });
        expect(room.sent.single['msgtype'], liveLocationMsgtype);
        expect(room.sent.single['share_id'], share.shareId);
        expect(positions().single.devices, ['@alex:x/PHONE', '@bea:x/TABLET']);
        expect(
          parseLivePosition(positions().single.content)?.position.geo,
          here,
        );
        expect(sharing.isSharingIn(room.id), true);
        expect(liveShareStateOf(room, '@me:x')?.shareId, share.shareId);
      },
    );

    clockedTest('is refused where the room does not allow it', () async {
      room.allowState = false;

      await expectLater(
        sharing.start(room, LiveLocationDuration.hour, at(here)),
        throwsA(
          isA<LiveShareStartException>().having(
            (e) => e.reason,
            'reason',
            LiveShareStartFailure.notAllowed,
          ),
        ),
      );
      expect(capture.calls, isEmpty);
      expect(client.stateWrites, isEmpty);
    });

    clockedTest('is refused while this device already shares there', () async {
      await startSharing();

      await expectLater(
        sharing.start(room, LiveLocationDuration.hour, at(here)),
        throwsA(
          isA<LiveShareStartException>().having(
            (e) => e.reason,
            'reason',
            LiveShareStartFailure.alreadySharing,
          ),
        ),
      );
    });

    clockedTest('fails cleanly when capture cannot start', () async {
      capture.startError = const LiveCaptureUnavailable();

      await expectLater(
        sharing.start(room, LiveLocationDuration.hour, at(here)),
        throwsA(
          isA<LiveShareStartException>().having(
            (e) => e.reason,
            'reason',
            LiveShareStartFailure.captureUnavailable,
          ),
        ),
      );
      expect(client.stateWrites, isEmpty);
      expect(sharing.shares.value, isEmpty);
      expect(sharing.needsSync.value, false);
    });

    clockedTest(
      'stops capture again when the server refuses the state',
      () async {
        client.stateWriteError = MatrixException.fromJson({
          'errcode': 'M_FORBIDDEN',
          'error': 'no',
        });

        await expectLater(
          sharing.start(room, LiveLocationDuration.hour, at(here)),
          throwsA(
            isA<LiveShareStartException>().having(
              (e) => e.reason,
              'reason',
              LiveShareStartFailure.notAllowed,
            ),
          ),
        );
        expect(capture.calls, ['start', 'stop']);
        expect(sharing.shares.value, isEmpty);
        expect(room.sent, isEmpty);
      },
    );

    clockedTest('keeps sync needed from the moment a share starts', () async {
      client.holdStateWrites = Completer();

      final starting = sharing.start(room, LiveLocationDuration.hour, at(here));
      await pumpEventQueue();
      expect(sharing.needsSync.value, true);
      expect(sharing.shares.value, isEmpty);

      client.holdStateWrites!.complete();
      client.holdStateWrites = null;
      await starting;
      expect(sharing.shares.value, hasLength(1));
    });

    clockedTest('sends nothing before its state is published', () async {
      client.holdStateWrites = Completer();
      final starting = sharing.start(room, LiveLocationDuration.hour, at(here));
      await pumpEventQueue();

      capture.fix(at(northBy(500)), 1);
      await pumpEventQueue();
      expect(positions(), isEmpty);

      client.holdStateWrites!.complete();
      client.holdStateWrites = null;
      await starting;
      await pumpEventQueue();
      expect(positions(), hasLength(1));
    });

    clockedTest(
      'a stop during start lands after the publish, never before',
      () async {
        client.holdStateWrites = Completer();
        final starting = sharing.start(
          room,
          LiveLocationDuration.hour,
          at(here),
        );
        await pumpEventQueue();

        final stopping = sharing.stop(room.id);
        client.holdStateWrites!.complete();
        client.holdStateWrites = null;
        await starting;
        await stopping;

        expect(client.stateWrites.map((w) => w.content.isEmpty), [false, true]);
        expect(liveShareStateOf(room, '@me:x'), isNull);
      },
    );
  });

  group('sending', () {
    clockedTest(
      'follows the policy and releases each fix\'s wake lock',
      () async {
        await startSharing();
        final start = now;

        now = start.add(const Duration(seconds: 30));
        capture.fix(at(northBy(20)), 1);
        await pumpEventQueue();
        expect(positions(), hasLength(1));
        expect(capture.released, [1]);

        now = start.add(const Duration(minutes: 5));
        capture.fix(at(northBy(20)), 2);
        await pumpEventQueue();
        expect(positions(), hasLength(2));
        expect(positions().last.devices, ['@alex:x/PHONE', '@bea:x/TABLET']);
        expect(capture.released, [1, 2]);
      },
    );

    clockedTest(
      'a watcher gets a position at once, then precise updates alone',
      () async {
        await startSharing();
        final start = now;

        client.onToDeviceEvent.add(watch());
        await pumpEventQueue();
        expect(capture.mode, LiveLocationMode.precise);
        expect(positions().last.devices, ['@bea:x/TABLET']);

        now = start.add(const Duration(seconds: 6));
        capture.fix(at(northBy(15)), 1);
        await pumpEventQueue();
        expect(positions(), hasLength(3));
        expect(positions().last.devices, ['@bea:x/TABLET']);
      },
    );

    clockedTest(
      'drops back to coarse only after half a minute with no watcher',
      () async {
        await startSharing();
        final start = now;
        client.onToDeviceEvent.add(watch());
        await pumpEventQueue();

        client.onToDeviceEvent.add(watch(active: false));
        await pumpEventQueue();
        expect(capture.mode, LiveLocationMode.precise);

        now = start.add(const Duration(seconds: 31));
        capture.fix(at(northBy(1)), 1);
        await pumpEventQueue();
        expect(capture.mode, LiveLocationMode.coarse);
      },
    );

    clockedTest('a watch lapses two minutes after its last renewal', () async {
      await startSharing();
      final start = now;
      client.onToDeviceEvent.add(watch());
      await pumpEventQueue();

      now = start.add(const Duration(minutes: 2, seconds: 1));
      capture.fix(at(northBy(1)), 1);
      await pumpEventQueue();
      now = start.add(const Duration(minutes: 2, seconds: 32));
      capture.fix(at(northBy(2)), 2);
      await pumpEventQueue();

      expect(capture.mode, LiveLocationMode.coarse);
    });

    clockedTest(
      'toggling a watch cannot force sends faster than five seconds',
      () async {
        await startSharing();

        for (var i = 0; i < 4; i++) {
          client.onToDeviceEvent.add(watch());
          client.onToDeviceEvent.add(watch(active: false));
        }
        client.onToDeviceEvent.add(watch());
        await pumpEventQueue();

        expect(
          positions().where((m) => m.devices.join() == '@bea:x/TABLET'),
          hasLength(1),
        );
      },
    );

    clockedTest('ignores watches it cannot trust or place', () async {
      await startSharing();

      for (final ignored in [
        watch(senderKey: null),
        watch(sender: '@eve:x', senderKey: 'curve-LAPTOP'),
        watch(shareId: 'another-share'),
        watch(roomId: '!other:x'),
      ]) {
        client.onToDeviceEvent.add(ignored);
      }
      await pumpEventQueue();

      expect(capture.mode, LiveLocationMode.coarse);
      expect(positions(), hasLength(1));
    });

    clockedTest('a removed member stops receiving at once', () async {
      await startSharing();
      final start = now;
      client.onToDeviceEvent.add(watch());
      await pumpEventQueue();

      await syncRoom(
        room,
        state: [User(UserId('@bea:x'), membership: 'ban', room: room)],
      );
      await pumpEventQueue();
      now = start.add(const Duration(minutes: 6));
      capture.fix(at(northBy(300)), 1);
      await pumpEventQueue();

      expect(positions().last.devices, ['@alex:x/PHONE']);
    });

    clockedTest(
      'someone this account blocked never receives or watches',
      () async {
        client.ignored.add('@bea:x');
        await startSharing();

        client.onToDeviceEvent.add(watch());
        await pumpEventQueue();

        expect(positions().single.devices, ['@alex:x/PHONE']);
        expect(capture.mode, LiveLocationMode.coarse);
      },
    );

    clockedTest(
      'sends nothing offline and the newest position once back',
      () async {
        await startSharing();
        final start = now;
        offline = true;

        now = start.add(const Duration(minutes: 5));
        capture.fix(at(northBy(300)), 1);
        now = start.add(const Duration(minutes: 6));
        capture.fix(at(northBy(600)), 2);
        await pumpEventQueue();
        expect(positions(), hasLength(1));
        expect(capture.released, [1, 2]);

        offline = false;
        sharing.onConnectivityRestored();
        await pumpEventQueue();

        expect(positions(), hasLength(2));
        expect(
          parseLivePosition(positions().last.content)?.position.geo
              .toUriString(),
          northBy(600).toUriString(),
        );
      },
    );

    group('what a failed send reports', () {
      late List<String> logs;

      setUp(() => logs = recordDebugPrints());

      Iterable<String> caught() =>
          logs.where((line) => line.startsWith('zuno/caught:'));

      clockedTest(
        'a position that does not go out is reported as the send',
        () async {
          client.sendError = Exception('unreachable');

          await startSharing();

          expect(caught(), [
            'zuno/caught: live location position send: _Exception',
          ]);
        },
      );

      clockedTest(
        'recipients that cannot be listed are reported as the round, not '
        'the send',
        () async {
          sharing.dispose();
          sharing = LiveLocationSharing(
            client: client,
            capture: capture,
            isOffline: () => offline,
            recipients: (_) async => throw StateError('no members'),
          );

          await startSharing();

          expect(caught(), [
            'zuno/caught: live location send round: StateError',
          ]);
        },
      );
    });

    clockedTest(
      'a failed send waits for its next turn, or for the connection',
      () async {
        await startSharing();
        final start = now;
        client.sendError = Exception('unreachable');

        now = start.add(const Duration(minutes: 5));
        capture.fix(at(northBy(10)), 1);
        await pumpEventQueue();
        now = start.add(const Duration(minutes: 5, seconds: 30));
        capture.fix(at(northBy(20)), 2);
        await pumpEventQueue();
        expect(positions(), hasLength(1));

        client.sendError = null;
        sharing.onConnectivityRestored();
        await pumpEventQueue();
        expect(positions(), hasLength(2));
      },
    );

    clockedTest(
      'keeps one send in flight and sends only the newest after it',
      () async {
        await startSharing();
        final start = now;
        client.holdSends = Completer();

        now = start.add(const Duration(minutes: 5));
        capture.fix(at(northBy(300)), 1);
        await pumpEventQueue();
        now = start.add(const Duration(minutes: 11));
        capture.fix(at(northBy(600)), 2);
        capture.fix(at(northBy(900)), 3);
        await pumpEventQueue();
        expect(capture.released, isEmpty);

        client.holdSends!.complete();
        client.holdSends = null;
        await pumpEventQueue();

        expect(
          positions()
              .skip(1)
              .map(
                (m) => parseLivePosition(m.content)?.position.geo.toUriString(),
              ),
          [northBy(300).toUriString(), northBy(900).toUriString()],
        );
        expect(capture.released, [1, 2, 3]);
      },
    );

    group('a device the last send could not reach', () {
      setUp(() => client.noOlmSession.add('TABLET'));

      Future<void> fixAfter(Duration elapsed, GeoUri geo, int seq) async {
        now = DateTime.utc(2026, 10, 7, 12).add(elapsed);
        capture.fix(at(geo), seq);
        await pumpEventQueue();
      }

      clockedTest('is skipped on the next round to everyone', () async {
        await startSharing();
        expect(positions().single.devices, ['@alex:x/PHONE', '@bea:x/TABLET']);

        await fixAfter(const Duration(minutes: 5), northBy(300), 1);

        expect(positions(), hasLength(2));
        expect(positions().last.devices, ['@alex:x/PHONE']);
      });

      clockedTest('is tried again after half an hour', () async {
        await startSharing();

        await fixAfter(const Duration(minutes: 25), northBy(300), 1);
        expect(positions().last.devices, ['@alex:x/PHONE']);

        await fixAfter(const Duration(minutes: 30), northBy(600), 2);
        expect(positions().last.devices, ['@alex:x/PHONE', '@bea:x/TABLET']);
      });

      clockedTest('is tried again once its owner\'s devices change', () async {
        await startSharing();

        client.onSync.add(
          SyncUpdate(
            nextBatch: 'batch',
            deviceLists: DeviceListsUpdate(changed: ['@bea:x']),
          ),
        );
        await pumpEventQueue();
        await fixAfter(const Duration(minutes: 5), northBy(300), 1);

        expect(positions().last.devices, ['@alex:x/PHONE', '@bea:x/TABLET']);
      });

      clockedTest('another user\'s device change keeps it skipped', () async {
        await startSharing();

        client.onSync.add(
          SyncUpdate(
            nextBatch: 'batch',
            deviceLists: DeviceListsUpdate(changed: ['@alex:x']),
          ),
        );
        await pumpEventQueue();
        await fixAfter(const Duration(minutes: 5), northBy(300), 1);

        expect(positions().last.devices, ['@alex:x/PHONE']);
      });

      clockedTest('gets positions at once when it starts watching', () async {
        await startSharing();
        client.noOlmSession.remove('TABLET');

        client.onToDeviceEvent.add(watch());
        await pumpEventQueue();
        expect(positions().last.devices, ['@bea:x/TABLET']);

        await fixAfter(const Duration(minutes: 5), northBy(300), 1);
        expect(positions().last.devices, ['@alex:x/PHONE', '@bea:x/TABLET']);
      });

      clockedTest(
        'a watch that was not Olm-encrypted proves nothing',
        () async {
          await startSharing();

          client.onToDeviceEvent.add(watch(senderKey: null));
          await pumpEventQueue();
          await fixAfter(const Duration(minutes: 5), northBy(300), 1);

          expect(positions().last.devices, ['@alex:x/PHONE']);
        },
      );
    });

    clockedTest('a clock moved back does not stall newer fixes', () async {
      await startSharing();
      final start = now;
      capture.fix(at(northBy(1)), 1);
      await pumpEventQueue();

      now = start.subtract(const Duration(minutes: 20));
      capture.fix(at(northBy(500)), 2);
      await pumpEventQueue();

      expect(
        parseLivePosition(positions().last.content)?.position.geo.toUriString(),
        northBy(500).toUriString(),
      );
    });
  });

  group('stopping', () {
    clockedTest(
      'clears the state before capture stops, then sends nothing',
      () async {
        await startSharing();

        await sharing.stop(room.id);
        capture.fix(at(northBy(500)), 1);
        await pumpEventQueue();

        expect(client.stateWrites.last.content, isEmpty);
        expect(capture.calls.last, 'stop');
        expect(sharing.shares.value, isEmpty);
        expect(sharing.needsSync.value, false);
        expect(positions(), hasLength(1));
        expect(liveShareStateOf(room, '@me:x'), isNull);
      },
    );

    clockedTest(
      'keeps capture running while the clear is still being written',
      () async {
        await startSharing();
        client.holdStateWrites = Completer();

        final stopping = sharing.stop(room.id);
        await pumpEventQueue();
        expect(capture.running, true);

        client.holdStateWrites!.complete();
        client.holdStateWrites = null;
        await stopping;
        expect(capture.running, false);
      },
    );

    clockedTest(
      'several shares run on one capture until the last stops',
      () async {
        final other = (await addRoom('!alex:x'))
          ..direct = true
          ..title = 'Alex';
        await startSharing();
        await startSharing(into: other);

        expect(capture.calls.where((c) => c == 'start'), hasLength(1));
        expect(capture.notice?.text, 'In 1 chat and 1 room');

        await sharing.stop(room.id);
        expect(capture.running, true);
        expect(capture.notice?.text, 'With Alex');

        await sharing.stop(RoomId('!alex:x'));
        expect(capture.running, false);
      },
    );

    clockedTest('a refused clear at the end is reported, not thrown', () {
      fakeAsync((async) {
        sharing.dispose();
        sharing = build();
        unawaited(
          sharing.start(room, LiveLocationDuration.quarterHour, at(here)),
        );
        async.flushMicrotasks();
        client.stateWriteError = MatrixException.fromJson({
          'errcode': 'M_FORBIDDEN',
          'error': 'no',
        });
        final printed = recordDebugPrints();

        async.elapse(const Duration(minutes: 15));

        expect(sharing.shares.value, isEmpty);
        expect(
          printed,
          contains(startsWith('zuno/caught: live location stop:')),
        );
      });
    });

    clockedTest('ends when its time is up', () {
      fakeAsync((async) {
        sharing.dispose();
        sharing = build();
        unawaited(
          sharing.start(room, LiveLocationDuration.quarterHour, at(here)),
        );
        async.flushMicrotasks();
        expect(sharing.shares.value, hasLength(1));

        async.elapse(const Duration(minutes: 15));

        expect(sharing.shares.value, isEmpty);
        expect(client.stateWrites.last.content, isEmpty);
      });
    });

    clockedTest('ends by the wall clock even when its timer is late', () async {
      await startSharing(duration: LiveLocationDuration.quarterHour);

      now = now.add(const Duration(minutes: 16));
      capture.fix(at(northBy(300)), 1);
      await pumpEventQueue();

      expect(sharing.shares.value, isEmpty);
      expect(positions(), hasLength(1));
      expect(client.stateWrites.last.content, isEmpty);
    });

    clockedTest(
      'ends without writing when the server shows it replaced',
      () async {
        await startSharing();
        final writes = client.stateWrites.length;
        client.serverState['!family:x'] = {
          'share_id': 'newer',
          'device_id': 'LAPTOP',
          'ends_ts': now.add(const Duration(hours: 1)).millisecondsSinceEpoch,
        };

        sync(roomId: '!family:x', timeline: [ownStateEvent({})]);
        await pumpEventQueue();

        expect(sharing.shares.value, isEmpty);
        expect(client.stateWrites, hasLength(writes));
      },
    );

    clockedTest(
      'keeps going when a late echo is older than the server state',
      () async {
        await startSharing();

        sync(
          roomId: '!family:x',
          timeline: [ownStateEvent({}, id: r'$older')],
        );
        await pumpEventQueue();

        expect(client.serverStateReads, ['!family:x']);
        expect(sharing.shares.value, hasLength(1));
      },
    );

    clockedTest(
      'ends without writing once this account left the room',
      () async {
        await startSharing();
        final writes = client.stateWrites.length;

        await syncRoom(room, membership: Membership.leave);
        await pumpEventQueue();

        expect(sharing.shares.value, isEmpty);
        expect(client.stateWrites, hasLength(writes));
      },
    );

    MatrixEvent redaction(String redacts) => MatrixEvent(
      type: EventTypes.Redaction,
      senderId: UserId('@me:x'),
      eventId: EventId(r'$redaction'),
      originServerTs: now,
      redacts: EventId(redacts),
      content: const {},
    );

    clockedTest('stops when its start message is deleted', () async {
      await startSharing();

      sync(roomId: '!family:x', timeline: [redaction(r'$start-!family:x')]);
      await pumpEventQueue();

      expect(sharing.shares.value, isEmpty);
      expect(client.stateWrites.last.content, isEmpty);
    });

    clockedTest(
      'a resent start message also stops the share when deleted',
      () async {
        room.sendFails = true;
        await startSharing();
        client.onTimelineEvent.add(
          Event(
            type: EventTypes.Message,
            senderId: UserId('@me:x'),
            eventId: EventId(r'$resent'),
            originServerTs: now,
            content: room.sent.single,
            room: room,
          ),
        );
        await pumpEventQueue();

        sync(roomId: '!family:x', timeline: [redaction(r'$resent')]);
        await pumpEventQueue();

        expect(sharing.shares.value, isEmpty);
      },
    );

    clockedTest('stops every share when location is lost', () async {
      await startSharing();
      final lost = sharing.captureLost.first;

      capture.lose(LiveCaptureFailure.denied);
      await pumpEventQueue();

      expect(await lost, LiveCaptureFailure.denied);
      expect(sharing.shares.value, isEmpty);
      expect(client.stateWrites.last.content, isEmpty);
    });

    clockedTest('a capture that ended on its own stops quietly', () async {
      await startSharing();
      var reported = false;
      final subscription = sharing.captureLost.listen((_) => reported = true);

      capture.lose(LiveCaptureFailure.ended);
      await pumpEventQueue();

      expect(sharing.shares.value, isEmpty);
      expect(reported, false);
      await subscription.cancel();
    });

    clockedTest('stops every share from the notification', () async {
      await startSharing();

      capture.requestStop();
      await pumpEventQueue();

      expect(sharing.shares.value, isEmpty);
      expect(client.stateWrites.last.content, isEmpty);
    });

    clockedTest(
      'a refused clear is passed on, and capture still stops',
      () async {
        await startSharing();
        client.stateWriteError = MatrixException.fromJson({
          'errcode': 'M_FORBIDDEN',
          'error': 'no',
        });

        await expectLater(
          sharing.stop(room.id),
          throwsA(isA<MatrixException>()),
        );

        expect(sharing.shares.value, isEmpty);
        expect(capture.running, false);
      },
    );

    clockedTest(
      'a refused clear after location is lost is reported, not thrown',
      () async {
        await startSharing();
        client.stateWriteError = MatrixException.fromJson({
          'errcode': 'M_FORBIDDEN',
          'error': 'no',
        });

        final reports = await reportsDuring(() async {
          capture.lose(LiveCaptureFailure.denied);
          await pumpEventQueue();
        });

        expect(reports, ['live location stop']);
        expect(sharing.shares.value, isEmpty);
        expect(capture.running, false);
      },
    );

    clockedTest('stopping everything is bounded when the server hangs', () {
      fakeAsync((async) {
        sharing.dispose();
        sharing = build();
        unawaited(sharing.start(room, LiveLocationDuration.hour, at(here)));
        async.flushMicrotasks();
        client.holdStateWrites = Completer();
        var done = false;

        unawaited(
          sharing
              .stopAll(within: const Duration(seconds: 5))
              .then((_) => done = true),
        );
        async.elapse(const Duration(seconds: 6));

        expect(done, true);
        expect(sharing.shares.value, isEmpty);
        expect(capture.running, false);
      });
    });
  });

  group('stopping from here', () {
    clockedTest('stops this device\'s share', () async {
      await startSharing();

      await sharing.stopIn(room.id);

      expect(sharing.shares.value, isEmpty);
      expect(client.stateWrites.last.content, isEmpty);
    });

    clockedTest('ends a share this account runs on another device', () async {
      await ownShareFrom('LAPTOP', shareId: 'elsewhere');

      await sharing.stopIn(room.id);

      expect(client.stateWrites.single.content, isEmpty);
      expect(liveShareStateOf(room, '@me:x'), isNull);
    });
  });

  group('before its start message is deleted', () {
    Event startMessage({String sender = '@me:x', String? shareId}) => Event(
      type: EventTypes.Message,
      senderId: UserId(sender),
      eventId: EventId(r'$start'),
      originServerTs: now,
      content: liveLocationStartContent(
        shareId: shareId ?? sharing.shares.value.single.shareId,
        endsAt: now.add(const Duration(hours: 1)),
        duration: LiveLocationDuration.hour,
      ),
      room: room,
    );

    clockedTest('stops this device\'s share', () async {
      await startSharing();

      await sharing.stopShareStartedBy(startMessage());

      expect(sharing.shares.value, isEmpty);
      expect(client.stateWrites.last.content, isEmpty);
    });

    clockedTest('ends the share this account runs on another device', () async {
      await ownShareFrom('LAPTOP', shareId: 'elsewhere');

      await sharing.stopShareStartedBy(startMessage(shareId: 'elsewhere'));

      expect(client.stateWrites.single.content, isEmpty);
    });

    clockedTest('someone else\'s start message stops nothing', () async {
      await startSharing();
      final writes = client.stateWrites.length;

      await sharing.stopShareStartedBy(startMessage(sender: '@alex:x'));

      expect(sharing.shares.value, hasLength(1));
      expect(client.stateWrites, hasLength(writes));
    });

    clockedTest('an older start message of mine stops nothing', () async {
      await startSharing();
      final writes = client.stateWrites.length;

      await sharing.stopShareStartedBy(startMessage(shareId: 'older'));

      expect(sharing.shares.value, hasLength(1));
      expect(client.stateWrites, hasLength(writes));
    });
  });

  group('leftovers from an earlier run', () {
    clockedTest('an open share naming this device is cleared once', () async {
      sharing.dispose();
      await ownShareFrom('MINE');

      sharing = build();
      await pumpEventQueue();
      sync();
      await pumpEventQueue();

      expect(client.stateWrites, hasLength(1));
      expect(client.stateWrites.single.content, isEmpty);
    });

    clockedTest('an expired leftover is left alone', () async {
      sharing.dispose();
      await ownShareFrom('MINE', lasting: const Duration(minutes: -1));

      sharing = build();
      await pumpEventQueue();

      expect(client.stateWrites, isEmpty);
    });

    clockedTest(
      'a refused clear is not retried until permissions change',
      () async {
        sharing.dispose();
        await ownShareFrom('MINE');
        client.stateWriteError = MatrixException.fromJson({
          'errcode': 'M_FORBIDDEN',
          'error': 'no',
        });

        sharing = build();
        await pumpEventQueue();
        now = now.add(const Duration(minutes: 2));
        sync();
        await pumpEventQueue();
        expect(client.serverStateReads, hasLength(1));

        now = now.add(const Duration(minutes: 2));
        await syncRoom(
          room,
          state: [
            Event(
              type: EventTypes.RoomPowerLevels,
              stateKey: '',
              senderId: UserId('@admin:x'),
              eventId: EventId(r'$power'),
              originServerTs: now,
              content: const {},
              room: room,
            ),
          ],
        );
        await pumpEventQueue();
        expect(client.serverStateReads, hasLength(2));
      },
    );

    clockedTest('a share from another of my devices is left alone', () async {
      sharing.dispose();
      await ownShareFrom('LAPTOP');

      sharing = build();
      await pumpEventQueue();

      expect(client.stateWrites, isEmpty);
    });

    clockedTest(
      'after rejoining, a share left over from before is cleared',
      () async {
        await ownShareFrom('LAPTOP');

        sync(
          roomId: '!family:x',
          timeline: [
            MatrixEvent(
              type: EventTypes.RoomMember,
              stateKey: '@me:x',
              senderId: UserId('@me:x'),
              eventId: EventId(r'$rejoin'),
              originServerTs: now,
              content: const {'membership': 'join'},
              unsigned: const {
                'prev_content': {'membership': 'leave'},
              },
            ),
          ],
        );
        await pumpEventQueue();

        expect(client.stateWrites.single.content, isEmpty);
      },
    );

    clockedTest(
      'a profile change while joined is not taken for a rejoin',
      () async {
        await ownShareFrom('LAPTOP');

        sync(
          roomId: '!family:x',
          timeline: [
            MatrixEvent(
              type: EventTypes.RoomMember,
              stateKey: '@me:x',
              senderId: UserId('@me:x'),
              eventId: EventId(r'$rename'),
              originServerTs: now,
              content: const {'membership': 'join', 'displayname': 'Me'},
              unsigned: const {
                'prev_content': {'membership': 'join'},
              },
            ),
          ],
        );
        await pumpEventQueue();

        expect(client.stateWrites, isEmpty);
      },
    );
  });

  group('notice', () {
    clockedTest('at Nothing counts the chat instead of naming it', () async {
      preview = NotificationPreview.nothing;

      await startSharing();

      expect(capture.notice?.text, 'In 1 room');
      expect(capture.notice?.roomId, '!family:x');
    });

    clockedTest(
      'choosing Nothing while sharing takes the name off, and going back '
      'puts it on again',
      () async {
        await startSharing();
        expect(capture.notice?.text, 'In Family');

        preview = NotificationPreview.nothing;
        await sharing.refreshNotice();
        expect(capture.notice?.text, 'In 1 room');

        preview = NotificationPreview.nameOnly;
        await sharing.refreshNotice();
        expect(capture.notice?.text, 'In Family');
      },
    );

    clockedTest('a refresh with nothing shared starts nothing', () async {
      preview = NotificationPreview.nothing;

      await sharing.refreshNotice();

      expect(capture.running, isFalse);
      expect(capture.notice, isNull);
    });

    clockedTest(
      'without chat names, a single chat is counted like several',
      () async {
        final alex = (await addRoom('!alex:x'))
          ..direct = true
          ..title = 'Alex';
        final ends = now.add(const Duration(hours: 1));

        expect(
          liveLocationNotice(englishLocalizations, [
            (room: alex, endsAt: ends),
          ], namesChats: false).text,
          'In 1 chat',
        );
      },
    );

    clockedTest('names the chat, the room, or counts them', () async {
      final alex = (await addRoom('!alex:x'))
        ..direct = true
        ..title = 'Alex';
      final bea = (await addRoom('!bea:x'))
        ..direct = true
        ..title = 'Bea';
      final ends = now.add(const Duration(hours: 1));
      final later = now.add(const Duration(hours: 2));

      final chat = liveLocationNotice(englishLocalizations, [
        (room: alex, endsAt: ends),
      ]);
      expect(chat.title, 'Sharing live location');
      expect(chat.text, 'With Alex');
      expect(chat.roomId, '!alex:x');
      expect(chat.endsAt, ends);

      expect(
        liveLocationNotice(englishLocalizations, [
          (room: room, endsAt: ends),
        ]).text,
        'In Family',
      );

      final several = liveLocationNotice(englishLocalizations, [
        (room: alex, endsAt: ends),
        (room: bea, endsAt: later),
        (room: room, endsAt: ends),
      ]);
      expect(several.text, 'In 2 chats and 1 room');
      expect(several.roomId, isNull);
      expect(several.endsAt, later);

      final oneEach = liveLocationNotice(englishLocalizations, [
        (room: alex, endsAt: ends),
        (room: room, endsAt: ends),
      ]);
      expect(oneEach.text, 'In 1 chat and 1 room');
      expect(
        liveLocationNotice(englishLocalizations, [
          (room: alex, endsAt: ends),
          (room: bea, endsAt: ends),
        ]).text,
        'In 2 chats',
      );
      final other = (await addRoom('!other:x'))..title = 'Other';
      expect(
        liveLocationNotice(englishLocalizations, [
          (room: room, endsAt: ends),
          (room: other, endsAt: ends),
        ]).text,
        'In 2 rooms',
      );
    });
  });

  group('who may receive', () {
    clockedTest(
      'joined, trusted, not blocked, and never this device',
      () async {
        setSelfSignedTestDevices(client, '@me:x', ['MINE', 'LAPTOP']);
        setTestDevices(client, '@carl:x', {'UNSIGNED': null});
        await syncRoom(
          room,
          state: [
            User(UserId('@carl:x'), membership: 'join', room: room),
            User(UserId('@eve:x'), membership: 'invite', room: room),
          ],
        );
        client.ignored.add('@bea:x');
        final ignored = client.ignoredUsers.toSet();

        bool peer(String userId, String deviceId) => isLiveLocationPeer(
          room,
          client.userDeviceKeys[userId]!.deviceKeys[deviceId]!,
          ignored: ignored,
        );

        expect(peer('@me:x', 'LAPTOP'), true);
        expect(peer('@alex:x', 'PHONE'), true);
        expect(peer('@me:x', 'MINE'), false);
        expect(peer('@bea:x', 'TABLET'), false);
        expect(peer('@carl:x', 'UNSIGNED'), false);
        expect(peer('@eve:x', 'LAPTOP'), false);
      },
    );

    clockedTest('a member whose membership is not loaded is not a peer', () {
      expect(
        isLiveLocationPeer(
          room,
          client.userDeviceKeys['@eve:x']!.deviceKeys['LAPTOP']!,
          ignored: const {},
        ),
        false,
      );
    });

    clockedTest('an unencrypted room cannot share live location', () {
      final open = _UnencryptedRoom(id: RoomId('!open:x'), client: client);

      expect(
        liveLocationAvailability(open, sharingHere: false),
        LiveLocationAvailability.unavailable,
      );
    });
  });
}

class _UnencryptedRoom extends LiveLocationTestRoom {
  _UnencryptedRoom({required super.id, required super.client});

  @override
  bool get encrypted => false;
}
