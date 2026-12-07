import 'package:flutter/services.dart';

import '../../../errors/caught_errors.dart';

const _channel = MethodChannel('zuno/image');

class ResizedImage {
  final Uint8List bytes;
  final int width;
  final int height;
  final String mimeType;

  const ResizedImage({
    required this.bytes,
    required this.width,
    required this.height,
    required this.mimeType,
  });

  static ResizedImage? fromChannel(Map<String, Object?>? reply) {
    if (reply == null) return null;
    final bytes = reply['bytes'];
    final width = reply['width'];
    final height = reply['height'];
    final mimeType = reply['mimeType'];
    if (bytes is! Uint8List ||
        width is! int ||
        height is! int ||
        mimeType is! String) {
      return null;
    }
    return ResizedImage(
      bytes: bytes,
      width: width,
      height: height,
      mimeType: mimeType,
    );
  }
}

class NativeImageResizer {
  const NativeImageResizer._();

  static const instance = NativeImageResizer._();

  Future<ResizedImage?> resize(
    Uint8List bytes, {
    required int maxDimension,
    required int quality,
  }) async {
    final Map<String, Object?>? result;
    try {
      result = await _channel.invokeMapMethod<String, Object?>('resize', {
        'bytes': bytes,
        'maxDimension': maxDimension,
        'quality': quality,
      });
    } on PlatformException catch (e, s) {
      reportCaught('resize an image natively', e, s);
      return null;
    } on MissingPluginException catch (e, s) {
      reportCaught('resize an image natively', e, s);
      return null;
    }
    return ResizedImage.fromChannel(result);
  }
}
