import 'dart:convert';

import 'package:matrix/matrix.dart';
import 'package:sqflite_sqlcipher/sqflite.dart' as sqflite;

import '../../calls/matrixrtc/call_sender_key_event.dart';
import '../../location/live_location_protocol.dart';
import 'database_compaction.dart';
import 'send_outbox.dart';

const _ephemeralTxnPrefix = 'zuno-ephemeral-';

const ephemeralToDeviceTypes = {
  liveLocationPositionType,
  liveLocationWatchType,
  callSenderKeyEventType,
};

Future<List<DeviceKeys>> sendEphemeralToDevice(
  Client client,
  List<DeviceKeys> devices,
  String type,
  Map<String, Object?> content,
) async {
  assert(ephemeralToDeviceTypes.contains(type));
  await client.sendToDeviceEncrypted(
    List.of(devices),
    type,
    content,
    messageId: '$_ephemeralTxnPrefix${client.generateUniqueTransactionId()}',
  );
  final sessions = client.encryptionEnabled
      ? client.encryption?.olmManager.olmSessions
      : null;
  if (sessions == null) return const [];
  return [
    for (final device in devices)
      if (!device.blocked &&
          !(sessions[device.curve25519Key]?.isNotEmpty ?? false))
        device,
  ];
}

bool _isEphemeralPayload(String lastSentMessage) {
  try {
    final decoded = jsonDecode(lastSentMessage);
    return decoded is Map && ephemeralToDeviceTypes.contains(decoded['type']);
  } on FormatException {
    return false;
  }
}

mixin EphemeralToDeviceStorage on MatrixSdkDatabase {
  @override
  Future<void> setLastSentMessageUserDeviceKey(
    String lastSentMessage,
    UserId userId,
    DeviceId deviceId,
  ) async {
    if (_isEphemeralPayload(lastSentMessage)) return;
    await super.setLastSentMessageUserDeviceKey(
      lastSentMessage,
      userId,
      deviceId,
    );
  }

  @override
  Future<int> insertIntoToDeviceQueue(
    String type,
    String txnId,
    String content,
  ) async {
    if (txnId.startsWith(_ephemeralTxnPrefix)) return 0;
    return super.insertIntoToDeviceQueue(type, txnId, content);
  }
}

class ZunoDatabase extends MatrixSdkDatabase
    with EphemeralToDeviceStorage, CompactsAfterCacheClear, SendOutbox {
  ZunoDatabase(super.name, {super.database}) : super.buildWithoutOpen();
}

Future<ZunoDatabase> openZunoDatabase(sqflite.Database database) async {
  final opened = ZunoDatabase('zuno', database: database);
  await opened.open();
  return opened;
}
