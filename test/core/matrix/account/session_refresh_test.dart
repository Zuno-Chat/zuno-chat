import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';
import 'package:zuno/core/matrix/account/session_refresh.dart';
import 'package:zuno/core/matrix/client/zuno_client.dart';
import 'package:zuno/core/matrix/http/refresh_deadline_http_client.dart';

import '../../../helpers/fake_http.dart';
import '../../../helpers/fake_matrix.dart';
import '../../../helpers/oauth_server.dart';

class _ClientRowDatabase extends FakeDatabaseApi with MediaCapableDatabase {
  _ClientRowDatabase({String? refreshToken, String? oidcClientId}) {
    if (refreshToken != null) row['refresh_token'] = refreshToken;
    if (oidcClientId != null) row['oidc_client_id'] = oidcClientId;
  }

  final Map<String, dynamic> row = {'token': 'a0'};

  @override
  Future<Map<String, dynamic>?> getClient(String name) async => Map.of(row);

  @override
  Future<void> storeClient({
    required String homeserverUrl,
    required String token,
    DateTime? tokenExpiresAt,
    String? refreshToken,
    required String userId,
    String? deviceId,
    String? deviceName,
    String? prevBatch,
    String? olmAccount,
    String? oidcClientId,
  }) async {
    row['token'] = token;
    row['refresh_token'] = refreshToken;
    row['token_expires_at'] = tokenExpiresAt?.millisecondsSinceEpoch.toString();
  }

  @override
  Future<void> clear() async => row.clear();

  void storeToken(String token, {required DateTime expiresAt}) => row
    ..['token'] = token
    ..['token_expires_at'] = '${expiresAt.millisecondsSinceEpoch}';
}

class _StaleMetadataDatabase extends _ClientRowDatabase {
  _StaleMetadataDatabase()
    : super(refreshToken: 'r0', oidcClientId: 'client-1');

  @override
  Future<({Map<String, Object?> content, DateTime savedAt})?>
  getCustomCacheObject(String cacheKey) async => (
    content: oauthMetadata,
    savedAt: clock.now().subtract(const Duration(days: 10)),
  );
}

class _StalledMetadataServer extends http.BaseClient {
  final tokenRequests = <String>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.path == '/_matrix/client/v1/auth_metadata') {
      final never = Completer<http.StreamedResponse>();
      if (request case http.Abortable(:final abortTrigger?)) {
        unawaited(
          abortTrigger.whenComplete(
            () =>
                never.completeError(http.RequestAbortedException(request.url)),
          ),
        );
      }
      return never.future;
    }
    tokenRequests.add(await request.finalize().bytesToString());
    return http.StreamedResponse(
      fakeTimeBody(
        utf8.encode(
          jsonEncode({
            'access_token': 'a1',
            'token_type': 'Bearer',
            'refresh_token': 'r1',
            'expires_in': 300,
          }),
        ),
      ),
      200,
    );
  }
}

class _HeldRefreshes extends http.BaseClient {
  final sent = <String>[];
  final _answers = <Completer<http.StreamedResponse>>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = await request.finalize().bytesToString();
    sent.add((jsonDecode(body) as Map)['refresh_token'] as String);
    final answer = Completer<http.StreamedResponse>();
    _answers.add(answer);
    if (request case http.Abortable(:final abortTrigger?)) {
      unawaited(
        abortTrigger.whenComplete(() {
          if (!answer.isCompleted) {
            answer.completeError(http.RequestAbortedException(request.url));
          }
        }),
      );
    }
    return answer.future;
  }

  void answer(int index, {required String access, required String refresh}) {
    final answer = _answers[index];
    if (answer.isCompleted) return;
    answer.complete(
      http.StreamedResponse(
        fakeTimeBody(_granted(access, refresh).bodyBytes),
        200,
      ),
    );
  }
}

http.Response _json(int status, Map<String, Object?> body) =>
    http.Response(jsonEncode(body), status);

String _sentRefreshToken(http.Request request) =>
    (jsonDecode(request.body) as Map)['refresh_token'] as String;

Client _client(_ClientRowDatabase database, FakeHttpClient server) =>
    buildTestClient(
        userId: '@alice:example.org',
        deviceId: 'DEVICE',
        httpClient: server,
        database: database,
      )
      ..homeserver = Uri.parse('https://example.org')
      ..accessToken = 'a0';

