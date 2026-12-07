import 'package:flutter/widgets.dart';
import 'package:matrix/matrix.dart';

import '../../../../core/matrix/media/media_size.dart';
import '../../../../core/ui/zuno_motion.dart';

Object mediaHeroTag(Route<dynamic> route, Event event) =>
    (route, event.eventId);

class ThumbnailHero extends StatelessWidget {
  final Event event;
  final bool enabled;
  final Widget child;

  const ThumbnailHero({
    required this.event,
    required this.child,
    this.enabled = true,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final route = enabled ? ModalRoute.of(context) : null;
    return MediaHero(
      tag: route == null ? null : mediaHeroTag(route, event),
      keepsSourceVisible: true,
      child: child,
    );
  }
}

class ViewerFrame extends StatelessWidget {
  final Event event;
  final Widget child;

  const ViewerFrame({required this.event, required this.child, super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: learnedMediaShapes,
    builder: (context, child) => CustomSingleChildLayout(
      delegate: _CenteredShape(event.mediaShape),
      child: child,
    ),
    child: child,
  );
}

class _CenteredShape extends SingleChildLayoutDelegate {
  final double? shape;

  const _CenteredShape(this.shape);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final box = constraints.biggest;
    final shape = this.shape;
    return BoxConstraints.tight(
      shape == null
          ? box
          : applyBoxFit(BoxFit.contain, Size(shape, 1), box).destination,
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) =>
      Alignment.center.inscribe(childSize, Offset.zero & size).topLeft;

  @override
  bool shouldRelayout(_CenteredShape oldDelegate) => oldDelegate.shape != shape;
}
