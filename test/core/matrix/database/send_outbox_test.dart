import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:zuno/core/matrix/database/ephemeral_to_device.dart';
import 'package:zuno/core/matrix/database/send_outbox.dart';
import 'package:zuno/core/push/nse/session_exporter.dart';

import '../../../helpers/fake_matrix.dart';

mixin _StoreBeneath on FakeDatabaseApi {
  final stored = <Uri>[];

  @override
  Future<void> storeFile(Uri mxcUri, Uint8List bytes, int time) async =>
      stored.add(mxcUri);

  @override
  Future<Uint8List?> getFile(Uri mxcUri) async => null;

  @override
  Future<void> clear() async {}

  @override
  Future<void> clearCache() async {}
}

class _Database extends FakeDatabaseApi
    with RecordsRemovedEvents, _StoreBeneath, SendOutbox {}

class _NoSessionEvents extends Fake implements InboundSessionEvents {}

void main() {
  late _Database database;
  final bytes = Uint8List.fromList([1, 2, 3]);

  Uri file(String txid) => Uri(scheme: 'cache', host: 'file', path: txid);
  Uri thumbnail(String txid) =>
      Uri(scheme: 'cache', host: 'thumbnail', path: txid);

  setUp(() => database = _Database());

  test('keeps an unsent file until the SDK lets go once it is sent', () async {
    await database.storeFile(file('txn1'), bytes, 0);

    expect(await database.getFile(file('txn1')), bytes);

    await database.deleteFile(file('txn1'));

    expect(await database.getFile(file('txn1')), isNull);
  });

  test('an unsent file is gone after a restart', () async {
    await database.storeFile(file('txn1'), bytes, 0);

    expect(await _Database().getFile(file('txn1')), isNull);
  });

  test('lets go of a file and its thumbnail once their message is removed, '
      'sent or deleted', () async {
    await database.storeFile(file('txn1'), bytes, 0);
    await database.storeFile(thumbnail('txn1'), bytes, 0);
    await database.storeFile(file('txn2'), bytes, 0);

    await database.removeEvent(EventId('txn1'), RoomId('!room:example.org'));

    expect(database.removed, ['txn1']);
    expect(await database.getFile(file('txn1')), isNull);
    expect(await database.getFile(thumbnail('txn1')), isNull);
    expect(await database.getFile(file('txn2')), bytes);
  });

  test('lets go of everything on sign-out', () async {
    await database.storeFile(file('txn1'), bytes, 0);

    await database.clear();

    expect(await database.getFile(file('txn1')), isNull);
  });

  test('lets go of everything when the cache is cleared, since unsent '
      'messages go with it', () async {
    await database.storeFile(file('txn1'), bytes, 0);

    await database.clearCache();

    expect(await database.getFile(file('txn1')), isNull);
  });

  test('leaves downloaded media to the store beneath', () async {
    final media = Uri.parse('mxc://example.org/media');

    await database.storeFile(media, bytes, 0);

    expect(database.stored, [media]);
    expect(await database.getFile(media), isNull);
  });

  group("the app's databases keep unsent files for the SDK", () {
    for (final (name, build) in [
      ('ZunoDatabase', () => ZunoDatabase('test')),
      (
        'SessionExportingDatabase',
        () => SessionExportingDatabase(
          'test',
          inboundSessionEvents: _NoSessionEvents(),
        ),
      ),
    ]) {
      test(name, () async {
        final appDatabase = build();

        await appDatabase.storeFile(file('txn1'), bytes, 0);

        expect(await appDatabase.getFile(file('txn1')), bytes);
      });
    }
  });
}