class _SessionClient extends ZunoClient {
  _SessionClient(_ClientRowDatabase database, http.Client server)
    : super(
        'test',
        database: database,
        httpClient: server,
        onSoftLogout: refreshSession,
      ) {
    userID = UserId('@alice:example.org');
    homeserver = Uri.parse('https://example.org');
  }

  @override
  DeviceId? get deviceID => const DeviceId('DEVICE');
}

_SessionClient _expiring(_ClientRowDatabase database, http.Client server) =>
    _SessionClient(database, server)..adoptAccessToken('a0', clock.now());

http.Response _granted(String access, String refresh) => _json(200, {
  'access_token': access,
  'refresh_token': refresh,
  'expires_in_ms': 86400000,
});

void main() {
  group('one refresher per session', () {
    test('two clients due a refresh at once ask the server once, and the '
        'second takes the token the first saved', () async {
      final database = _ClientRowDatabase(refreshToken: 'r0');
      final sent = <String>[];
      final server = FakeHttpClient((request) async {
        sent.add(_sentRefreshToken(request));
        return _granted('a1', 'r1');
      });
      final app = _expiring(database, server);
      final push = _expiring(database, server);

      await Future.wait([
        app.ensureNotSoftLoggedOut(),
        push.ensureNotSoftLoggedOut(),
      ]);

      expect(sent, ['r0']);
      expect(app.accessToken, 'a1');
      expect(push.accessToken, 'a1');
      expect(
        push.accessTokenExpiresAt?.millisecondsSinceEpoch,
        app.accessTokenExpiresAt?.millisecondsSinceEpoch,
      );
      expect(database.row['refresh_token'], 'r1');
    });

    test('a token another client saved is taken without asking the server, '
        'even by a client whose own token has not expired', () async {
      final database = _ClientRowDatabase(refreshToken: 'r1');
      final expiresAt = clock.now().add(const Duration(hours: 1));
      database.storeToken('a1', expiresAt: expiresAt);
      var requests = 0;
      final server = FakeHttpClient((request) async {
        requests++;
        return _granted('a2', 'r2');
      });
      final client = _SessionClient(database, server)
        ..adoptAccessToken('a0', clock.now().add(const Duration(hours: 2)));

      await refreshSession(client);

      expect(requests, 0);
      expect(client.accessToken, 'a1');
      expect(
        client.accessTokenExpiresAt?.millisecondsSinceEpoch,
        expiresAt.millisecondsSinceEpoch,
      );
    });

    test('a saved token that is about to expire too is refreshed, not '
        'taken', () async {
      final database = _ClientRowDatabase(refreshToken: 'r1');
      database.storeToken(
        'a1',
        expiresAt: clock.now().add(const Duration(seconds: 30)),
      );
      final sent = <String>[];
      final server = FakeHttpClient((request) async {
        sent.add(_sentRefreshToken(request));
        return _granted('a2', 'r2');
      });
      final client = _expiring(database, server);

      await refreshSession(client);

      expect(sent, ['r1']);
      expect(client.accessToken, 'a2');
    });

    test('a client closed during its refresh saves the new token before it '
        'finishes closing', () async {
      final database = _ClientRowDatabase(refreshToken: 'r0');
      final server = _HeldRefreshes();
      final client = _expiring(database, server);
      unawaited(client.ensureNotSoftLoggedOut());
      await pumpEventQueue();

      var closed = false;
      unawaited(
        client.dispose(closeDatabase: false).then((_) => closed = true),
      );
      await pumpEventQueue();
      expect(closed, isFalse);

      server.answer(0, access: 'a1', refresh: 'r1');
      await pumpEventQueue();

      expect(closed, isTrue);
      expect(database.row['refresh_token'], 'r1');
    });

    test('a closed client asks the server for nothing', () async {
      final database = _ClientRowDatabase(refreshToken: 'r0');
      var requests = 0;
      final server = FakeHttpClient((request) async {
        requests++;
        return _granted('a1', 'r1');
      });
      final client = _expiring(database, server);

      await client.dispose(closeDatabase: false);
      await client.ensureNotSoftLoggedOut();

      expect(requests, 0);
      expect(database.row['refresh_token'], 'r0');
    });
  });

  test(
    'a refused refresh with nothing newer stored ends the session',
    () async {
      final database = _ClientRowDatabase(refreshToken: 'r0');
      var requests = 0;
      final server = FakeHttpClient((request) async {
        requests++;
        return _json(401, {'errcode': 'M_UNKNOWN_TOKEN'});
      });
      final client = _client(database, server);

      await expectLater(
        refreshSession(client),
        throwsA(
          isA<SessionEnded>().having((e) => e.code, 'code', 'M_UNKNOWN_TOKEN'),
        ),
      );
      expect(requests, 1);
      expect(client.isLogged(), isFalse);
    },
  );

  test(
    'a session ended by a failed refresh never blocks the next sign-in',
    () async {
      final database = _ClientRowDatabase();
      final sent = <String>[];
      final server = FakeHttpClient((request) async {
        sent.add(_sentRefreshToken(request));
        return _granted('a2', 'r2');
      });
      final client = _expiring(database, server);

      await client.ensureNotSoftLoggedOut();
      expect(client.isLogged(), isFalse);
      expect(client.onLoginStateChanged.value, LoginState.loggedOut);

      client
        ..userID = UserId('@alice:example.org')
        ..homeserver = Uri.parse('https://example.org')
        ..adoptAccessToken('a1', clock.now());
      database.row['refresh_token'] = 'r1';
      await client.ensureNotSoftLoggedOut();

      expect(sent, ['r1']);
      expect(client.accessToken, 'a2');
      expect(database.row['refresh_token'], 'r2');
    },
  );

  test(
    'a refresh failure is wrapped with its errcode and nothing else',
    () async {
      final database = _ClientRowDatabase(refreshToken: 'r0');
      final server = FakeHttpClient(
        (request) async =>
            _json(500, {'errcode': 'M_UNKNOWN', 'error': 'secret detail'}),
      );
      final client = _client(database, server);

      await expectLater(
        refreshSession(client),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            'Exception: Token refresh failed: M_UNKNOWN',
          ),
        ),
      );
    },
  );

  for (final (label, answer) in <(String, http.Response Function())>[
    ('rate limit', () => _json(429, {'errcode': 'M_LIMIT_EXCEEDED'})),
    ('server error', () => _json(500, {'errcode': 'M_UNKNOWN'})),
    ('network failure', () => throw http.ClientException('offline')),
  ]) {
    test('a $label during refresh is not treated as a dead session', () async {
      final database = _ClientRowDatabase(refreshToken: 'r0');
      var requests = 0;
      final server = FakeHttpClient((request) async {
        requests++;
        return answer();
      });
      final client = _client(database, server);

      await expectLater(
        refreshSession(client),
        throwsA(isNot(isA<MatrixException>())),
      );
      expect(requests, 1);
      expect(client.isLogged(), isTrue);
    });
  }

  group('a refresh the server does not answer', () {
    late _ClientRowDatabase database;
    late _HeldRefreshes server;
    late Client client;

    setUp(() {
      database = _ClientRowDatabase(refreshToken: 'r0');
      server = _HeldRefreshes();
      client = _expiring(database, RefreshDeadlineHttpClient(server));
    });

    test('is given up at its deadline, and what waits on it carries on with '
        'the session kept', () {
      fakeAsync((async) {
        var carriedOn = false;
        unawaited(
          client.ensureNotSoftLoggedOut().then((_) => carriedOn = true),
        );

        async.elapse(refreshBound - const Duration(milliseconds: 1));
        expect(carriedOn, isFalse);

        async.elapse(const Duration(milliseconds: 1));
        expect(carriedOn, isTrue);
        expect(client.accessToken, 'a0');
        expect(database.row['refresh_token'], 'r0');
      });
    });

    test('an OAuth refresh whose stale metadata request is never answered '
        'is given up at the deadline and carries on with the cached '
        'metadata', () {
      fakeAsync((async) {
        final database = _StaleMetadataDatabase();
        final oauthServer = _StalledMetadataServer();
        final oauthClient = _expiring(
          database,
          RefreshDeadlineHttpClient(oauthServer),
        );
        var carriedOn = false;
        unawaited(
          oauthClient.ensureNotSoftLoggedOut().then((_) => carriedOn = true),
        );

        async.elapse(refreshBound - const Duration(milliseconds: 1));
        expect(carriedOn, isFalse);

        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(carriedOn, isTrue);
        expect(oauthServer.tokenRequests, hasLength(1));
        expect(oauthClient.accessToken, 'a1');
        expect(database.row['refresh_token'], 'r1');
      });
    });

    test('never lands later over the refresh that followed it', () async {
      final quick = _expiring(
        database,
        RefreshDeadlineHttpClient(
          server,
          deadline: const Duration(milliseconds: 20),
        ),
      );

      await quick.ensureNotSoftLoggedOut();
      final second = quick.ensureNotSoftLoggedOut();
      await pumpEventQueue();
      server.answer(1, access: 'a2', refresh: 'r2');
      await second;
      server.answer(0, access: 'a1', refresh: 'r1');
      await pumpEventQueue();

      expect(server.sent, ['r0', 'r0']);
      expect(quick.accessToken, 'a2');
      expect(database.row['refresh_token'], 'r2');
    });
  });

  group('an OAuth session', () {
    late _ClientRowDatabase database;
    late List<http.Request> tokenRequests;
    late FakeHttpClient server;
    late Client client;
    late http.Response Function(Map<String, String> form) tokenAnswer;

    http.Response granted(String access, String refresh) => _json(200, {
      'access_token': access,
      'token_type': 'Bearer',
      'refresh_token': refresh,
      'expires_in': 300,
    });

    setUp(() {
      database = _ClientRowDatabase(
        refreshToken: 'r0',
        oidcClientId: 'client-1',
      );
      tokenRequests = [];
      tokenAnswer = (_) => granted('a1', 'r1');
      server = FakeHttpClient((request) async {
        if (request.url.path == '/_matrix/client/v1/auth_metadata') {
          return _json(200, oauthMetadata);
        }
        if (request.url.path == '/token') {
          tokenRequests.add(request);
          return tokenAnswer(Uri.splitQueryString(request.body));
        }
        return _json(404, {'errcode': 'M_NOT_FOUND'});
      });
      client = _client(database, server);
    });

    test(
      'an OAuth refresh posts the refresh grant with the client id',
      () async {
        await refreshSession(client);

        final form = Uri.splitQueryString(tokenRequests.single.body);
        expect(form, {
          'grant_type': 'refresh_token',
          'refresh_token': 'r0',
          'client_id': 'client-1',
        });
        expect(client.accessToken, 'a1');
        expect(database.row['refresh_token'], 'r1');
      },
    );

    test('invalid_grant ends the session', () async {
      tokenAnswer = (_) => _json(400, {'error': 'invalid_grant'});

      await expectLater(
        refreshSession(client),
        throwsA(
          isA<SessionEnded>().having((e) => e.code, 'code', 'invalid_grant'),
        ),
      );
      expect(tokenRequests, hasLength(1));
      expect(client.isLogged(), isFalse);
    });

    test('server_error is wrapped, not rethrown', () async {
      tokenAnswer = (_) => _json(400, {'error': 'server_error'});

      await expectLater(
        refreshSession(client),
        throwsA(
          isA<Exception>()
              .having(
                (e) => e,
                'not an OidcException',
                isNot(isA<OidcException>()),
              )
              .having(
                (e) => e.toString(),
                'message',
                'Exception: Token refresh failed: server_error',
              ),
        ),
      );
      expect(tokenRequests, hasLength(1));
    });
  });

  test('a client already signed out never reaches the handler, though its old '
      'token expiry is left', () async {
    var handled = 0;
    final client = ExpiringTokenClient()..onSoftLogout = (_) async => handled++;

    await client.ensureNotSoftLoggedOut();

    expect(client.isLogged(), isFalse);
    expect(handled, 0);
  });

  test('a session with no refresh token is ended, not retried', () async {
    final database = _ClientRowDatabase();
    var requests = 0;
    final server = FakeHttpClient((request) async {
      requests++;
      return _json(200, {});
    });
    final client = _client(database, server);

    await expectLater(refreshSession(client), throwsA(isA<SessionEnded>()));
    expect(requests, 0);
    expect(client.isLogged(), isFalse);
  });
}
