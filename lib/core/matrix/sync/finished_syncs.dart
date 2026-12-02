import 'package:matrix/matrix.dart';

bool isServerSync(SyncUpdate update) => update.nextBatch.isNotEmpty;

Stream<SyncStatusUpdate> finishedSyncs(Client client) => client
    .onSyncStatus
    .stream
    .where((update) => update.status == SyncStatus.finished);
