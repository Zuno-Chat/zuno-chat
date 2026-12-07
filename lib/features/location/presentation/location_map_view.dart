import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../../../core/location/geo_uri.dart';
import '../../../core/location/map_tiles_provider.dart';
import '../../../core/ui/zuno_colors.dart';
import 'map_parts.dart';

const _pinSize = 40.0;

class LocationMapView extends ConsumerWidget {
  final GeoUri geo;
  final bool interactive;
  final bool persistTiles;

  const LocationMapView({
    required this.geo,
    required this.interactive,
    this.persistTiles = true,
    super.key,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) => _PinMap(
    tiles: ref.watch(mapTilesProvider).value,
    point: LatLng(geo.latitude, geo.longitude),
    interactive: interactive,
    persistTiles: persistTiles,
  );
}

class _PinMap extends StatefulWidget {
  final MapTiles? tiles;
  final LatLng point;
  final bool interactive;
  final bool persistTiles;

  const _PinMap({
    required this.tiles,
    required this.point,
    required this.interactive,
    required this.persistTiles,
  });

  @override
  State<_PinMap> createState() => _PinMapState();
}

class _PinMapState extends State<_PinMap> {
  final _map = MapController();
  late final LatLng _start = widget.point;
  late LatLngBounds _reach = neighbourhoodBounds([_start]);
  var _ready = false;

  @override
  void didUpdateWidget(_PinMap old) {
    super.didUpdateWidget(old);
    if (old.point == widget.point) return;
    _reach = grownNeighbourhood(_reach, widget.point);
    WidgetsBinding.instance.addPostFrameCallback((_) => _follow());
  }

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  void _onMapReady() {
    _ready = true;
    _follow();
  }

  void _follow() {
    if (!mounted || !_ready) return;
    final camera = _map.camera;
    if (camera.center != widget.point) _map.move(widget.point, camera.zoom);
  }

  @override
  Widget build(BuildContext context) {
    final interactive = widget.interactive;
    return BaseMap(
      controller: _map,
      tiles: widget.tiles,
      persistTiles: widget.persistTiles,
      initialCenter: _start,
      minZoom: interactive ? minFullMapZoom : null,
      cameraConstraint: interactive
          ? CameraConstraint.contain(bounds: _reach)
          : const CameraConstraint.unconstrained(),
      interactive: interactive,
      onMapReady: _onMapReady,
      layers: [
        MarkerLayer(
          markers: [
            Marker(
              point: widget.point,
              width: _pinSize,
              height: _pinSize,
              alignment: Alignment.topCenter,
              child: const _LocationPin(),
            ),
          ],
        ),
      ],
    );
  }
}

class _LocationPin extends StatelessWidget {
  const _LocationPin();

  @override
  Widget build(BuildContext context) => Icon(
    Icons.location_on,
    size: _pinSize,
    color: Theme.of(context).colorScheme.primary,
    shadows: const [Shadow(blurRadius: 4, color: mapMarkerShadowColor)],
  );
}
