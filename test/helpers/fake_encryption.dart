import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/encryption.dart';
import 'package:matrix/encryption/olm_manager.dart';
import 'package:matrix/encryption/utils/ssss_cache.dart';
import 'package:matrix/matrix.dart';
import 'package:zuno/core/matrix/client/zuno_client.dart';

import 'fake_http.dart';
import 'fake_matrix.dart';

class EncryptionDatabase extends FakeDatabaseApi {
  final secretCacheReads = <String>[];
  final heldSecretCacheReads = <String, Completer<Null>>{};
  final verifiedCrossSigningKeys = <String, bool>{};
  final refusingUsers = <String>{};
  void Function(DeviceKeysList stored)? onStore;
  final cachedSecrets = <String>{};

  @override
  Future<SSSSCache?> getSSSSCache(String type) {
    secretCacheReads.add(type);
    final held = heldSecretCacheReads[type]?.future;
    if (held != null) return held;
    return Future.value(
      cachedSecrets.contains(type)
          ? SSSSCache(
              type: type,
              keyId: 'KEY',
              ciphertext: 'ciphertext',
              content: 'secret',
            )
          : null,
    );
  }

  @override
  Future<void> storeDeviceKeysList(DeviceKeysList deviceKeysList) async {
    final userId = deviceKeysList.userId;
    if (refusingUsers.contains(userId)) throw StateError('database locked');
    verifiedCrossSigningKeys[userId] =
        deviceKeysList.masterKey?.directVerified ?? false;
    onStore?.call(deviceKeysList);
  }
}

class EncryptedTestClient extends Client {
  EncryptedTestClient({String? userId, this.testDeviceId, super.httpClient})
    : super(
        'test',
        database: EncryptionDatabase(),
        importantStateEvents: {...zunoImportantStateEvents},
      ) {
    if (userId != null) userID = UserId(userId);
  }

  final String? testDeviceId;

  late final Encryption realEncryption = Encryption(client: this);

  EncryptionDatabase get encryptionDatabase => database as EncryptionDatabase;

  @override
  Encryption? get encryption => realEncryption;

  @override
  DeviceId? get deviceID => switch (testDeviceId) {
    final id? => DeviceId(id),
    null => null,
  };

  void storeSecretOnServer(String type) => accountData[type] = BasicEvent(
    type: type,
    content: {
      'encrypted': {
        'KEY': {'iv': 'iv', 'ciphertext': 'ciphertext', 'mac': 'mac'},
      },
    },
  );

  void setUpRecovery({bool withKeyBackup = true}) {
    for (final type in [
      EventTypes.CrossSigningMasterKey,
      EventTypes.CrossSigningSelfSigning,
      EventTypes.CrossSigningUserSigning,
      if (withKeyBackup) EventTypes.MegolmBackup,
    ]) {
      storeSecretOnServer(type);
    }
  }

  void unlockRecovery() => encryptionDatabase.cachedSecrets.addAll([
    EventTypes.CrossSigningSelfSigning,
    EventTypes.CrossSigningUserSigning,
    EventTypes.MegolmBackup,
  ]);
}

class FakeRoomDecryption extends Fake implements Encryption {
  FakeRoomDecryption({this.keepsKeys = false});

  final bool keepsKeys;
  final decrypted = <Event>[];
  final storedAfterDecrypt = <bool>[];

  int get attempts => storedAfterDecrypt.length;

  @override
  bool get enabled => true;

  @override
  late final OlmManager olmManager = OlmManager(this);

  @override
  void handleDeviceOneTimeKeysCount(
    Map<String, int>? countJson,
    List<String>? unusedFallbackKeyTypes,
  ) {}

  @override
  Future<void> handleEventUpdate(Event event, EventUpdateType type) async {}

  void keyArrives(Room room, {Event? opens, String sessionId = 'session'}) {
    if (opens != null) decrypted.add(opens);
    room.onSessionKeyReceived.add(sessionId);
  }

  @override
  Future<Event> decryptRoomEvent(
    Event event, {
    bool store = false,
    EventUpdateType updateType = EventUpdateType.timeline,
    bool waitForKeyBackupAndRetry = false,
  }) async {
    storedAfterDecrypt.add(store);
    if (keepsKeys) {
      return decrypted.where((e) => e.eventId == event.eventId).firstOrNull ??
          event;
    }
    return decrypted.isEmpty ? event : decrypted.removeAt(0);
  }
}

mixin TestDecryption on Client {
  Encryption? get decryption;

  @override
  Encryption? get encryption => decryption;
}

class DecryptingTestClient extends Client with TestDecryption {
  DecryptingTestClient(this.decryption)
    : super(
        'test',
        database: TimelineCapableFakeDatabaseApi(),
        httpClient: FakeHttpClient((_) async => http.Response('{}', 200)),
        importantStateEvents: {...zunoImportantStateEvents},
      );

  @override
  final FakeRoomDecryption decryption;
}

Event lockedTestEvent(
  Room room, {
  required String eventId,
  required String senderId,
  String? sessionId = 'session',
  DateTime? originServerTs,
}) => buildTestEvent(
  room,
  eventId: eventId,
  senderId: senderId,
  type: EventTypes.Encrypted,
  originServerTs: originServerTs,
  content: {
    'algorithm': AlgorithmTypes.megolmV1AesSha2,
    'session_id': ?sessionId,
    'ciphertext': 'sealed',
    'msgtype': MessageTypes.BadEncrypted,
    'can_request_session': true,
  },
);
