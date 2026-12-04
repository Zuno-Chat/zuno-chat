import 'package:matrix/matrix.dart';

const callRemovedEventType = 'im.zuno.call.removed';

String callRemovedStateKey(String userId) => '_$userId';

UserId? removedUserOf(String stateKey) =>
    stateKey.startsWith('_') ? UserId.tryParse(stateKey.substring(1)) : null;
