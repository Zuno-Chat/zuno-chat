import 'package:flutter/services.dart';

import '../../../errors/caught_errors.dart';
import '../images/native_image_resizer.dart';

const _channel = MethodChannel('zuno/video');

Future<Map<String, Object?>?> _invokeMap(
  String method,
  Map<String, Object?> arguments,
) async {
  try {
    return await _channel.invokeMapMethod<String, Object?>(method, arguments);
  } on PlatformException catch (e, s) {
    reportCaught('native video $method', e, s);
    return null;
  } on MissingPluginException catch (e, s) {
    reportCaught('native video $method', e, s);
    return null;
  }
}

class VideoProbe {
  final int width;
  final int height;
  final int? bitrate;
  final int? durationMs;
  final String? videoCodec;
  final String? audioCodec;
  final bool? rotated;

  const VideoProbe({
    required this.width,
    required this.height,
    this.bitrate,
    this.durationMs,
    this.videoCodec,
    this.audioCodec,
    this.rotated,
  });

  static VideoProbe? fromChannel(Map<String, Object?>? reply) {
    if (reply == null) return null;
    final width = reply['width'];
    final height = reply['height'];
    if (width is! int || height is! int || width <= 0 || height <= 0) {
      return null;
    }
    final bitrate = reply['bitrate'];
    final durationMs = reply['durationMs'];
    final videoCodec = reply['videoCodec'];
    final audioCodec = reply['audioCodec'];
    final rotated = reply['rotated'];
    return VideoProbe(
      width: width,
      height: height,
      bitrate: bitrate is int ? bitrate : null,
      durationMs: durationMs is int ? durationMs : null,
      videoCodec: videoCodec is String ? videoCodec : null,
      audioCodec: audioCodec is String ? audioCodec : null,
      rotated: rotated is bool ? rotated : null,
    );
  }
}

class NativeVideoTools {
  const NativeVideoTools._();

  static const instance = NativeVideoTools._();

  Future<VideoProbe?> probe(String path) async =>
      VideoProbe.fromChannel(await _invokeMap('probe', {'path': path}));

  Future<bool> remux(String input, String output) async {
    try {
      return await _channel.invokeMethod<bool>('remux', {
            'input': input,
            'output': output,
          }) ??
          false;
    } on PlatformException catch (e, s) {
      reportCaught('native video remux', e, s);
      return false;
    } on MissingPluginException catch (e, s) {
      reportCaught('native video remux', e, s);
      return false;
    }
  }

  Future<ResizedImage?> thumbnail(
    String path, {
    required int maxDimension,
    required int quality,
  }) async => ResizedImage.fromChannel(
    await _invokeMap('thumbnail', {
      'path': path,
      'maxDimension': maxDimension,
      'quality': quality,
    }),
  );
}
