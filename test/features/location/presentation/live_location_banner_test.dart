import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';

import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/location/live_location_protocol.dart';
import 'package:zuno/features/location/presentation/live_location_banner.dart';
import 'package:zuno/features/location/presentation/live_location_map_page.dart';

import '../../../helpers/caught_reports.dart';
import '../../../helpers/fake_device_keys.dart';
import '../../../helpers/fake_live_location.dart';

void main() {
  late LiveLocationHarness harness;

  setUp(() async {
    harness = await LiveLocationHarness.create();
    setSelfSignedTestDevices(harness.client, '@alex:x', ['PHONE']);
    await harness.member('@alex:x', 'Alex');
  });

  tearDown(() => harness.dispose());

  Future<void> pumpBanner(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: harness.overrides,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(children: [LiveLocationBanner(room: harness.room)]),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  List<String> watches() => [
    for (final sent in harness.client.toDevice)
      if (sent.type == liveLocationWatchType) sent.devices.single,
  ];

  testWidgets('stays out of the way while nobody shares', (tester) async {
    await pumpBanner(tester);

    expect(find.byType(InkWell), findsNothing);
  });

  testWidgets('names who shares, watches them and opens the map', (
    tester,
  ) async {
    await harness.shareFrom('@alex:x');

    await pumpBanner(tester);

    expect(find.text('Alex is sharing live location'), findsOneWidget);
    expect(find.text('Stop'), findsNothing);
    expect(watches(), ['@alex:x/PHONE']);

    await tester.tap(find.text('Alex is sharing live location'));
    await tester.pumpAndSettle();
    expect(find.byType(LiveLocationMapPage), findsOneWidget);
  });

  testWidgets('stops watching once the room closes', (tester) async {
    await harness.shareFrom('@alex:x');
    await pumpBanner(tester);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    final last = harness.client.toDevice.last;
    expect(last.type, liveLocationWatchType);
    expect(parseLiveWatch(last.content)?.active, false);
  });

  testWidgets('offers Stop while this device shares', (tester) async {
    await harness.shareFrom('@alex:x');
    await harness.startSharing();

    await pumpBanner(tester);
    expect(find.text('You and Alex are sharing live location'), findsOneWidget);

    await tester.tap(find.text('Stop'));
    await tester.pump();

    expect(harness.sharing.shares.value, isEmpty);
    expect(find.text('Alex is sharing live location'), findsOneWidget);
  });

  testWidgets('a Stop the server refuses says the share did not stop', (
    tester,
  ) async {
    await harness.startSharing();
    await pumpBanner(tester);
    harness.client.stateWriteError = MatrixException.fromJson({
      'errcode': 'M_FORBIDDEN',
      'error': 'no',
    });

    await reportsDuring(() async {
      await tester.tap(find.text('Stop'));
      await tester.pump();
      await tester.pump();
    });

    expect(
      find.text(
        englishLocalizations.errorsFailedTryAgain(
          englishLocalizations.locationNotStopped,
        ),
      ),
      findsOneWidget,
    );
  });
}
