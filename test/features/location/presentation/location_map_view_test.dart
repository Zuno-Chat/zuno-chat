import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/location/geo_uri.dart';
import 'package:zuno/core/location/map_tiles.dart';
import 'package:zuno/core/location/map_tiles_provider.dart';
import 'package:zuno/core/ui/media_loading.dart';
import 'package:zuno/features/location/presentation/location_map_view.dart';
import 'package:zuno/features/location/presentation/map_parts.dart';

import '../../../helpers/fake_http.dart';

const _geo = GeoUri(latitude: 52.5163, longitude: 13.3777);

const _fullScreenSize = Size(800, 600);
const _previewSize = Size(240, 150);
const _credit = 'MapTiler OpenStreetMap contributors';
const _agent = 'Zuno/1.2.0 (Android; im.zuno.chat)';

MapTiles _tiles() => MapTiles(
  source: const TileSource(
    urlTemplate: 'https://tiles.example.org/{z}/{x}/{y}.png',
    attribution: _credit,
  ),
  httpClient: FakeHttpClient((_) async => http.Response('', 404)),
  userAgent: _agent,
  cachingProvider: const DisabledMapCachingProvider(),
);

Widget _host({
  required bool interactive,
  GeoUri geo = _geo,
  bool persistTiles = true,
  Future<MapTiles?> Function() serve = _serveTiles,
}) => ProviderScope(
  overrides: [mapTilesProvider.overrideWith((ref) => serve())],
  child: MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: SizedBox.fromSize(
        size: interactive ? _fullScreenSize : _previewSize,
        child: LocationMapView(
          geo: geo,
          interactive: interactive,
          persistTiles: persistTiles,
        ),
      ),
    ),
  ),
);

Future<MapTiles?> _serveTiles() async => _tiles();

Future<MapTiles?> _serveNone() async => null;

MapOptions optionsOf(WidgetTester tester) =>
    tester.widget<FlutterMap>(find.byType(FlutterMap)).options;

MapCamera cameraOf(WidgetTester tester) =>
    tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController!.camera;

