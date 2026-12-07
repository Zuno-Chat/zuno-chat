import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';

import '../../../core/files/file_system.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/matrix/media/media_audio_session.dart';
import '../../../core/settings/app_preferences_provider.dart';
import '../../../core/ui/bottom_bars.dart';
import '../../../core/ui/page_dots.dart';
import '../../../core/ui/zoomable.dart';
import '../../../core/ui/zuno_colors.dart';
import '../data/composed_media.dart';
import 'caption_bar.dart';
import 'emoji_panel.dart';
import 'media_viewer/video_playback.dart';
import 'preview_decode_width.dart';

export '../data/composed_media.dart';

sealed class PickedMedia {
  final String path;
  final String name;
  const PickedMedia({required this.path, required this.name});
}

class PickedImage extends PickedMedia {
  const PickedImage({required super.path, required super.name});
}

class PickedVideo extends PickedMedia {
  const PickedVideo({required super.path, required super.name});
}

class MediaCaptionComposerPage extends ConsumerStatefulWidget {
  final List<PickedMedia> items;
  final Future<PickedMedia?> Function() onAdd;

  const MediaCaptionComposerPage({
    required this.items,
    required this.onAdd,
    super.key,
  });

  @override
  ConsumerState<MediaCaptionComposerPage> createState() =>
      _MediaCaptionComposerPageState();
}

class _MediaCaptionComposerPageState
    extends ConsumerState<MediaCaptionComposerPage> {
  late final List<PickedMedia> _items;
  late final List<TextEditingController> _captionControllers;
  final _seenVideos = <PickedVideo, VideoPlayerValue>{};
  PickedVideo? _shownVideo;
  VideoPlayback? _player;
  final _pageController = PageController();
  int _page = 0;
  late final _emojiPanel = EmojiPanelController(
    text: () => _captionControllers[_page],
    preferences: ref.read(sharedPreferencesProvider),
  );

  @override
  void initState() {
    super.initState();
    _items = List.of(widget.items);
    _captionControllers = List.generate(
      _items.length,
      (_) => TextEditingController(),
    );
    _showPlayerFor(_items[_page]);
  }

  @override
  void dispose() {
    for (final controller in _captionControllers) {
      controller.dispose();
    }
    _player?.dispose();
    _pageController.dispose();
    _emojiPanel.dispose();
    super.dispose();
  }

  void _showPlayerFor(PickedMedia item) {
    if (identical(item, _shownVideo)) return;
    _releasePlayer();
    if (item is! PickedVideo) return;
    final player = VideoPlayback(
      () async => fileSystem.file(item.path),
      label: 'preview video',
      muted: false,
      audio: ref.read(mediaAudioSessionProvider),
    );
    _shownVideo = item;
    _player = player;
    unawaited(player.load());
  }

  void _releasePlayer() {
    final shown = _shownVideo;
    final value = _player?.controller?.value;
    if (shown != null && value != null && value.isInitialized) {
      _seenVideos[shown] = value;
    }
    _player?.dispose();
    _shownVideo = null;
    _player = null;
  }

  VideoPlayerValue _valueOf(PickedVideo video) {
    final live = identical(video, _shownVideo)
        ? _player?.controller?.value
        : null;
    if (live != null && live.isInitialized) return live;
    return _seenVideos[video] ?? const VideoPlayerValue.uninitialized();
  }

  void _removeCurrent() {
    if (_items.length <= 1) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _captionControllers.removeAt(_page).dispose();
      final removed = _items.removeAt(_page);
      if (identical(removed, _shownVideo)) _releasePlayer();
      _seenVideos.remove(removed);
      if (_page >= _items.length) _page = _items.length - 1;
      _showPlayerFor(_items[_page]);
    });
  }

  Future<void> _add() async {
    unawaited(_player?.pause());
    final added = await widget.onAdd();
    if (added == null || !mounted) return;
    setState(() {
      _items.add(added);
      _captionControllers.add(TextEditingController());
    });
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) _pageController.jumpToPage(_items.length - 1);
  }

  ComposedMedia _composeItem(int i) {
    final caption = _captionControllers[i].text.trim();
    switch (_items[i]) {
      case PickedImage(:final path, :final name):
        return ComposedImage(path: path, name: name, caption: caption);
      case final PickedVideo video:
        final value = _valueOf(video);
        return ComposedVideo(
          path: video.path,
          name: video.name,
          caption: caption,
          width: value.size.width > 0 ? value.size.width.round() : null,
          height: value.size.height > 0 ? value.size.height.round() : null,
          durationMs: value.isInitialized
              ? value.duration.inMilliseconds
              : null,
        );
    }
  }

  void _send() {
    final result = [for (var i = 0; i < _items.length; i++) _composeItem(i)];
    Navigator.of(context).pop(result);
  }

  @override
  Widget build(BuildContext context) {
    final multiple = _items.length > 1;
    final l10n = context.l10n;

    return EmojiPanelBackGuard(
      controller: _emojiPanel,
      child: Scaffold(
        appBar: AppBar(
          leading: leaveButton(context),
          title: Text(
            multiple
                ? l10n.chatCaptionPageOf(_page + 1, _items.length)
                : l10n.chatCaptionTitle,
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.add_a_photo_outlined),
              tooltip: l10n.chatAddPhotoOrVideo,
              onPressed: _add,
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: _items.every((item) => item is PickedImage)
                  ? l10n.chatRemovePhoto
                  : l10n.chatRemoveItem,
              onPressed: _removeCurrent,
            ),
          ],
        ),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, body) => Column(
              children: [
                Expanded(
                  child: PageView.builder(
                    controller: _pageController,
                    itemCount: _items.length,
                    onPageChanged: (page) => setState(() {
                      _page = page;
                      _showPlayerFor(_items[page]);
                    }),
                    itemBuilder: (context, i) => _buildPage(i),
                  ),
                ),
                BottomBars(
                  maxHeight: body.maxHeight,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (multiple)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: PageDots(count: _items.length, current: _page),
                        ),
                      CaptionBar(
                        controller: _captionControllers[_page],
                        emojiPanel: _emojiPanel,
                        sendTooltip: multiple
                            ? l10n.chatSendAll
                            : l10n.commonSend,
                        onSend: _send,
                      ),
                      EmojiPanel(controller: _emojiPanel),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPage(int i) {
    final item = _items[i];
    if (item is PickedImage) {
      return Zoomable(
        key: ObjectKey(item),
        child: Center(
          child: Image.file(
            fileSystem.file(item.path),
            cacheWidth: previewDecodeWidth(context),
            errorBuilder: (_, _, _) =>
                const Icon(Icons.broken_image_outlined, size: 64),
          ),
        ),
      );
    }
    final player = _player;
    if (!identical(item, _shownVideo) || player == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return _VideoPreview(player: player);
  }
}

class _VideoPreview extends StatelessWidget {
  final VideoPlayback player;

  const _VideoPreview({required this.player});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: player,
    builder: (context, _) {
      final controller = player.controller;
      if (player.error != null) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              context.l10n.chatVideoNoPreview,
              textAlign: TextAlign.center,
            ),
          ),
        );
      }
      if (controller == null) {
        return const Center(child: CircularProgressIndicator());
      }
      return Center(
        child: GestureDetector(
          onTap: player.togglePlay,
          child: AspectRatio(
            aspectRatio: controller.value.aspectRatio,
            child: Stack(
              alignment: Alignment.center,
              children: [
                VideoPlayer(controller),
                if (!player.playing)
                  const Icon(
                    Icons.play_arrow,
                    size: 64,
                    color: onMediaVariantColor,
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
