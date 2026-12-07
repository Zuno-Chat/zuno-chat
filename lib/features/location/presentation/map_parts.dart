import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../../core/location/map_tiles_provider.dart';
import '../../../core/ui/media_loading.dart';

const maxTileZoom = 19.0;
const minFullMapZoom = 12.0;
const locationMapZoom = 16.0;

const _panRadiusMeters = 10000.0;
const _metersPerDegreeLatitude = 111320.0;
const _maxMercatorLatitude = 85.0;

LatLngBounds neighbourhoodBounds(Iterable<LatLng> points) =>
    points.map(_neighbourhoodOf).reduce(_union);

LatLngBounds grownNeighbourhood(LatLngBounds? reach, LatLng point) {
  final box = _neighbourhoodOf(point);
  if (reach == null) return box;
  return reach.containsBounds(box) ? reach : _union(reach, box);
}

LatLngBounds regionOf(Iterable<LatLngBounds> boxes) => boxes.reduce(_union);

double zoomToFit(
  LatLngBounds bounds,
  Size viewport, {
  EdgeInsets padding = EdgeInsets.zero,
}) {
  if (viewport.isEmpty || !viewport.isFinite) return minFullMapZoom;
  return CameraFit.bounds(
        bounds: bounds,
        padding: padding,
        maxZoom: maxTileZoom,
      )
      .fit(
        MapCamera(
          crs: const Epsg3857(),
          center: bounds.center,
          zoom: 0,
          rotation: 0,
          nonRotatedSize: viewport,
        ),
      )
      .zoom;
}

LatLngBounds _neighbourhoodOf(LatLng point) {
  const latSpan = _panRadiusMeters / _metersPerDegreeLatitude;
  final latitude = point.latitude.clamp(
    -_maxMercatorLatitude + latSpan,
    _maxMercatorLatitude - latSpan,
  );
  final lonSpan = latSpan / math.cos(latitude * math.pi / 180);
  return LatLngBounds.unsafe(
    north: latitude + latSpan,
    south: latitude - latSpan,
    east: math.min(point.longitude + lonSpan, 180),
    west: math.max(point.longitude - lonSpan, -180),
  );
}

LatLngBounds _union(LatLngBounds a, LatLngBounds b) => LatLngBounds.unsafe(
  north: math.max(a.north, b.north),
  south: math.min(a.south, b.south),
  east: math.max(a.east, b.east),
  west: math.min(a.west, b.west),
);

class BaseMap extends StatelessWidget {
  final MapController controller;
  final MapTiles? tiles;
  final bool persistTiles;
  final LatLng initialCenter;
  final double? minZoom;
  final CameraConstraint cameraConstraint;
  final bool interactive;
  final VoidCallback? onMapReady;
  final PositionCallback? onPositionChanged;
  final List<Widget> layers;

  const BaseMap({
    required this.controller,
    required this.tiles,
    required this.persistTiles,
    required this.initialCenter,
    this.minZoom,
    required this.cameraConstraint,
    this.interactive = true,
    this.onMapReady,
    this.onPositionChanged,
    required this.layers,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final tiles = this.tiles;
    final colors = Theme.of(context).colorScheme;
    return IgnorePointer(
      ignoring: !interactive,
      child: FlutterMap(
        mapController: controller,
        options: MapOptions(
          initialCenter: initialCenter,
          initialZoom: locationMapZoom,
          minZoom: minZoom,
          maxZoom: maxTileZoom,
          cameraConstraint: cameraConstraint,
          backgroundColor: MediaPlaceholder.colorOf(colors),
          backgroundGridOptions: MapGrid.optionsOf(colors),
          interactionOptions: InteractionOptions(
            flags: interactive
                ? InteractiveFlag.all & ~InteractiveFlag.rotate
                : InteractiveFlag.none,
          ),
          onMapReady: onMapReady,
          onPositionChanged: onPositionChanged,
        ),
        children: [
          if (tiles != null)
            TileLayer(
              urlTemplate: tiles.urlTemplate,
              tileProvider: persistTiles
                  ? tiles.tileProvider
                  : tiles.ephemeralTileProvider,
              userAgentPackageName: 'im.zuno.chat',
              maxNativeZoom: maxTileZoom.toInt(),
              panBuffer: 0,
            ),
          ...layers,
          if (tiles != null && interactive) _Attribution(tiles.attribution),
        ],
      ),
    );
  }
}

class _Attribution extends StatelessWidget {
  final String credit;

  const _Attribution(this.credit);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: SimpleAttributionLayer.singleLink(
        text: credit,
        textStyle: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
        ),
        alignment: Alignment.topRight,
        backgroundColor: theme.colorScheme.surface.withValues(alpha: 0.5),
      ),
    );
  }
}

class MapGrid extends StatelessWidget {
  final Widget? child;

  const MapGrid({this.child, super.key});

  static PlaceholderGridOptions optionsOf(ColorScheme colors) =>
      PlaceholderGridOptions(
        color: colors.outlineVariant,
        spacing: 24,
        majorStrokeWidth: 1,
        numOfMinors: 0,
      );

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      const MediaPlaceholder(),
      PlaceholderGridLayer(
        gridOptions: optionsOf(Theme.of(context).colorScheme),
      ),
      ?child,
    ],
  );
}

class MapPreviewFrame extends StatelessWidget {
  final Widget? preview;
  final double radius;
  final VoidCallback? onTap;
  final IconData icon;
  final Widget caption;
  final Widget trailing;

  const MapPreviewFrame({
    this.preview,
    required this.radius,
    this.onTap,
    required this.icon,
    required this.caption,
    required this.trailing,
    super.key,
  });

  static const _aspectRatio = 16 / 10;

  @override
  Widget build(BuildContext context) {
    final preview = this.preview;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (preview != null)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(radius),
              child: AspectRatio(aspectRatio: _aspectRatio, child: preview),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(7, 6, 7, 3),
          child: Row(
            children: [
              Icon(icon, size: 16),
              const SizedBox(width: 4),
              Expanded(child: caption),
              const SizedBox(width: 8),
              trailing,
            ],
          ),
        ),
      ],
    );
  }
}
