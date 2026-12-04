import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';

import 'package:zuno/core/location/geo_uri.dart';
import 'package:zuno/core/location/live_location_protocol.dart';
import 'package:zuno/core/location/live_location_viewing.dart';

import '../../helpers/fake_device_keys.dart';
import '../../helpers/fake_live_location.dart';
import '../../helpers/fake_matrix.dart';
import '../../helpers/hybrid_fake_async.dart';
import '../../helpers/test_clock.dart';

class _ViewingClient extends LiveLocationTestClient {
  final keyQueries = <Set<String>>[];

  @override
  Future<void> updateUserDeviceKeys({Set<String>? additionalUsers}) async {
    keyQueries.add(additionalUsers ?? const {});
  }
}

class _EncryptedRoom extends Room {
  _EncryptedRoom({required super.id, required super.client});

  bool isEncrypted = true;

  @override
  bool get encrypted => isEncrypted;
}

void main() {
  const here = GeoUri(latitude: 52.5, longitude: 13.4, uncertaintyMeters: 8);
  late _ViewingClient client;
  late _EncryptedRoom room;
  late DateTime now;
  late bool offline;
  late LiveLocationViewing viewing;
  final testClock = Clock(() => now);

  final clockedTest = testsOnClock(() => now);

  LiveLocationViewing build() =>
      LiveLocationViewing(client: client, isOffline: () => offline);

  setUp(() async {
    client = _ViewingClient();
    room = _EncryptedRoom(id: RoomId('!family:x'), client: client)
      ..partial = false;
    now = DateTime.utc(2026, 10, 7, 12);
    await syncRoom(
      room,
      state: [
        for (final userId in ['@me:x', '@alex:x', '@bea:x', '@carl:x'])
          User(UserId(userId), membership: 'join', room: room),
      ],
    );
    offline = false;
    setSelfSignedTestDevices(client, '@alex:x', ['PHONE']);
    setSelfSignedTestDevices(client, '@bea:x', ['TABLET']);
    setSelfSignedTestDevices(client, '@me:x', ['MINE', 'LAPTOP']);
    viewing = withClock(testClock, build);
  });

  tearDown(() => viewing.dispose());

  Future<void> share(
    String userId, {
    String shareId = 'share1',
    String deviceId = 'PHONE',
    Duration lasting = const Duration(hours: 1),
  }) => syncRoom(
    room,
    state: [
      Event(
        type: liveLocationStateType,
        stateKey: userId,
        senderId: UserId(userId),
        eventId: EventId('\$state-$userId-$shareId'),
        originServerTs: now,
        content: LiveShareState(
          shareId: shareId,
          deviceId: deviceId,
          endsAt: now.add(lasting),
        ).toContent(),
        room: room,
      ),
    ],
  );

  Future<void> member(String userId, String membership) => syncRoom(
    room,
    state: [User(UserId(userId), membership: membership, room: room)],
  );

  ToDeviceEvent position({
    String sender = '@alex:x',
    String? senderKey = 'curve-PHONE',
    String roomId = '!family:x',
    String shareId = 'share1',
    GeoUri geo = here,
    DateTime? at,
  }) => ToDeviceEvent(
    sender: UserId(sender),
    type: liveLocationPositionType,
    content: livePositionContent(
      roomId: roomId,
      shareId: shareId,
      position: LivePosition(geo: geo, at: at ?? now),
    ),
    encryptedContent: senderKey == null ? null : {'sender_key': senderKey},
  );

  Future<void> deliver(ToDeviceEvent event) async {
    client.onToDeviceEvent.add(event);
    await pumpEventQueue();
  }

  void sync() => client.onSync.add(SyncUpdate(nextBatch: 'next'));

  List<LiveToDeviceSend> watches() =>
      client.toDevice.where((m) => m.type == liveLocationWatchType).toList();

  group('positions', () {
    clockedTest('a trusted position for a live share shows', () async {
      await share('@alex:x');
      final changed = viewing.changedRooms.first;

      await deliver(position());

      expect(await changed, '!family:x');
      final view = viewing.sharesIn(room).single;
      expect(view.userId, '@alex:x');
      expect(view.position?.geo, here);
      expect(view.statusAt(now), LiveShareStatus.live);
      expect(view.fromThisDevice, false);
    });

    clockedTest('ignores positions it cannot trust or place', () async {
      await share('@alex:x');
      setSelfSignedTestDevices(client, '@alex:x', ['PHONE', 'WATCH']);

      for (final ignored in [
        position(senderKey: null),
        position(senderKey: 'curve-UNKNOWN'),
        position(senderKey: 'curve-WATCH'),
        position(shareId: 'other'),
        position(roomId: '!elsewhere:x'),
        position(at: now.add(const Duration(minutes: 6))),
      ]) {
        await deliver(ignored);
      }

      expect(viewing.sharesIn(room).single.position, isNull);
    });

    clockedTest(
      'a newer position replaces an older one, never the reverse',
      () async {
        await share('@alex:x');
        final later = now.add(const Duration(seconds: 30));
        const moved = GeoUri(latitude: 52.51, longitude: 13.4);

        await deliver(position(geo: moved, at: later));
        await deliver(position(at: now));

        expect(viewing.sharesIn(room).single.position?.geo, moved);
      },
    );

    clockedTest(
      'a position that beats its state is shown once the state lands',
      () async {
        await deliver(position());
        expect(viewing.sharesIn(room), isEmpty);

        await share('@alex:x');
        await pumpEventQueue();

        expect(viewing.sharesIn(room).single.position?.geo, here);
      },
    );

    clockedTest('a held position is dropped after a minute', () async {
      await deliver(position());

      now = now.add(const Duration(seconds: 61));
      sync();
      await pumpEventQueue();
      await share('@alex:x');
      await pumpEventQueue();

      expect(viewing.sharesIn(room).single.position, isNull);
    });
  });

  group('the share a start message describes', () {
    LiveShareView view(String userId, String shareId) => LiveShareView(
      userId: UserId(userId),
      shareId: shareId,
      deviceId: 'PHONE',
      endsAt: now.add(const Duration(hours: 1)),
      position: null,
      fromThisDevice: false,
    );

    Event start(String senderId, {String shareId = 'share1'}) => Event(
      type: EventTypes.Message,
      senderId: UserId(senderId),
      eventId: EventId('\$start-$senderId'),
      originServerTs: now,
      content: liveLocationStartContent(
        shareId: shareId,
        endsAt: now.add(const Duration(hours: 1)),
        duration: LiveLocationDuration.hour,
      ),
      room: room,
    );

    clockedTest('is the sender\'s share with the same id', () {
      final alex = view('@alex:x', 'share1');

      expect(
        liveShareStartedBy([view('@bea:x', 'share1'), alex], start('@alex:x')),
        alex,
      );
    });

    clockedTest('is none once the sender moved on to a newer share', () {
      expect(
        liveShareStartedBy([view('@alex:x', 'newer')], start('@alex:x')),
        isNull,
      );
    });

    clockedTest('is none for a message that starts nothing', () {
      final text = Event(
        type: EventTypes.Message,
        senderId: UserId('@alex:x'),
        eventId: EventId(r'$text'),
        originServerTs: now,
        content: {'msgtype': MessageTypes.Text, 'body': 'hello'},
        room: room,
      );

      expect(liveShareStartedBy([view('@alex:x', 'share1')], text), isNull);
    });
  });

  group('status', () {
    clockedTest(
      'waits, goes live, then reads as not updating after 15 minutes',
      () async {
        await share('@alex:x');
        expect(
          viewing.sharesIn(room).single.statusAt(now),
          LiveShareStatus.waiting,
        );

        await deliver(position());
        final view = viewing.sharesIn(room).single;

        expect(
          view.statusAt(now.add(const Duration(minutes: 15))),
          LiveShareStatus.live,
        );
        expect(
          view.statusAt(now.add(const Duration(minutes: 15, seconds: 1))),
          LiveShareStatus.notUpdating,
        );
      },
    );

    clockedTest('a share is over at its end time', () async {
      await share('@alex:x', lasting: const Duration(minutes: 15));

      now = now.add(const Duration(minutes: 15));

      expect(viewing.sharesIn(room), isEmpty);
    });

    clockedTest(
      'a share is over once its sender left, and its position goes',
      () async {
        await share('@alex:x');
        await deliver(position());

        await member('@alex:x', 'leave');
        await pumpEventQueue();

        expect(viewing.sharesIn(room), isEmpty);
        await member('@alex:x', 'join');
        expect(viewing.sharesIn(room).single.position, isNull);
      },
    );

    clockedTest('a share is over once its device is gone', () async {
      await share('@alex:x');
      setSelfSignedTestDevices(client, '@alex:x', ['NEWPHONE']);

      expect(viewing.sharesIn(room), isEmpty);
    });

    clockedTest('an unencrypted room shows no live shares', () async {
      await share('@alex:x');
      room.isEncrypted = false;

      expect(viewing.sharesIn(room), isEmpty);
    });

    clockedTest(
      'a sharer whose membership is not loaded yet is not shown',
      () async {
        setSelfSignedTestDevices(client, '@dan:x', ['PHONE']);
        await share('@dan:x');

        expect(viewing.sharesIn(room), isEmpty);
      },
    );

    clockedTest(
      'someone this account blocked is neither shown nor watched',
      () async {
        await share('@alex:x');
        client.ignored.add('@alex:x');
        await deliver(position());

        expect(viewing.sharesIn(room), isEmpty);
        final handle = viewing.watch(room.id);
        await pumpEventQueue();
        expect(watches(), isEmpty);
        handle.close();
      },
    );

    clockedTest(
      'malformed or out-of-range state never breaks the room',
      () async {
        await syncRoom(
          room,
          state: [
            Event(
              type: liveLocationStateType,
              stateKey: '@carl:x',
              senderId: UserId('@carl:x'),
              eventId: EventId(r'$huge'),
              originServerTs: now,
              content: const {'ends_ts': 9000000000000000},
              room: room,
            ),
          ],
        );
        await share('@alex:x');

        expect(viewing.sharesIn(room).map((view) => view.userId), ['@alex:x']);
        expect(() => viewing.watch(room.id).close(), returnsNormally);
      },
    );

    clockedTest('a waiting share leaves at its end time without any sync', () {
      fakeAsync((async) {
        viewing.dispose();
        viewing = build();
        async.waitFor(share('@alex:x', lasting: const Duration(minutes: 15)));
        expect(viewing.sharesIn(room), hasLength(1));
        final changed = <String>[];
        viewing.changedRooms.listen(changed.add);

        async.elapse(const Duration(minutes: 15));

        expect(changed, contains('!family:x'));
        expect(viewing.sharesIn(room), isEmpty);
      });
    });

    clockedTest(
      'a device found gone after the key refresh ends its share',
      () async {
        await share('@alex:x');
        await deliver(position());
        final changed = <String>[];
        final subscription = viewing.changedRooms.listen(changed.add);

        client.onSync.add(
          SyncUpdate(
            nextBatch: 'n',
            deviceLists: DeviceListsUpdate(changed: ['@alex:x']),
          ),
        );
        setSelfSignedTestDevices(client, '@alex:x', ['NEWPHONE']);
        client.onSyncStatus.add(SyncStatusUpdate(SyncStatus.finished));
        await pumpEventQueue();

        expect(changed, contains('!family:x'));
        expect(viewing.sharesIn(room), isEmpty);
        await subscription.cancel();
      },
    );

    clockedTest('a cleared share is over and its position goes', () async {
      await share('@alex:x');
      await deliver(position());

      await syncRoom(
        room,
        state: [
          Event(
            type: liveLocationStateType,
            stateKey: '@alex:x',
            senderId: UserId('@alex:x'),
            eventId: EventId(r'$cleared'),
            originServerTs: now,
            content: const {},
            room: room,
          ),
        ],
      );
      await pumpEventQueue();
      await share('@alex:x');

      expect(viewing.sharesIn(room).single.position, isNull);
    });

    clockedTest('this device\'s own share is marked as such', () async {
      await share('@me:x', deviceId: 'MINE');
      await share('@alex:x');

      final views = viewing.sharesIn(room);

      expect(
        {for (final view in views) view.userId: view.fromThisDevice},
        {'@me:x': true, '@alex:x': false},
      );
    });
  });

  group('refreshing once watching begins', () {
    LiveShareView alex() => viewing.sharesIn(room).single;

    clockedTest('a stale share reads as updating', () async {
      await share('@alex:x');
      await deliver(position(at: now.subtract(const Duration(minutes: 4))));
      expect(alex().refreshingAt(now), isFalse);

      final handle = viewing.watch(room.id);
      await pumpEventQueue();

      expect(alex().refreshingAt(now), isTrue);
      handle.close();
    });

    clockedTest('a fresh share does not', () async {
      await share('@alex:x');
      await deliver(position(at: now.subtract(const Duration(seconds: 20))));

      final handle = viewing.watch(room.id);
      await pumpEventQueue();

      expect(alex().refreshingAt(now), isFalse);
      handle.close();
    });

    clockedTest(
      'a stale fix arriving after watching began reads as updating too',
      () async {
        await share('@alex:x');
        final handle = viewing.watch(room.id);
        await pumpEventQueue();

        await deliver(position(at: now.subtract(const Duration(minutes: 3))));

        expect(alex().refreshingAt(now), isTrue);
        handle.close();
      },
    );

    clockedTest(
      'the first fresh fix ends it, a resend of the stale one does not',
      () async {
        await share('@alex:x');
        final stale = now.subtract(const Duration(minutes: 4));
        await deliver(position(at: stale));
        final handle = viewing.watch(room.id);
        await pumpEventQueue();

        await deliver(position(at: stale));
        expect(alex().refreshingAt(now), isTrue);

        await deliver(position(at: now));
        expect(alex().refreshingAt(now), isFalse);
        handle.close();
      },
    );

    clockedTest('gives up after two minutes without a fresh fix', () async {
      await share('@alex:x');
      await deliver(position(at: now.subtract(const Duration(minutes: 4))));
      final handle = viewing.watch(room.id);
      await pumpEventQueue();

      expect(
        alex().refreshingAt(now.add(const Duration(seconds: 119))),
        isTrue,
      );
      expect(alex().refreshingAt(now.add(const Duration(minutes: 2))), isFalse);
      handle.close();
    });

    clockedTest(
      'once updated, a watched share ageing again does not',
      () async {
        await share('@alex:x');
        final handle = viewing.watch(room.id);
        await pumpEventQueue();
        await deliver(position());

        now = now.add(const Duration(minutes: 1, seconds: 30));

        expect(alex().refreshingAt(now), isFalse);
        handle.close();
      },
    );

    clockedTest('ends with the watch', () async {
      await share('@alex:x');
      await deliver(position(at: now.subtract(const Duration(minutes: 4))));
      final handle = viewing.watch(room.id);
      await pumpEventQueue();

      handle.close();

      expect(alex().refreshingAt(now), isFalse);
    });

    clockedTest('a watch that fails to send leaves nothing updating', () async {
      await share('@carl:x', deviceId: 'DESK');

      final handle = viewing.watch(room.id);
      await pumpEventQueue();

      expect(viewing.sharesIn(room).single.refreshingSince, isNull);
      handle.close();
    });

    clockedTest(
      'nothing reads as updating while the watch cannot go out',
      () async {
        await share('@alex:x');
        await deliver(position(at: now.subtract(const Duration(minutes: 4))));
        offline = true;

        final handle = viewing.watch(room.id);
        await pumpEventQueue();

        expect(alex().refreshingAt(now), isFalse);
        handle.close();
      },
    );

    clockedTest(
      'nothing reads as updating when the watch reached no one',
      () async {
        await share('@alex:x');
        await deliver(position(at: now.subtract(const Duration(minutes: 4))));
        client.noOlmSession.add('PHONE');

        final handle = viewing.watch(room.id);
        await pumpEventQueue();

        expect(watches(), hasLength(1));
        expect(alex().refreshingAt(now), isFalse);
        handle.close();
      },
    );

    clockedTest('a watch that reached no one is tried again on renewal', () {
      fakeAsync((async) {
        viewing.dispose();
        viewing = build();
        async.waitFor(share('@alex:x'));
        client.noOlmSession.add('PHONE');
        final handle = viewing.watch(room.id);
        async.flushMicrotasks();

        client.noOlmSession.remove('PHONE');
        async.elapse(const Duration(seconds: 60));

        expect(watches(), hasLength(2));
        expect(viewing.sharesIn(room).single.refreshingSince, isNotNull);
        handle.close();
        async.flushMicrotasks();
      });
    });
  });

  group('watching', () {
    clockedTest(
      'signals the sharing device on open, renews, and ends on close',
      () {
        fakeAsync((async) {
          viewing.dispose();
          viewing = build();
          async.waitFor(share('@alex:x'));
          async.waitFor(share('@me:x', deviceId: 'MINE'));

          final handle = viewing.watch(room.id);
          async.flushMicrotasks();
          expect(watches().single.devices, ['@alex:x/PHONE']);
          expect(parseLiveWatch(watches().single.content), (
            roomId: '!family:x',
            shareId: 'share1',
            active: true,
          ));

          async.elapse(const Duration(seconds: 60));
          expect(watches(), hasLength(2));

          handle.close();
          async.flushMicrotasks();
          expect(parseLiveWatch(watches().last.content)?.active, false);

          async.elapse(const Duration(minutes: 5));
          expect(watches(), hasLength(3));
        });
      },
    );

    clockedTest('two handles on a room share one watch', () async {
      await share('@alex:x');

      final first = viewing.watch(room.id);
      final second = viewing.watch(room.id);
      await pumpEventQueue();
      first.close();
      await pumpEventQueue();

      expect(watches(), hasLength(1));
      second.close();
      await pumpEventQueue();
      expect(parseLiveWatch(watches().last.content)?.active, false);
    });

    clockedTest('covers a share that appears while watching', () async {
      final handle = viewing.watch(room.id);
      await pumpEventQueue();
      expect(watches(), isEmpty);

      await share('@bea:x', deviceId: 'TABLET');
      await pumpEventQueue();

      expect(watches().single.devices, ['@bea:x/TABLET']);
      handle.close();
    });

    clockedTest('sends nothing offline and signals once back', () async {
      await share('@alex:x');
      offline = true;

      final handle = viewing.watch(room.id);
      await pumpEventQueue();
      expect(watches(), isEmpty);

      offline = false;
      viewing.onConnectivityRestored();
      await pumpEventQueue();
      expect(watches(), hasLength(1));
      handle.close();
    });

    clockedTest(
      'fetches the sharing device\'s keys when they are not known yet',
      () async {
        await share('@carl:x', deviceId: 'DESK');

        final handle = viewing.watch(room.id);
        await pumpEventQueue();

        expect(client.keyQueries, [
          {'@carl:x'},
        ]);
        expect(watches(), isEmpty);
        handle.close();
      },
    );
  });
}
