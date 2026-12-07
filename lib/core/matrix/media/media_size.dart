import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart';

(int, int)? mediaSize(int? width, int? height) {
  if (width == null || height == null || width <= 0 || height <= 0) {
    return null;
  }
  return (width, height);
}

double? mediaRatio(int? width, int? height) =>
    switch (mediaSize(width, height)) {
      (final width, final height) => width / height,
      null => null,
    };

final class _DecodedShapes extends ChangeNotifier {
  final ratios = <String, double>{};

  void remember(String eventId, double ratio) {
    if (ratios[eventId] == ratio) return;
    ratios[eventId] = ratio;
    notifyListeners();
  }
}

final _decodedShapes = _DecodedShapes();

Listenable get learnedMediaShapes => _decodedShapes;

void rememberDecodedShape(Event event, int width, int height) =>
    _decodedShapes.remember(event.eventId, width / height);

void forgetDecodedShapes() => _decodedShapes.ratios.clear();

extension MediaInfo on Event {
  int? get mediaWidth => infoMap.tryGet<int>('w');

  int? get mediaHeight => infoMap.tryGet<int>('h');

  Duration? get mediaDuration => switch (infoMap.tryGet<int>('duration')) {
    final ms? => Duration(milliseconds: ms),
    null => null,
  };

  int? get fileSize => infoMap.tryGet<int>('size');

  double? get mediaShape =>
      mediaRatio(mediaWidth, mediaHeight) ?? _decodedShapes.ratios[eventId];
}
