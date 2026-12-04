import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:zuno/core/calls/active_call_provider.dart';
import 'package:zuno/core/calls/models/call_kind.dart';
import 'package:zuno/core/l10n/l10n.dart';
import 'package:zuno/core/location/geo_uri.dart';
import 'package:zuno/core/location/live_location_protocol.dart';
import 'package:zuno/core/location/live_location_sharing.dart';
import 'package:zuno/core/matrix/account/account_capabilities.dart';
import 'package:zuno/core/matrix/client/matrix_client_provider.dart';
import 'package:zuno/features/settings/presentation/delete_account_tile.dart';

import '../../../helpers/fake_call_session.dart';
import '../../../helpers/fake_live_location.dart';
import '../../../helpers/fake_matrix.dart';
import '../../../helpers/fake_sign_in_browser.dart';
import '../../../helpers/native_method_calls.dart';
import '../../../helpers/uia_challenge.dart';

class _DeactivatingClient extends Client {
  _DeactivatingClient(this.journal)
    : super('test', database: FakeDatabaseApi()) {
    userID = const UserId('@alice:example.org');
  }

  final passwords = <String>[];
  final erasures = <bool?>[];
  final clears = <SessionClearReason>[];
  final refusals = <Object>[];
  final List<String> journal;
  int deactivateCalls = 0;

  @override
  Future<IdServerUnbindResult> deactivateAccount({
    AuthenticationData? auth,
    bool? erase,
    String? idServer,
  }) async {
    deactivateCalls++;
    if (auth == null) throw uiaPasswordChallenge();
    passwords.add((auth as AuthenticationPassword).password);
    if (refusals.isNotEmpty) throw refusals.removeAt(0);
    journal.add('deactivated');
    erasures.add(erase);
    return IdServerUnbindResult.success;
  }

  @override
  Future<void> clear({
    SessionClearReason reason = SessionClearReason.unspecified,
  }) async => clears.add(reason);
}

LiveLocationSharing _sharing(Client client) => LiveLocationSharing(
  client: client,
  capture: FakeLiveLocationCapture(),
  isOffline: () => false,
  recipients: (_) async => const <DeviceKeys>[],
);

const _accountPage = 'https://account.example.org/account/';

AccountCapabilities _withAccountPage(
  Set<AccountManagementActionsSupported> actions,
) => AccountCapabilities(
  canChangePassword: false,
  canMintSignInCodes: false,
  accountPage: AccountPage(Uri.parse(_accountPage), actions),
);

const _masActions = {
  AccountManagementActionsSupported.orgMatrixProfile,
  AccountManagementActionsSupported.orgMatrixDevicesList,
  AccountManagementActionsSupported.orgMatrixDeviceView,
  AccountManagementActionsSupported.orgMatrixDeviceDelete,
  AccountManagementActionsSupported.orgMatrixCrossSigningReset,
};

void answer(WidgetTester tester, FakeCallSession call) =>
    ProviderScope.containerOf(tester.element(find.byType(DeleteAccountTile)))
        .read(activeCallProvider.notifier)
        .set(call);

