import 'dart:typed_data';

import 'package:matrix/matrix.dart';

const _scheme = 'cache';
const _fileKind = 'file';
const _kinds = [_fileKind, 'thumbnail'];

Uri _unsentUri(String kind, String txid) =>
    Uri(scheme: _scheme, host: kind, path: txid);

Future<bool> hasUnsentFile(Event event) async {
  final txid = event.transactionId;
  return txid != null &&
      await event.room.client.database.getFile(_unsentUri(_fileKind, txid)) !=
          null;
}

mixin SendOutbox on DatabaseApi {
  final _unsent = <Uri, Uint8List>{};

  @override
  Future<void> storeFile(Uri mxcUri, Uint8List bytes, int time) async {
    if (mxcUri.scheme != _scheme) return super.storeFile(mxcUri, bytes, time);
    _unsent[mxcUri] = bytes;
  }

  @override
  Future<Uint8List?> getFile(Uri mxcUri) async =>
      mxcUri.scheme == _scheme ? _unsent[mxcUri] : super.getFile(mxcUri);

  @override
  Future<bool> deleteFile(Uri mxcUri) async => mxcUri.scheme == _scheme
      ? _unsent.remove(mxcUri) != null
      : super.deleteFile(mxcUri);

  @override
  Future<void> removeEvent(EventId eventId, RoomId roomId) async {
    await super.removeEvent(eventId, roomId);
    for (final kind in _kinds) {
      _unsent.remove(_unsentUri(kind, eventId));
    }
  }

  @override
  Future<void> clearCache() async {
    _unsent.clear();
    await super.clearCache();
  }

  @override
  Future<void> clear() async {
    _unsent.clear();
    await super.clear();
  }
}
