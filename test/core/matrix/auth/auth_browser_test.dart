import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zuno/core/matrix/auth/auth_browser.dart';

import '../../../helpers/fake_sign_in_browser.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final authorization = Uri.parse('https://auth.example.org/authorize?x=1');

  test('returns the callback', () async {
    final openings = <SignInBrowserOpening>[];
    mockSignInBrowser(
      answer: (opening) async {
        openings.add(opening);
        return 'chat.zuno:/oauth?code=c&state=s';
      },
    );

    final callback = await systemAuthBrowser(authorization, 'chat.zuno');

    expect(callback, Uri.parse('chat.zuno:/oauth?code=c&state=s'));
    final opening = openings.single;
    expect(opening.url, authorization.toString());
    expect(opening.callbackScheme, 'chat.zuno');
    expect(opening.options['preferEphemeral'], isTrue);
  });

  test('a malformed callback fails without carrying it', () async {
    mockSignInBrowser(
      answer: (_) async => 'chat.zuno://[bad?code=secret&state=s',
    );

    await expectLater(
      systemAuthBrowser(authorization, 'chat.zuno'),
      throwsA(
        isA<OAuthSignInFailed>()
            .having((e) => e.reason, 'reason', 'bad_callback')
            .having((e) => e.toString(), 'text', isNot(contains('secret'))),
      ),
    );
  });

  test('cancel maps to OAuthSignInCancelled', () async {
    mockSignInBrowser();

    await expectLater(
      systemAuthBrowser(authorization, 'chat.zuno'),
      throwsA(isA<OAuthSignInCancelled>()),
    );
  });

  test('no browser maps to AuthBrowserUnavailable', () async {
    mockSignInBrowser(answer: noSignInBrowser);

    await expectLater(
      systemAuthBrowser(authorization, 'chat.zuno'),
      throwsA(isA<AuthBrowserUnavailable>()),
    );
  });

  test('other failures map to OAuthSignInFailed', () async {
    for (final code in ['EUNKNOWN', 'FAILED', 'SECURITY_EXCEPTION']) {
      mockSignInBrowser(
        answer: (_) async => throw PlatformException(code: code),
      );

      await expectLater(
        systemAuthBrowser(authorization, 'chat.zuno'),
        throwsA(
          isA<OAuthSignInFailed>().having((e) => e.reason, 'reason', code),
        ),
      );
    }
  });

  group('a page shown until it is closed', () {
    final page = Uri.parse('https://auth.example.org/account/');

    test('is shown once and counts as shown when closed', () async {
      final shown = <(Uri, String)>[];

      final result = await showUntilClosed(
        (uri, scheme) async {
          shown.add((uri, scheme));
          throw const OAuthSignInCancelled();
        },
        page,
        callbackScheme: 'chat.zuno',
      );

      expect(result, isTrue);
      expect(shown, [(page, 'chat.zuno')]);
    });

    test('with no browser counts as not shown', () async {
      final result = await showUntilClosed(
        (_, _) async => throw const AuthBrowserUnavailable(),
        page,
        callbackScheme: 'chat.zuno',
      );

      expect(result, isFalse);
    });

    test('passes any other failure on', () async {
      await expectLater(
        showUntilClosed(
          (_, _) async => throw const OAuthSignInFailed('EUNKNOWN'),
          page,
          callbackScheme: 'chat.zuno',
        ),
        throwsA(isA<OAuthSignInFailed>()),
      );
    });
  });

  test('the reason reaches the reports and nothing else does', () {
    expect(
      const OAuthSignInFailed('EUNKNOWN').toString(),
      'OAuthSignInFailed(EUNKNOWN)',
    );
  });
}
