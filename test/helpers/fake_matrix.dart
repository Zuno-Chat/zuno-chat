import 'dart:async';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';
import 'package:zuno/core/matrix/client/zuno_client.dart';
import 'package:zuno/core/matrix/database/send_outbox.dart';
import 'package:zuno/core/matrix/http/typed_server_answers.dart';

class FakeDatabaseApi implements DatabaseApi {
  @override
  Future<User?> getUser(UserId userId, Room room) async => null;

  @override
  Future<({Map<String, Object?> content, DateTime savedAt})?>
  getCustomCacheObject(String cacheKey) async => null;

  @override
  Future<void> cacheCustomObject(
    String cacheKey,
    Map<String, Object?> content,
  ) async {}

  @override
  Future<void> transaction(Future<void> Function() action) => action();

  @override
  Future<void> storeEventUpdate(
    RoomId roomId,
    StrippedStateEvent event,
    EventUpdateType type,
    Client client,
  ) async {}

  @override
  Future<void> storeRoomUpdate(
    RoomId roomId,
    SyncRoomUpdate roomUpdate,
    Event? lastEvent,
    Client client,
  ) async {}

  @override
  Future<void> markUserProfileAsOutdated(UserId userId) async {}

  @override
  Future<void> storeRoomAccountData(RoomId roomId, BasicEvent event) async {}

  @override
  Future<void> storeLatestReceiptState(
    RoomId roomId,
    LatestReceiptState receiptState,
  ) async {}

  @override
  Future<void> deleteTimelineForRoom(RoomId roomId) async {}

