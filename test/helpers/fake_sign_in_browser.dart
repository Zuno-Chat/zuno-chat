import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_web_auth_2_platform_interface/flutter_web_auth_2_platform_interface.dart';

typedef SignInBrowserOpening = ({
  String url,
  String callbackScheme,
  Map<String, dynamic> options,
});

typedef SignInBrowserAnswer = Future<String> Function(
  SignInBrowserOpening opening,
);

final class _FakeSignInBrowser extends FlutterWebAuth2Platform {
  _FakeSignInBrowser(this._answer);

  final SignInBrowserAnswer _answer;
  final opened = <String>[];

  @override
  Future<String> authenticate({
    required String url,
    required String callbackUrlScheme,
    required Map<String, dynamic> options,
  }) {
    opened.add(url);
    return _answer((
      url: url,
      callbackScheme: callbackUrlScheme,
      options: options,
    ));
  }

  @override
  Future<void> clearAllDanglingCalls() async {}
}

List<String> mockSignInBrowser({SignInBrowserAnswer answer = _cancelled}) {
  final original = FlutterWebAuth2Platform.instance;
  final browser = _FakeSignInBrowser(answer);
  FlutterWebAuth2Platform.instance = browser;
  addTearDown(() => FlutterWebAuth2Platform.instance = original);
  return browser.opened;
}

Future<String> _cancelled(SignInBrowserOpening _) async =>
    throw PlatformException(code: 'CANCELED');

Future<String> noSignInBrowser(SignInBrowserOpening _) async =>
    throw PlatformException(code: 'NO_BROWSER');
