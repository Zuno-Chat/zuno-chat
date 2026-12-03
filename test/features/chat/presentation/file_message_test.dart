import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';

import 'package:zuno/features/chat/presentation/file_name_text.dart';
import 'package:zuno/features/chat/presentation/message_contents/file_message.dart';
import 'package:zuno/features/chat/presentation/message_meta.dart';

import '../../../helpers/fake_attachments.dart';
import '../../../helpers/fake_matrix.dart';
import '../../../helpers/pump_until.dart';
import '../../../helpers/zuno_app.dart';

const _meta = MessageMeta(time: '09:41', own: false);

void main() {
  late AttachmentServer server;
  late DeviceFakes device;

  setUp(() {
    server = installAttachmentServer();
    device = installDeviceFakes();
  });

  Event file({
    String body = 'report.pdf',
    String? filename,
    int? size = 2048,
    EventStatus status = EventStatus.synced,
  }) => buildTestEvent(
    server.room,
    eventId: r'$file',
    senderId: '@bob:example.org',
    status: status,
    content: {
      'msgtype': MessageTypes.File,
      'body': body,
      'filename': ?filename,
      'url': 'mxc://example.org/file',
      'info': {'mimetype': 'application/pdf', 'size': ?size},
    },
  );

  Future<void> pumpFile(WidgetTester tester, Event event) => tester.pumpWidget(
    inZunoApp(
      SizedBox(
        width: 280,
        child: FileMessage(event: event, own: false, meta: _meta),
      ),
    ),
  );

  Future<void> saveBy(WidgetTester tester, {bool Function()? until}) async {
    await tester.tap(find.byType(InkWell));
    await pumpUntil(
      tester,
      until ?? () => find.byType(SnackBar).evaluate().isNotEmpty,
      reason: 'the save to finish',
    );
    await tester.pump(const Duration(milliseconds: 750));
  }

  String shownName(WidgetTester tester) =>
      tester.widget<FileNameText>(find.byType(FileNameText)).name;

  testWidgets('shows the file name and its size', (tester) async {
    await pumpFile(tester, file());

    expect(shownName(tester), 'report.pdf');
    expect(find.text('2.0 KB'), findsOneWidget);
  });

  testWidgets('a file of unknown size shows no size', (tester) async {
    await pumpFile(tester, file(size: null));

    expect(find.textContaining('KB'), findsNothing);
    expect(find.byType(MessageMeta), findsOneWidget);
  });

  testWidgets('a captioned file shows its real name, then the caption', (
    tester,
  ) async {
    await pumpFile(
      tester,
      file(body: 'Numbers for Q3', filename: 'report.pdf'),
    );

    expect(shownName(tester), 'report.pdf');
    expect(find.text('Numbers for Q3'), findsOneWidget);
  });

  testWidgets('tapping it saves it through the save dialog', (tester) async {
    await pumpFile(tester, file());

    await saveBy(tester);

    final saved = device.exported.single;
    expect(saved.path, endsWith('/report.pdf'));
    expect(saved.mimeType, 'application/pdf');
    expect(saved.bytes, server.served);
    expect(find.text('Saved'), findsOneWidget);
  });

  for (final status in [EventStatus.sending, EventStatus.error]) {
    testWidgets('a file not yet sent ($status) is not saved when tapped', (
      tester,
    ) async {
      await pumpFile(tester, file(status: status));

      expect(tester.widget<InkWell>(find.byType(InkWell)).onTap, isNull);
      await tester.tap(find.byType(InkWell));
      await tester.pump();

      expect(server.downloads, isEmpty);
      expect(device.exported, isEmpty);
    });
  }

  testWidgets('shows a spinner while it saves, and ignores more taps', (
    tester,
  ) async {
    server.holdDownloads();
    await pumpFile(tester, file());

    await tester.tap(find.byType(InkWell));
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(tester.widget<InkWell>(find.byType(InkWell)).onTap, isNull);

    server.releaseDownloads();
    await saveBy(tester, until: () => device.exported.isNotEmpty);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}
