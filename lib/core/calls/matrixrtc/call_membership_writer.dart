import 'dart:async';

import 'package:matrix/matrix.dart';

import '../../errors/caught_errors.dart';
import 'call_member_state.dart';

const _writeHold = Duration(seconds: 5);

final _writers = Expando<_OwnCallMembershipWriter>('own call membership');

Future<EventId> writeOwnCallMembership(
  Client client,
  RoomId roomId,
  Map<String, Object?> content,
) => (_writers[client] ??= _OwnCallMembershipWriter(
  client,
)).write(roomId, content);

class _OwnCallMembershipWriter {
  _OwnCallMembershipWriter(this._client);

  final Client _client;
  final _tails = <RoomId, Future<void>>{};
  final _latest = <RoomId, Map<String, Object?>>{};

  Future<EventId> write(RoomId roomId, Map<String, Object?> content) {
    _latest[roomId] = content;
    final sent = Completer<EventId>();
    final tail = (_tails[roomId] ?? Future<void>.value()).then(
      (_) => _send(roomId, content, sent),
    );
    _tails[roomId] = tail;
    unawaited(
      tail.whenComplete(() {
        if (identical(_tails[roomId], tail)) _tails.remove(roomId);
      }),
    );
    return sent.future;
  }

  Future<void> _send(
    RoomId roomId,
    Map<String, Object?> content,
    Completer<EventId> sent,
  ) async {
    final Future<EventId> request;
    try {
      request = _client.setRoomStateWithKey(
        roomId,
        callMemberEventType,
        _client.userID!,
        content,
      );
    } catch (error, stackTrace) {
      sent.completeError(error, stackTrace);
      return;
    }
    var outlived = false;
    unawaited(
      request
          .then<void>(sent.complete, onError: sent.completeError)
          .whenComplete(() {
            if (outlived) _writeLatestAgain(roomId, content);
          }),
    );
    await sent.future
        .then<void>((_) {}, onError: (Object _) {})
        .timeout(
          _writeHold,
          onTimeout: () {
            outlived = true;
          },
        );
  }

  void _writeLatestAgain(RoomId roomId, Map<String, Object?> stale) {
    final latest = _latest[roomId];
    if (latest == null || identical(latest, stale)) return;
    unawaited(
      write(roomId, latest).then<void>(
        (_) {},
        onError: (Object e, StackTrace s) =>
            reportCaught('rewrite the latest call membership', e, s),
      ),
    );
  }
}
