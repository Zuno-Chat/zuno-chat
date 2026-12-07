import 'package:flutter/material.dart';

import 'inline_feedback.dart';
import 'media_pill.dart';
import 'zuno_colors.dart';

class MediaPlaceholder extends StatelessWidget {
  const MediaPlaceholder({super.key});

  static Color colorOf(ColorScheme colors) => colors.surfaceContainerHighest;

  @override
  Widget build(BuildContext context) =>
      ColoredBox(color: colorOf(Theme.of(context).colorScheme));
}

class MediaSpinner extends StatelessWidget {
  final double? value;
  final bool _onCircle;

  const MediaSpinner({super.key}) : value = null, _onCircle = true;

  const MediaSpinner.sending(this.value, {super.key}) : _onCircle = false;

  @override
  Widget build(BuildContext context) {
    final ring = InlineSpinner(size: 24, color: onMediaColor, value: value);
    if (!_onCircle) return ring;
    return MediaCircle(
      child: Padding(padding: const EdgeInsets.all(4), child: ring),
    );
  }
}