  @override
  Future<void> forgetRoom(RoomId roomId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

mixin StoredEventsDatabase on FakeDatabaseApi {
  List<Event> events = [];

  @override
  Future<Event?> getEventById(EventId eventId, Room room) async =>
      events.where((e) => e.eventId == eventId).firstOrNull;
}

class StoredMembersFakeDatabaseApi extends FakeDatabaseApi
    with StoredEventsDatabase {
  final Map<String, String> displayNames = {};
  final List<String> lookups = [];
  Future<void>? heldLookups;

  @override
  Future<User?> getUser(UserId userId, Room room) async {
    lookups.add(userId);
    await heldLookups;
    final name = displayNames[userId];
    if (name == null) return null;
    return User(userId, displayName: name, membership: 'join', room: room);
  }
}

class TimelineCapableFakeDatabaseApi extends FakeDatabaseApi {
  @override
  Future<List<User>> getUsers(Room room) async => [];

  @override
  Future<List<Event>> getEventList(
    Room room, {
    int start = 0,
    bool onlySending = false,
    int? limit,
  }) async => [];
}

class StoredEventsFakeDatabaseApi extends TimelineCapableFakeDatabaseApi
    with StoredEventsDatabase {
  @override
  Future<List<Event>> getEventList(
    Room room, {
    int start = 0,
    bool onlySending = false,
    int? limit,
  }) async => onlySending || start > 0 ? [] : events;
}

class MediaCapableFakeDatabaseApi extends FakeDatabaseApi
    with MediaCapableDatabase {}

mixin MediaCapableDatabase on FakeDatabaseApi {
  @override
  int get maxFileSize => 0;
}

mixin RecordsRemovedEvents on FakeDatabaseApi {
  final removed = <String>[];

  @override
  Future<void> removeEvent(EventId eventId, RoomId roomId) async =>
      removed.add(eventId);
}

class SendingFakeDatabaseApi extends StoredEventsFakeDatabaseApi
    with MediaCapableDatabase, RecordsRemovedEvents, SendOutbox {
  final deletedTimelines = <String>[];

  @override
  Future<void> deleteTimelineForRoom(RoomId roomId) async =>
      deletedTimelines.add(roomId);

  @override
  Future<void> setRoomPrevBatch(
    String? prevBatch,
    String roomId,
    Client client,
  ) async {}
}

class CachingFakeDatabaseApi extends FakeDatabaseApi {
  final Map<String, ({Map<String, Object?> content, DateTime savedAt})> cache =
      {};
  bool failSave = false;

  @override
  Future<({Map<String, Object?> content, DateTime savedAt})?>
  getCustomCacheObject(String cacheKey) async => cache[cacheKey];

  @override
  Future<void> cacheCustomObject(
    String cacheKey,
    Map<String, Object?> content,
  ) async {
    if (failSave) throw StateError('disk full');
    cache[cacheKey] = (content: content, savedAt: clock.now());
  }
}

class UploadingFakeDatabaseApi extends MediaCapableFakeDatabaseApi {
  @override
  Future<({Map<String, Object?> content, DateTime savedAt})?>
  getCustomCacheObject(String cacheKey) async =>
      (content: const <String, Object?>{}, savedAt: clock.now());
}

http.Response? notAMemberAnswer(http.BaseRequest request) =>
    request.method == 'GET' &&
        request.url.pathSegments.contains(EventTypes.RoomMember)
    ? http.Response('{"errcode":"M_NOT_FOUND","error":"Not a member"}', 404)
    : null;

Client buildTestClient({
  String? userId,
  String? deviceId,
  http.Client? httpClient,
  DatabaseApi? database,
  bool encrypting = false,
  Duration sendTimelineEventTimeout = const Duration(minutes: 1),
}) {
  final client = _TestClient(
    'test',
    database: database ?? FakeDatabaseApi(),
    httpClient: httpClient,
    encrypting: encrypting,
    sendTimelineEventTimeout: sendTimelineEventTimeout,
  )..testDeviceId = deviceId;
  client.userID = userId == null ? null : UserId(userId);
  return client;
}

Future<Room> namedRoom(
  Client client,
  String id,
  String name, {
  bool encrypted = false,
  Membership membership = Membership.join,
}) async {
  final room = Room(id: RoomId(id), client: client, membership: membership)
    ..partial = false;
  await syncRoom(
    room,
    state: [
      roomState(room, EventTypes.RoomName, {'name': name}),
      if (encrypted) _encryption(room),
    ],
  );
  return room;
}

Future<void> encryptRoom(Room room) =>
    syncRoom(room, state: [_encryption(room)]);

StrippedStateEvent _encryption(Room room) => roomState(
  room,
  EventTypes.Encryption,
  {'algorithm': AlgorithmTypes.megolmV1AesSha2},
);

StrippedStateEvent roomState(
  Room room,
  String type,
  Map<String, Object?> content, {
  String stateKey = '',
  String? senderId,
}) => StrippedStateEvent(
  type: type,
  content: content,
  senderId: UserId(senderId ?? room.client.userID ?? ''),
  stateKey: stateKey,
);

Future<void> syncRoom(
  Room room, {
  List<StrippedStateEvent> state = const [],
  List<MatrixEvent> timeline = const [],
  List<BasicEvent> ephemeral = const [],
  int? notificationCount,
  int? highlightCount,
  RoomSummary? summary,
  String? prevBatch,
  bool limited = false,
  Membership? membership,
}) async {
  final client = room.client;
  if (!client.rooms.contains(room)) client.rooms.add(room);
  final stateEvents = [for (final event in state) _asMatrixEvent(event)];
  final timelineUpdate = TimelineUpdate(
    events: timeline,
    prevBatch: prevBatch,
    limited: limited,
  );
  await client.handleSync(
    SyncUpdate(
      nextBatch: '',
      rooms: switch (membership ?? room.membership) {
        Membership.join => RoomsUpdate(
          join: {
            room.id: JoinedRoomUpdate(
              state: stateEvents,
              timeline: timelineUpdate,
              ephemeral: ephemeral,
              summary: summary,
              unreadNotifications:
                  notificationCount == null && highlightCount == null
                  ? null
                  : UnreadNotificationCounts(
                      notificationCount:
                          notificationCount ?? room.notificationCount,
                      highlightCount: highlightCount ?? room.highlightCount,
                    ),
            ),
          },
        ),
        Membership.invite => RoomsUpdate(
          invite: {room.id: InvitedRoomUpdate(inviteState: state)},
        ),
        _ => RoomsUpdate(
          leave: {
            room.id: LeftRoomUpdate(
              state: stateEvents,
              timeline: timelineUpdate,
            ),
          },
        ),
      },
    ),
  );
}

MatrixEvent _asMatrixEvent(StrippedStateEvent event) => event is MatrixEvent
    ? event
    : MatrixEvent(
        type: event.type,
        content: event.content,
        senderId: event.senderId,
        stateKey: event.stateKey,
        eventId: EventId('\$${event.type}-${event.stateKey}'),
        originServerTs: clock.now(),
      );

class _TestClient extends Client with TypedServerAnswers {
  _TestClient(
    super.clientName, {
    required super.database,
    super.httpClient,
    required this.encrypting,
    required super.sendTimelineEventTimeout,
  }) : super(importantStateEvents: {...zunoImportantStateEvents});

  final bool encrypting;
  String? testDeviceId;

  @override
  DeviceId? get deviceID => switch (testDeviceId) {
    final id? => DeviceId(id),
    null => super.deviceID,
  };

  @override
  bool get encryptionEnabled => encrypting || super.encryptionEnabled;
}

class ExpiringTokenClient extends Client {
  ExpiringTokenClient({this.expiresIn = const Duration(seconds: 30)})
    : super(
        'test',
        database: FakeDatabaseApi(),
        onSoftLogout: (client) async => client.accessToken = 'fresh',
        importantStateEvents: {...zunoImportantStateEvents},
      );

  final Duration expiresIn;

  @override
  DateTime? get accessTokenExpiresAt => clock.now().add(expiresIn);

  @override
  Future<void> dispose({bool closeDatabase = true}) async {}
}

Room buildTestRoom(
  Client client, {
  String id = '!room:example.org',
  int notificationCount = 0,
  Membership membership = Membership.join,
  bool partial = false,
}) => Room(
  id: RoomId(id),
  client: client,
  notificationCount: notificationCount,
  membership: membership,
)..partial = partial;

void setBlocked(Client client, List<String> userIds) =>
    client.accountData['m.ignored_user_list'] = BasicEvent(
      type: 'm.ignored_user_list',
      content: {
        'ignored_users': {for (final id in userIds) id: <String, Object?>{}},
      },
    );

Future<void> setPowerLevels(
  Room room,
  Map<String, Object?> content, {
  String senderId = '@creator:example.org',
}) => syncRoom(
  room,
  state: [
    buildTestEvent(
      room,
      eventId: r'$powerlevels',
      senderId: senderId,
      type: EventTypes.RoomPowerLevels,
      stateKey: '',
      content: content,
    ),
  ],
);

Event buildTestEvent(
  Room room, {
  required String eventId,
  required String senderId,
  String type = EventTypes.Message,
  Map<String, Object?> content = const {},
  DateTime? originServerTs,
  String? stateKey,
  Map<String, Object?>? prevContent,
  EventStatus status = Event.defaultStatus,
  bool encrypted = false,
  String? senderKey,
}) {
  final sentAt = originServerTs ?? clock.now();
  return Event(
    status: status,
    eventId: EventId(eventId),
    type: type,
    senderId: UserId(senderId),
    originServerTs: sentAt,
    content: content,
    room: room,
    stateKey: stateKey,
    unsigned: prevContent == null ? null : {'prev_content': prevContent},
    originalSource: encrypted
        ? MatrixEvent(
            eventId: EventId(eventId),
            type: EventTypes.Encrypted,
            senderId: UserId(senderId),
            originServerTs: sentAt,
            content: {
              'algorithm': AlgorithmTypes.megolmV1AesSha2,
              'sender_key': ?senderKey,
            },
          )
        : null,
  );
}

Event buildTestRedaction(
  Room room,
  String target, {
  String senderId = '@a:example.org',
}) => buildTestEvent(
  room,
  eventId: '\$redacts-${target.substring(1)}',
  senderId: senderId,
  type: EventTypes.Redaction,
  content: {'redacts': target},
);

Event redactedTestEvent(Event event, {String senderId = '@a:example.org'}) =>
    Event.fromJson({
      ...event.toJson(),
      'content': <String, Object?>{},
      'unsigned': {
        'redacted_because': buildTestRedaction(
          event.room,
          event.eventId,
          senderId: senderId,
        ).toJson(),
      },
    }, event.room);

Future<void> setJoinRule(
  Room room,
  JoinRules rule, {
  String senderId = '@creator:example.org',
}) => syncRoom(
  room,
  state: [
    roomState(room, EventTypes.RoomJoinRules, {
      'join_rule': rule.text,
    }, senderId: senderId),
  ],
);

BasicEvent readReceipt(String eventId, String userId, {DateTime? at}) =>
    BasicEvent(
      type: 'm.receipt',
      content: {
        eventId: {
          'm.read': {
            userId: {'ts': (at ?? clock.now()).millisecondsSinceEpoch},
          },
        },
      },
    );