void main() {
  Future<void> pump(
    WidgetTester tester, {
    Client? client,
    FakeCallSession? activeCall,
    LiveLocationSharing? sharing,
    Future<AccountCapabilities>? capabilities,
  }) async {
    final liveLocation = sharing ?? _sharing(LiveLocationTestClient());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          if (client != null) matrixClientProvider.overrideWithValue(client),
          accountCapabilitiesProvider.overrideWith(
            (ref) => capabilities ?? Future.value(const AccountCapabilities()),
          ),
          liveLocationSharingProvider.overrideWith((ref) {
            ref.onDispose(liveLocation.dispose);
            return liveLocation;
          }),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ListView(children: const [DeleteAccountTile()])),
        ),
      ),
    );
    await tester.pump();
    if (activeCall != null) answer(tester, activeCall);
  }

  testWidgets('tapping warns before anything else', (tester) async {
    await pump(tester);

    await tester.tap(find.text('Delete account'));
    await tester.pumpAndSettle();

    expect(find.text('Delete your account?'), findsOneWidget);
    expect(find.textContaining('nobody can undo this'), findsOneWidget);
    expect(
      find.textContaining('erases everything it stored on this device'),
      findsOneWidget,
    );
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);
  });

  testWidgets('cancelling the warning leaves the account alone', (
    tester,
  ) async {
    await pump(tester);

    await tester.tap(find.text('Delete account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('Delete your account?'), findsNothing);
    expect(find.byType(TextField), findsNothing);
  });

  group('type-to-confirm', () {
    testWidgets('shows the username, not the full Matrix ID', (tester) async {
      await pump(tester, client: buildTestClient(userId: '@alice:example.org'));

      await tester.tap(find.text('Delete account'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(find.text('Type your username to confirm: alice'), findsOneWidget);
      expect(find.textContaining('@alice:example.org'), findsNothing);
      expect(find.textContaining('example.org'), findsNothing);
    });

    testWidgets(
      'Delete account stays disabled until the username matches exactly',
      (tester) async {
        await pump(
          tester,
          client: buildTestClient(userId: '@alice:example.org'),
        );

        await tester.tap(find.text('Delete account'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();

        Finder deleteButton() =>
            find.widgetWithText(TextButton, 'Delete account');

        expect(tester.widget<TextButton>(deleteButton()).onPressed, isNull);

        await tester.enterText(find.byType(TextField), 'alic');
        await tester.pump();
        expect(tester.widget<TextButton>(deleteButton()).onPressed, isNull);

        await tester.enterText(find.byType(TextField), '@alice:example.org');
        await tester.pump();
        expect(tester.widget<TextButton>(deleteButton()).onPressed, isNull);

        await tester.enterText(find.byType(TextField), 'alice');
        await tester.pump();
        expect(tester.widget<TextButton>(deleteButton()).onPressed, isNotNull);
      },
    );

    testWidgets('cancelling here leaves the account alone too', (tester) async {
      await pump(tester, client: buildTestClient(userId: '@alice:example.org'));

      await tester.tap(find.text('Delete account'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.byType(TextField), findsNothing);
    });
  });

  testWidgets('a username typed with a trailing space still matches', (
    tester,
  ) async {
    await pump(tester, client: buildTestClient(userId: '@alice:example.org'));

    await tester.tap(find.text('Delete account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'alice ');
    await tester.pump();

    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Delete account'))
          .onPressed,
      isNotNull,
    );
  });

  group('after the username matches', () {
    late LiveLocationTestClient sharingClient;
    late LiveLocationSharing sharing;
    late _DeactivatingClient client;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      sharingClient = LiveLocationTestClient();
      sharingClient.rooms.add(
        LiveLocationTestRoom(
          id: const RoomId('!family:x'),
          client: sharingClient,
        ),
      );
      sharing = _sharing(sharingClient);
      client = _DeactivatingClient(sharingClient.journal);
      silenceMethodChannels(const ['zuno/background_sync']);
    });

    Future<FakeCallSession> call() async => FakeCallSession(
      room: await buildCallRoom(),
      kind: CallKind.voice,
      journal: client.journal,
    );

    Future<void> share() => sharing.start(
      sharingClient.getRoomById(const RoomId('!family:x'))!,
      LiveLocationDuration.hour,
      LivePosition(
        geo: const GeoUri(latitude: 1, longitude: 2),
        at: clock.now(),
      ),
    );

    Future<void> reachPassword(
      WidgetTester tester, {
      FakeCallSession? activeCall,
    }) async {
      await pump(
        tester,
        client: client,
        activeCall: activeCall,
        sharing: sharing,
      );
      await tester.tap(find.text('Delete account'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'alice');
      await tester.pump();
      await tester.tap(find.widgetWithText(TextButton, 'Delete account'));
      await tester.pumpAndSettle();
    }

    Future<void> enterPassword(WidgetTester tester, String password) async {
      await tester.enterText(find.byType(TextField), password);
      await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
      await tester.pumpAndSettle();
    }

    Future<void> untilDeleted(WidgetTester tester) => tester.pumpAndSettle();

    testWidgets('asks for the password, erases the account, then clears '
        'this device', (tester) async {
      await reachPassword(tester);

      expect(
        find.text('Confirm your password to delete your account'),
        findsOneWidget,
      );

      await enterPassword(tester, 'hunter2');
      await untilDeleted(tester);

      expect(client.passwords, ['hunter2']);
      expect(client.erasures, [true]);
      expect(client.clears, [SessionClearReason.logout]);
    });

    testWidgets('a call in progress ends once the password is in, before '
        'the account goes', (tester) async {
      await reachPassword(tester, activeCall: await call());
      expect(client.journal, isEmpty);

      await enterPassword(tester, 'hunter2');
      await untilDeleted(tester);

      expect(client.journal, ['call ended', 'deactivated']);
    });

    testWidgets('a call answered while the password prompt is open still '
        'ends before the account goes', (tester) async {
      await reachPassword(tester);
      answer(tester, await call());

      await enterPassword(tester, 'hunter2');
      await untilDeleted(tester);

      expect(client.journal, ['call ended', 'deactivated']);
    });

    testWidgets('a live share stops once the password is in, before the '
        'account goes', (tester) async {
      await share();
      await reachPassword(tester);

      await enterPassword(tester, 'hunter2');
      await untilDeleted(tester);

      expect(client.journal, [
        'share published',
        'share cleared',
        'deactivated',
      ]);
    });

    testWidgets('cancelling the password leaves the call and the share alone', (
      tester,
    ) async {
      await share();
      await reachPassword(tester, activeCall: await call());

      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      expect(client.journal, ['share published']);
      expect(sharing.shares.value, isNotEmpty);
    });

    for (final (name, inCall, sharingNow, notice) in [
      (
        'the password prompt says what confirming ends, and only while '
            'something is live',
        true,
        true,
        'Confirming ends your call and stops sharing your location, even '
            'if the password is wrong.',
      ),
      (
        'with only a call, the prompt names only the call',
        true,
        false,
        'Confirming ends your call, even if the password is wrong.',
      ),
      (
        'with only a share, the prompt names only the share',
        false,
        true,
        'Confirming stops sharing your location, even if the password is '
            'wrong.',
      ),
    ]) {
      testWidgets(name, (tester) async {
        if (sharingNow) await share();
        await reachPassword(tester, activeCall: inCall ? await call() : null);

        expect(find.text(notice), findsOneWidget);
      });
    }

    testWidgets('with nothing live, the prompt asks only for the password', (
      tester,
    ) async {
      await reachPassword(tester);

      expect(find.textContaining('Confirming'), findsNothing);
    });

    testWidgets('a wrong password has already ended the call, but Cancel then '
        'keeps the account', (tester) async {
      client.refusals.add(uiaPasswordChallenge(errcode: 'M_FORBIDDEN'));
      await reachPassword(tester, activeCall: await call());

      await enterPassword(tester, 'wrong');
      expect(find.text('Wrong password.'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      expect(client.journal, ['call ended']);
      expect(client.clears, isEmpty);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('cancelling the password deletes nothing, quietly', (
      tester,
    ) async {
      await reachPassword(tester);

      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      expect(client.passwords, isEmpty);
      expect(client.clears, isEmpty);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('no connection says so', (tester) async {
      client.refusals.add(const SocketException('offline'));
      await reachPassword(tester);

      await enterPassword(tester, 'hunter2');

      expect(
        find.text('Cannot connect. Check your connection and try again.'),
        findsOneWidget,
      );
      expect(client.clears, isEmpty);
    });

    testWidgets('once done, it stops answering password prompts', (
      tester,
    ) async {
      await reachPassword(tester);
      await enterPassword(tester, 'hunter2');
      await untilDeleted(tester);

      client.onUiaRequest.add(
        UiaRequest(request: (auth) async => throw uiaPasswordChallenge()),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
    });
  });

  group('on a server with an account page', () {
    late _DeactivatingClient client;

    setUp(() => client = _DeactivatingClient([]));

    Future<void> openWarning(
      WidgetTester tester, {
      Set<AccountManagementActionsSupported> actions = _masActions,
    }) async {
      await pump(
        tester,
        client: client,
        capabilities: Future.value(_withAccountPage(actions)),
      );
      await tester.tap(find.text('Delete account'));
      await tester.pumpAndSettle();
    }

    testWidgets('OAuth server deletes on the account page', (tester) async {
      final launched = mockSignInBrowser();
      await openWarning(tester);

      expect(find.text('Delete your account?'), findsOneWidget);
      expect(
        find.text(
          "You delete your account on example.org's account page. Zuno "
          'signs you out once it is gone.',
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(launched, [_accountPage]);
      expect(find.byType(TextField), findsNothing);
      expect(client.deactivateCalls, 0);
      expect(client.clears, isEmpty);
    });

    testWidgets('an advertised deletion opens straight to it', (tester) async {
      final launched = mockSignInBrowser();
      await openWarning(
        tester,
        actions: {
          ..._masActions,
          AccountManagementActionsSupported.orgMatrixAccountDeactivate,
        },
      );

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(launched, ['$_accountPage?action=org.matrix.account_deactivate']);
    });

    testWidgets('cancelling opens nothing', (tester) async {
      final launched = mockSignInBrowser();
      await openWarning(tester);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(launched, isEmpty);
      expect(client.deactivateCalls, 0);
    });

    testWidgets('an account page that does not open says where to go', (
      tester,
    ) async {
      mockSignInBrowser(answer: noSignInBrowser);
      await openWarning(tester);

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Link not opened. Visit account.example.org/account/ in a browser.',
        ),
        findsOneWidget,
      );
      expect(client.deactivateCalls, 0);
    });
  });

  group('while the account capabilities load', () {
    ListTile tile(WidgetTester tester) => tester.widget<ListTile>(
      find.widgetWithText(ListTile, 'Delete account'),
    );

    testWidgets('a tap does nothing and the tile is disabled', (tester) async {
      final launched = mockSignInBrowser();
      final answer = Completer<AccountCapabilities>();
      await pump(
        tester,
        client: _DeactivatingClient([]),
        capabilities: answer.future,
      );

      expect(tile(tester).enabled, isFalse);
      await tester.tap(find.text('Delete account'), warnIfMissed: false);
      answer.complete(_withAccountPage(_masActions));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(launched, isEmpty);
      expect(tile(tester).enabled, isTrue);
    });

    testWidgets('quick taps while loading open no dialog, and one tap once '
        'loaded opens one', (tester) async {
      final answer = Completer<AccountCapabilities>();
      await pump(
        tester,
        client: _DeactivatingClient([]),
        capabilities: answer.future,
      );

      await tester.tap(find.text('Delete account'), warnIfMissed: false);
      await tester.tap(find.text('Delete account'), warnIfMissed: false);
      answer.complete(_withAccountPage(_masActions));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);

      await tester.tap(find.text('Delete account'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
    });

    testWidgets('an answer that failed keeps the password flow', (
      tester,
    ) async {
      final launched = mockSignInBrowser();
      await pump(
        tester,
        client: _DeactivatingClient([]),
        capabilities: Future<AccountCapabilities>.error(
          StateError('unreadable'),
        )..ignore(),
      );

      await tester.tap(find.text('Delete account'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(find.text('Type your username to confirm: alice'), findsOneWidget);
      expect(launched, isEmpty);
    });
  });
}
