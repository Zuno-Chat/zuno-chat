import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart';
import 'package:video_player/video_player.dart';

import '../../../../core/errors/caught_errors.dart';
import '../../../../core/matrix/media/attachments/attachment_actions.dart';
import '../../../../core/matrix/media/media_audio_session.dart';
import '../../../../core/matrix/media/playable_media_file.dart';
import '../../../../core/platform/platform_capabilities.dart';

class VideoPlayback extends ChangeNotifier implements MediaPlayback {
  final Future<File> Function() _file;
  final String _label;
  final MediaAudioSession _audio;
  VideoPlayerController? _controller;
  Future<VideoPlayerController?>? _opening;
  Object? _error;
  bool _muted;
  bool _wasPlaying = false;
  bool _holdsSession = false;
  bool _disposed = false;

  VideoPlayback(
    this._file, {
    required this._label,
    required this._muted,
    required this._audio,
  });

  VideoPlayback.event(
    Event event, {
    required bool muted,
    required MediaAudioSession audio,
  }) : this(
         () => _attachmentFile(event),
         label: 'load video',
         muted: muted,
         audio: audio,
       );

  static Future<File> _attachmentFile(Event event) async => playableMediaFile(
    await cachedAttachmentFile(event),
    mimetype: attachmentMimeType(event),
    fileName: attachmentFileName(event),
    fallbackExtension: '.mp4',
    capabilities: ambientCapabilities,
  );

  @override
  MediaSound get sound => MediaSound.video;

  VideoPlayerController? get controller => _controller;
  Object? get error => _error;
  bool get playing => _controller?.value.isPlaying ?? false;

  Future<void> load() => _usable();

  Future<void> start() async {
    final controller = await _usable();
    if (controller != null) await _play(controller);
  }

  Future<VideoPlayerController?> _usable() {
    final current = _controller;
    if (current != null &&
        !(current.value.isCompleted &&
            ambientCapabilities.videoReplayNeedsNewPlayer)) {
      return Future.value(current);
    }
    return _opening ??= _replace(current).whenComplete(() => _opening = null);
  }

  Future<VideoPlayerController?> _replace(VideoPlayerController? old) async {
    _error = null;
    notifyListeners();
    try {
      final fresh = await _open();
      if (_disposed) {
        await fresh.dispose();
        return null;
      }
      if (old != null) _release(old);
      _controller = fresh..addListener(_followController);
      notifyListeners();
      return fresh;
    } catch (e, s) {
      reportCaught(_label, e, s);
      if (!_disposed) {
        _error = e;
        notifyListeners();
      }
      return null;
    }
  }

  Future<VideoPlayerController> _open() async {
    final controller = VideoPlayerController.file(
      await _file(),
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
    try {
      await controller.initialize();
      if (_muted) await controller.setVolume(0);
    } catch (_) {
      unawaited(controller.dispose());
      rethrow;
    }
    return controller;
  }

  void _release(VideoPlayerController controller) {
    controller.removeListener(_followController);
    unawaited(controller.dispose());
  }

  Future<void> _play(VideoPlayerController controller) async {
    await _holdSession(!_muted);
    if (_disposed) return;
    await controller.play();
  }

  Future<void> _holdSession(bool hold) async {
    if (hold == _holdsSession) return;
    _holdsSession = hold;
    await (hold ? _audio.beginPlayback(this) : _audio.endPlayback(this));
  }

  void _followController() {
    final playing = this.playing;
    if (playing == _wasPlaying) return;
    _wasPlaying = playing;
    if (!playing) unawaited(_holdSession(false));
    notifyListeners();
  }

  void togglePlay() {
    if (_controller == null) return;
    unawaited(playing ? pause() : start());
  }

  @override
  Future<void> pause() async => _controller?.pause();

  Future<void> seekTo(Duration position) async {
    if (_controller == null) return;
    await (await _usable())?.seekTo(position);
  }

  set muted(bool value) {
    if (_muted == value) return;
    _muted = value;
    final controller = _controller;
    if (controller == null) return;
    unawaited(controller.setVolume(value ? 0 : 1));
    if (playing) unawaited(_holdSession(!value));
  }

  @override
  void dispose() {
    _disposed = true;
    if (_holdsSession) {
      _holdsSession = false;
      unawaited(_audio.endPlayback(this));
    }
    final controller = _controller;
    if (controller != null) _release(controller);
    super.dispose();
  }
}
