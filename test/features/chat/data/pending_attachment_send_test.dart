import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/matrix/media/media_gallery_group.dart';
import 'package:zuno/core/matrix/sending/send_progress.dart';
import 'package:zuno/features/chat/data/composed_media.dart';
import 'package:zuno/features/chat/data/pending_attachment_send.dart';

void main() {
  group('PendingAttachmentSend', () {
    test('media starts compressing, a file starts uploading', () {
      expect(
        PendingAttachmentSend(eventId: 't', kind: SendMediaKind.photo).stage,
        SendStage.compressing,
      );
      final file = PendingAttachmentSend(
        eventId: 't',
        kind: SendMediaKind.file,
      );
      expect(file.stage, SendStage.uploading);
      expect(file.compresses, isFalse);
      expect(file.progress, 0);
      expect(file.progressLabel(englishLocalizations), 'Uploading…');
    });

    test('a photo sent as is starts uploading and counts the upload alone, '
        'through every change', () {
      final pending = PendingAttachmentSend(
        eventId: 't',
        kind: SendMediaKind.photo,
        compresses: false,
      );

      expect(pending.stage, SendStage.uploading);
      expect(pending.progressLabel(englishLocalizations), 'Uploading photo…');
      expect(pending.withStage(SendStage.uploading, 0.5).progress, 0.5);
      expect(
        pending
            .withPreview(Uint8List.fromList([1]))
            .withStage(SendStage.uploading, 0.25)
            .progress,
        0.25,
      );
    });

    test('a stage change keeps the preview and reports combined progress', () {
      final preview = Uint8List.fromList([1, 2, 3]);
      final pending = PendingAttachmentSend(
        eventId: 't',
        previewBytes: preview,
        width: 40,
        height: 30,
        kind: SendMediaKind.video,
      ).withStage(SendStage.uploading, 0.5);

      expect(pending.previewBytes, same(preview));
      expect((pending.width, pending.height), (40, 30));
      expect(pending.progress, 0.75);
      expect(pending.progressLabel(englishLocalizations), 'Uploading video…');
    });

    test('a preview arriving later keeps the stage and known size', () {
      final pending = PendingAttachmentSend(
        eventId: 't',
        width: 40,
        height: 30,
        kind: SendMediaKind.video,
        stageProgress: 0.4,
      );
      final bytes = Uint8List.fromList([9]);

      final withPreview = pending.withPreview(bytes);
      expect(withPreview.previewBytes, same(bytes));
      expect((withPreview.width, withPreview.height), (40, 30));
      expect(withPreview.stage, SendStage.compressing);
      expect(withPreview.stageProgress, 0.4);
      expect(
        withPreview.progressLabel(englishLocalizations),
        'Compressing video…',
      );

      final resized = pending.withPreview(bytes, width: 80, height: 60);
      expect((resized.width, resized.height), (80, 60));
    });
  });

  test('a failed send sits at its place in the gallery, or first alone', () {
    const inGallery = FailedComposedSend(
      ComposedVideo(path: '/v.mp4', name: 'v.mp4', caption: ''),
      gallery: GalleryGroupRef(id: 'g', index: 2, count: 3),
    );
    const single = FailedComposedSend(
      ComposedImage(path: '/p.jpg', name: 'p.jpg', caption: 'hi'),
      gallery: null,
    );

    expect(inGallery.index, 2);
    expect(single.index, 0);
  });

  test('a failed send names the copy it needs for a retry', () {
    const photo = FailedComposedSend(
      ComposedImage(path: '/p.jpg', name: 'p.jpg', caption: ''),
      gallery: null,
    );
    const video = FailedComposedSend(
      ComposedVideo(path: '/v.mp4', name: 'v.mp4', caption: ''),
      gallery: null,
    );

    expect(photo.path, '/p.jpg');
    expect(video.path, '/v.mp4');
  });

  group('unshownSends', () {
    PendingAttachmentSend send(String id, {String? gallery, int index = 0}) =>
        PendingAttachmentSend(
          eventId: id,
          kind: SendMediaKind.photo,
          gallery: gallery == null
              ? null
              : GalleryGroupRef(id: gallery, index: index, count: 3),
        );

    test('a send stands in for itself only until its event is in the '
        'chat', () {
      final waiting = send('txid-1');

      final before = unshownSends(
        [waiting],
        timelineEventIds: {'a'},
        timelineGalleryIds: {},
      );
      final after = unshownSends(
        [waiting],
        timelineEventIds: {'a', 'txid-1'},
        timelineGalleryIds: {},
      );

      expect(before.singles, [waiting]);
      expect(after.singles, isEmpty);
      expect(before.galleries, isEmpty);
    });

    test('a gallery with nothing in the chat yet stands in as a whole', () {
      final sends = [
        send('t0', gallery: 'g', index: 0),
        send('t1', gallery: 'g', index: 1),
        send('t2', gallery: 'h'),
      ];

      final unshown = unshownSends(
        sends,
        timelineEventIds: {},
        timelineGalleryIds: {},
      );

      expect(unshown.galleries, {
        'g': [sends[0], sends[1]],
        'h': [sends[2]],
      });
      expect(unshown.singles, isEmpty);
    });

    test('a gallery already in the chat shows the rest itself', () {
      final unshown = unshownSends(
        [send('t1', gallery: 'g', index: 1)],
        timelineEventIds: {'t0'},
        timelineGalleryIds: {'g'},
      );

      expect(unshown.galleries, isEmpty);
      expect(unshown.singles, isEmpty);
    });
  });
}