void main() {
  testWidgets('a preview map carries no attribution bar', (tester) async {
    await tester.pumpWidget(_host(interactive: false));
    await tester.pump();

    expect(find.byType(FlutterMap), findsOneWidget);
    expect(find.byType(SimpleAttributionLayer), findsNothing);
  });

  testWidgets('the full map credits the tile source, tucked top-right', (
    tester,
  ) async {
    await tester.pumpWidget(_host(interactive: true));
    await tester.pump();

    final attribution = tester.widget<SimpleAttributionLayer>(
      find.byType(SimpleAttributionLayer),
    );
    expect(attribution.alignment, Alignment.topRight);
    expect(find.text(_credit), findsOneWidget);
  });

  testWidgets('the credit is muted, in the theme\'s small label type', (
    tester,
  ) async {
    await tester.pumpWidget(_host(interactive: true));
    await tester.pump();

    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.byType(SimpleAttributionLayer),
        matching: find.byType(RichText),
      ),
    );
    TextStyle? creditStyle;
    paragraph.text.visitChildren((span) {
      if (span is TextSpan && span.text == _credit) creditStyle = span.style;
      return true;
    });
    final theme = Theme.of(tester.element(find.byType(FlutterMap)));
    expect(creditStyle?.fontSize, theme.textTheme.labelSmall!.fontSize);
    expect(
      creditStyle?.color,
      theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
    );
  });

  group('without tiles', () {
    testWidgets('the map still opens on the pin, over the grid', (
      tester,
    ) async {
      for (final interactive in [false, true]) {
        await tester.pumpWidget(
          _host(interactive: interactive, serve: _serveNone),
        );
        await tester.pump();

        expect(find.byType(TileLayer), findsNothing);
        final markers = tester
            .widget<MarkerLayer>(find.byType(MarkerLayer))
            .markers;
        expect(markers.single.point, LatLng(_geo.latitude, _geo.longitude));
        final colors = Theme.of(tester.element(find.byType(FlutterMap)))
            .colorScheme;
        expect(
          optionsOf(tester).backgroundColor,
          MediaPlaceholder.colorOf(colors),
        );
        expect(
          optionsOf(tester).backgroundGridOptions,
          MapGrid.optionsOf(colors),
        );
      }
    });

    testWidgets('the full map pans like a tiled one and credits nothing', (
      tester,
    ) async {
      await tester.pumpWidget(_host(interactive: true, serve: _serveNone));
      await tester.pump();

      expect(optionsOf(tester).cameraConstraint, isA<ContainCamera>());
      expect(find.byType(SimpleAttributionLayer), findsNothing);
    });

    testWidgets('tiles arriving later keep the camera where it is', (
      tester,
    ) async {
      final tiles = Completer<MapTiles?>();
      await tester.pumpWidget(
        _host(interactive: true, serve: () => tiles.future),
      );
      await tester.pump();
      await tester.drag(find.byType(FlutterMap), const Offset(0, 120));
      await tester.pump(const Duration(seconds: 1));
      final center = cameraOf(tester).center;

      tiles.complete(_tiles());
      await tester.pump();
      await tester.pump();

      expect(find.byType(TileLayer), findsOneWidget);
      expect(cameraOf(tester).center, center);
    });
  });

  testWidgets('tiles load over the same grid a map without tiles shows', (
    tester,
  ) async {
    await tester.pumpWidget(_host(interactive: false));
    await tester.pump();

    final colors = Theme.of(tester.element(find.byType(FlutterMap)))
        .colorScheme;
    expect(optionsOf(tester).backgroundColor, MediaPlaceholder.colorOf(colors));
    expect(optionsOf(tester).backgroundGridOptions, MapGrid.optionsOf(colors));
  });

  testWidgets('a preview opens at the full map zoom, so opening the full map '
      'starts from tiles already loaded', (tester) async {
    for (final interactive in [false, true]) {
      await tester.pumpWidget(_host(interactive: interactive));
      await tester.pump();

      final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
      expect(map.options.initialZoom, 16);
    }
  });

  testWidgets('the tile layer fetches nothing beyond the viewport', (
    tester,
  ) async {
    await tester.pumpWidget(_host(interactive: true));
    await tester.pump();

    expect(tester.widget<TileLayer>(find.byType(TileLayer)).panBuffer, 0);
  });

  testWidgets('a live view keeps its tiles off the disk', (tester) async {
    final tiles = _tiles();
    await tester.pumpWidget(
      _host(interactive: false, persistTiles: false, serve: () async => tiles),
    );
    await tester.pump();

    expect(
      tester.widget<TileLayer>(find.byType(TileLayer)).tileProvider,
      same(tiles.ephemeralTileProvider),
    );
  });

  testWidgets('a sent location keeps its tiles for next time', (tester) async {
    final tiles = _tiles();
    await tester.pumpWidget(
      _host(interactive: false, serve: () async => tiles),
    );
    await tester.pump();

    expect(
      tester.widget<TileLayer>(find.byType(TileLayer)).tileProvider,
      same(tiles.tileProvider),
    );
  });

  testWidgets('tiles are fetched as Zuno, not as flutter_map', (tester) async {
    await tester.pumpWidget(_host(interactive: true));
    await tester.pump();

    final layer = tester.widget<TileLayer>(find.byType(TileLayer));
    expect(layer.tileProvider.headers['User-Agent'], _agent);
  });

  group('full map limits', () {
    testWidgets('stops zooming out at city level', (tester) async {
      await tester.pumpWidget(_host(interactive: true));
      await tester.pump();

      expect(optionsOf(tester).minZoom, 12);
    });

    testWidgets('pans no further than 10 km from the pin', (tester) async {
      await tester.pumpWidget(_host(interactive: true));
      await tester.pump();

      final constraint = optionsOf(tester).cameraConstraint;
      expect(constraint, isA<ContainCamera>());
      final bounds = (constraint as ContainCamera).bounds;
      final pin = LatLng(_geo.latitude, _geo.longitude);
      const distance = Distance();
      expect(bounds.contains(pin), isTrue);
      expect(
        distance.as(
          LengthUnit.Kilometer,
          LatLng(bounds.south, pin.longitude),
          LatLng(bounds.north, pin.longitude),
        ),
        closeTo(20, 0.5),
      );
      expect(
        distance.as(
          LengthUnit.Kilometer,
          LatLng(pin.latitude, bounds.west),
          LatLng(pin.latitude, bounds.east),
        ),
        closeTo(20, 0.5),
      );
    });

    testWidgets('a pin near the pole still opens', (tester) async {
      await tester.pumpWidget(
        _host(
          interactive: true,
          geo: const GeoUri(latitude: 89.99, longitude: 179.99),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.byType(FlutterMap), findsOneWidget);
    });

    testWidgets('a preview carries no limits of its own', (tester) async {
      await tester.pumpWidget(_host(interactive: false));
      await tester.pump();

      expect(optionsOf(tester).minZoom, isNull);
      expect(optionsOf(tester).cameraConstraint, isA<UnconstrainedCamera>());
    });
  });

  group('a moving pin', () {
    const moved = GeoUri(latitude: 52.5603, longitude: 13.3777);

    double metersFrom(WidgetTester tester, GeoUri geo) => const Distance().as(
      LengthUnit.Meter,
      cameraOf(tester).center,
      LatLng(geo.latitude, geo.longitude),
    );

    testWidgets('a preview follows the pin', (tester) async {
      await tester.pumpWidget(_host(interactive: false));
      await tester.pump();

      await tester.pumpWidget(_host(interactive: false, geo: moved));
      await tester.pump();

      expect(metersFrom(tester, moved), lessThan(1));
    });

    testWidgets('a full map follows the pin past its first neighbourhood', (
      tester,
    ) async {
      await tester.pumpWidget(_host(interactive: true));
      await tester.pump();

      await tester.pumpWidget(_host(interactive: true, geo: moved));
      await tester.pump();

      expect(metersFrom(tester, moved), lessThan(1));
      final bounds =
          (optionsOf(tester).cameraConstraint as ContainCamera).bounds;
      expect(bounds.contains(LatLng(_geo.latitude, _geo.longitude)), isTrue);
      expect(bounds.contains(LatLng(moved.latitude, moved.longitude)), isTrue);
    });

    testWidgets('a pin that stays put leaves the camera where it is', (
      tester,
    ) async {
      await tester.pumpWidget(_host(interactive: true));
      await tester.pump();
      await tester.drag(find.byType(FlutterMap), const Offset(0, 120));
      await tester.pump(const Duration(seconds: 1));
      final dragged = cameraOf(tester).center;

      await tester.pumpWidget(_host(interactive: true));
      await tester.pump();

      expect(cameraOf(tester).center, dragged);
    });
  });
}
