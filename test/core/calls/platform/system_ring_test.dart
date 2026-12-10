import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' show RoomId;
import 'package:zuno/core/calls/platform/system_ring.dart';

void main() {
  const roomId = RoomId('!room:example.org');
  final ring = SystemRing.instance;

  test('silencing marks the call that rings', () {
    ring.set(roomId: roomId, callId: 'call1');

    ring.silence('call1');

    expect(ring.silenced.value, isTrue);
  });

  test('silencing another call leaves the ring loud', () {
    ring.set(roomId: roomId, callId: 'call1');

    ring.silence('call2');

    expect(ring.silenced.value, isFalse);
  });

  test('a silence ends with its ring', () {
    ring.set(roomId: roomId, callId: 'call1');
    ring.silence('call1');

    ring.clear('call1');

    expect(ring.silenced.value, isFalse);
  });

  test('a new ring starts loud', () {
    ring.set(roomId: roomId, callId: 'call1');
    ring.silence('call1');

    ring.set(roomId: roomId, callId: 'call2');

    expect(ring.silenced.value, isFalse);
  });

  test('setting the same ring again keeps it silenced', () {
    ring.set(roomId: roomId, callId: 'call1');
    ring.silence('call1');

    ring.set(roomId: roomId, callId: 'call1');

    expect(ring.silenced.value, isTrue);
  });
}
