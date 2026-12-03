import 'package:file/file.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zuno/core/files/file_system.dart';
import 'package:zuno/core/matrix/database/disk_send_outbox.dart';

void main() {
  late Directory support;

  setUp(() async {
    support = await fileSystem.systemTempDirectory.createTemp('support');
    addTearDown(() => support.delete(recursive: true));
  });

  test('deletes the unsent files older versions kept on disk, and nothing '
      'else', () async {
    final outbox = support.childDirectory('send_outbox');
    await outbox.childFile('file-dHhuMQ==').create(recursive: true);
    final database = await support.childFile('zuno.db').create();

    await deleteDiskSendOutbox(support);

    expect(await outbox.exists(), isFalse);
    expect(await database.exists(), isTrue);
  });

  test('does nothing when there is no folder', () async {
    await deleteDiskSendOutbox(support);

    expect(await support.exists(), isTrue);
  });
}
