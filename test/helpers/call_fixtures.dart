import 'dart:typed_data';

import 'package:matrix/matrix.dart' show UserId;
import 'package:zuno/core/calls/call_engine.dart';
import 'package:zuno/core/calls/models/voip_participant_id.dart';

const ann = VoipParticipantId(
  userId: UserId('@ann:example.org'),
  deviceId: 'ANN',
);
const bob = VoipParticipantId(
  userId: UserId('@bob:example.org'),
  deviceId: 'BOB',
);

Uint8List keyBytes() => Uint8List.fromList(List<int>.generate(32, (i) => i));

Future<void> keyEveryone(CallEngine engine) async {
  await engine.setOwnKey(1, keyBytes());
  await engine.sendWithSlot(1);
  for (final peer in const [ann, bob]) {
    await engine.setPeerKey(peer, 1, keyBytes());
  }
}

Future<void> joinWithLocalMedia(CallEngine engine) async {
  await Future.wait([
    engine.startLocalMedia(),
    engine.join(),
  ], eagerError: true);
}
