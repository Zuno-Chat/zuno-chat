import 'package:matrix/matrix.dart';

class DeviceSessionInfo {
  final DeviceId deviceId;
  final String? displayName;
  final bool verified;
  final bool isCurrent;
  final DateTime? lastActivity;
  final String? ipAddress;

  const DeviceSessionInfo({
    required this.deviceId,
    required this.displayName,
    required this.verified,
    required this.isCurrent,
    required this.lastActivity,
    required this.ipAddress,
  });
}

enum SessionApproval { approved, notApproved, unknown }

SessionApproval sessionApproval({
  required bool isCurrent,
  required bool verified,
  required bool? thisDeviceHasIdentityKeys,
}) {
  if (thisDeviceHasIdentityKeys == null) return SessionApproval.unknown;
  if (isCurrent) {
    return thisDeviceHasIdentityKeys
        ? SessionApproval.approved
        : SessionApproval.notApproved;
  }
  if (!thisDeviceHasIdentityKeys) return SessionApproval.unknown;
  return verified ? SessionApproval.approved : SessionApproval.notApproved;
}

List<DeviceSessionInfo> mergeSessionInfo({
  required List<({DeviceId deviceId, String? displayName, bool verified})>
  deviceKeys,
  required List<
    ({
      DeviceId deviceId,
      String? displayName,
      int? lastSeenTs,
      String? lastSeenIp,
    })
  >
  devices,
  required DeviceId? currentDeviceId,
}) {
  final byId = <DeviceId, DeviceSessionInfo>{};
  for (final d in deviceKeys) {
    byId[d.deviceId] = DeviceSessionInfo(
      deviceId: d.deviceId,
      displayName: d.displayName,
      verified: d.verified,
      isCurrent: d.deviceId == currentDeviceId,
      lastActivity: null,
      ipAddress: null,
    );
  }
  for (final d in devices) {
    final existing = byId[d.deviceId];
    byId[d.deviceId] = DeviceSessionInfo(
      deviceId: d.deviceId,
      displayName: d.displayName ?? existing?.displayName,
      verified: existing?.verified ?? false,
      isCurrent: d.deviceId == currentDeviceId,
      lastActivity: d.lastSeenTs != null
          ? DateTime.fromMillisecondsSinceEpoch(d.lastSeenTs!)
          : null,
      ipAddress: d.lastSeenIp,
    );
  }

  final sessions = byId.values.toList()
    ..sort((a, b) {
      if (a.isCurrent != b.isCurrent) return a.isCurrent ? -1 : 1;
      final aTime = a.lastActivity;
      final bTime = b.lastActivity;
      if (aTime == null && bTime == null) {
        return a.deviceId.compareTo(b.deviceId);
      }
      if (aTime == null) return 1;
      if (bTime == null) return -1;
      final cmp = bTime.compareTo(aTime);
      return cmp != 0 ? cmp : a.deviceId.compareTo(b.deviceId);
    });
  return sessions;
}
