import 'package:clock/clock.dart';
import 'package:matrix/matrix.dart';

import '../client/zuno_client.dart';
import 'session_refresh_lock.dart';

class SessionEnded implements Exception {
  const SessionEnded(this.code);

  final String code;

  @override
  String toString() => 'Session ended: $code';
}

const _takenOnlyIfFreshFor = Duration(minutes: 1);

Future<void> refreshSession(Client client) =>
    SessionRefreshLock.instance.hold(() => _refreshOrTakeSaved(client));

Future<void> _refreshOrTakeSaved(Client client) async {
  final stored = await client.database.getClient(client.clientName);
  if (stored?.tryGet<String>('refresh_token') == null) {
    return _endSession(client, 'no refresh token stored');
  }
  if (client is ZunoClient && _takeSavedToken(client, stored!)) return;
  final refusal = await _refusalOf(client);
  if (refusal != null) return _endSession(client, refusal);
}

bool _takeSavedToken(ZunoClient client, Map<String, dynamic> stored) {
  final token = stored.tryGet<String>('token');
  if (token == null || token == client.accessToken) return false;
  final expiresAtMs = int.tryParse(
    stored.tryGet<String>('token_expires_at') ?? '',
  );
  final expiresAt = expiresAtMs == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(expiresAtMs);
  if (expiresAt != null &&
      expiresAt.difference(clock.now()) <= _takenOnlyIfFreshFor) {
    return false;
  }
  client.adoptAccessToken(token, expiresAt);
  return true;
}

Future<void> _endSession(Client client, String code) async {
  await client.clear(reason: SessionClearReason.softLogoutRefreshFailed);
  throw SessionEnded(code);
}

Future<String?> _refusalOf(Client client) async {
  try {
    await client.refreshAccessToken();
    return null;
  } catch (e, stack) {
    final code = _failureCode(e);
    if (code == null) rethrow;
    if (_isRefusal(e)) return code;
    Error.throwWithStackTrace(Exception('Token refresh failed: $code'), stack);
  }
}

bool _isRefusal(Object failure) => switch (failure) {
  MatrixException(:final error) =>
    error == MatrixError.M_UNKNOWN_TOKEN || error == MatrixError.M_FORBIDDEN,
  OidcException(:final error) => error == 'invalid_grant',
  _ => false,
};

String? _failureCode(Object failure) => switch (failure) {
  MatrixException(:final errcode) => errcode,
  OidcException(:final error) => error,
  _ => null,
};
