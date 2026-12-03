import 'dart:async';

import 'package:light_compressor/light_compressor.dart';

import '../../../async/serial_lock.dart';
import '../../../errors/caught_errors.dart';
import '../../../files/unique_name.dart';
import '../media_processing_exception.dart';
import '../media_quality.dart';

const videoSendFailure = MediaProcessingException('Cannot send this video');

typedef VideoReencoder = Future<String> Function(
  String path, {
  required int? width,
  required int? height,
  required int bitrateMbps,
  bool? rotated,
  void Function(double fraction)? onProgress,
});

final _encoder = SerialLock();

Future<String> reencodeVideo(
  String path, {
  required int? width,
  required int? height,
  required int bitrateMbps,
  bool? rotated,
  void Function(double fraction)? onProgress,
}) => _encoder.run(() async {
  final target = encoderTarget(width: width, height: height, rotated: rotated);
  StreamSubscription<double>? progressSub;
  try {
    if (onProgress != null) {
      progressSub = LightCompressor().onProgressUpdated.listen(
        (percent) => onProgress((percent / 100).clamp(0.0, 1.0)),
      );
    }
    final result = await LightCompressor().compressVideo(
      path: path,
      videoQuality: VideoQuality.medium,
      android: AndroidConfig(isSharedStorage: false),
      ios: IOSConfig(saveInGallery: false),
      isMinBitrateCheckEnabled: false,
      video: Video(
        videoName: 'video_${uniqueName()}',
        videoBitrateInMbps: bitrateMbps,
        videoWidth: target?.width,
        videoHeight: target?.height,
      ),
    );
    if (result is OnFailure) reportCaught('compress a video', result.message);
    if (result is! OnSuccess) throw videoSendFailure;
    return result.destinationPath;
  } on MediaProcessingException {
    rethrow;
  } catch (e, s) {
    reportCaught('compress a video', e, s);
    throw videoSendFailure;
  } finally {
    await progressSub?.cancel();
  }
});
