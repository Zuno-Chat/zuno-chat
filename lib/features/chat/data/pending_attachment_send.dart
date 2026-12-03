import 'package:flutter/services.dart';
import 'package:matrix/matrix.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/matrix/media/media_gallery_group.dart';
import '../../../core/matrix/sending/send_progress.dart';
import 'composed_media.dart';

class PendingAttachmentSend {
  final String eventId;
  final GalleryGroupRef? gallery;
  final Uint8List? previewBytes;
  final String? previewPath;
  final int? width;
  final int? height;
  final SendMediaKind kind;
  final bool compresses;
  final SendStage stage;
  final double? stageProgress;

  PendingAttachmentSend({
    required String eventId,
    GalleryGroupRef? gallery,
    Uint8List? previewBytes,
    String? previewPath,
    int? width,
    int? height,
    required SendMediaKind kind,
    bool? compresses,
    SendStage? stage,
    double? stageProgress,
  }) : this._(
         eventId: eventId,
         gallery: gallery,
         previewBytes: previewBytes,
         previewPath: previewPath,
         width: width,
         height: height,
         kind: kind,
         compresses: compresses ?? kind != SendMediaKind.file,
         stage: stage,
         stageProgress: stageProgress,
       );

  PendingAttachmentSend._({
    required this.eventId,
    required this.gallery,
    required this.previewBytes,
    required this.previewPath,
    required this.width,
    required this.height,
    required this.kind,
    required this.compresses,
    required SendStage? stage,
    required this.stageProgress,
  }) : stage =
           stage ?? (compresses ? SendStage.compressing : SendStage.uploading);

  double? get progress => combinedSendProgress(
    compresses: compresses,
    stage: stage,
    fraction: stageProgress,
  );

  String progressLabel(AppLocalizations l10n) =>
      sendStageLabel(l10n, kind: kind, stage: stage);

  PendingAttachmentSend withStage(SendStage stage, double? stageProgress) =>
      PendingAttachmentSend(
        eventId: eventId,
        gallery: gallery,
        previewBytes: previewBytes,
        previewPath: previewPath,
        width: width,
        height: height,
        kind: kind,
        compresses: compresses,
        stage: stage,
        stageProgress: stageProgress,
      );

  PendingAttachmentSend withPreview(
    Uint8List bytes, {
    int? width,
    int? height,
  }) => PendingAttachmentSend(
    eventId: eventId,
    gallery: gallery,
    previewBytes: bytes,
    previewPath: previewPath,
    width: width ?? this.width,
    height: height ?? this.height,
    kind: kind,
    compresses: compresses,
    stage: stage,
    stageProgress: stageProgress,
  );
}

sealed class FailedMediaSend {
  final GalleryGroupRef? gallery;

  const FailedMediaSend({required this.gallery});

  int get index => gallery?.index ?? 0;

  String? get path;
}

class FailedComposedSend extends FailedMediaSend {
  final ComposedMedia media;

  const FailedComposedSend(this.media, {required super.gallery});

  @override
  String get path => media.path;
}

class FailedForwardSend extends FailedMediaSend {
  final Event event;

  const FailedForwardSend(this.event, {required super.gallery});

  @override
  String? get path => null;
}

({
  List<PendingAttachmentSend> singles,
  Map<String, List<PendingAttachmentSend>> galleries,
})
unshownSends(
  List<PendingAttachmentSend> sends, {
  required Iterable<String> timelineEventIds,
  required Set<String> timelineGalleryIds,
}) {
  final singles = <PendingAttachmentSend>[];
  final galleries = <String, List<PendingAttachmentSend>>{};
  for (final send in sends) {
    if (timelineEventIds.contains(send.eventId)) continue;
    final id = send.gallery?.id;
    if (id == null) {
      singles.add(send);
    } else if (!timelineGalleryIds.contains(id)) {
      galleries.putIfAbsent(id, () => []).add(send);
    }
  }
  return (singles: singles, galleries: galleries);
}
