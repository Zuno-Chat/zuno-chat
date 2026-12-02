import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../errors/best_effort.dart';
import '../../errors/caught_errors.dart';
import '../../l10n/l10n.dart';
import '../../matrix/encryption/late_decryptions.dart';
import '../../matrix/encryption/olm_sender.dart';
import '../../matrix/sync/finished_syncs.dart';
import '../../platform/platform_capabilities.dart';
import '../call_engine.dart';
import '../media/call_connection.dart';
import '../media/call_key_slots.dart';
import '../media/call_media_engine.dart';
import '../models/call_engine_status.dart';
import '../models/call_failure.dart';
import '../models/call_kind.dart';
import '../models/voip_participant_id.dart';
import '../module/call_provider_discovery.dart' show CallsNotOffered;
import '../module/calls_module.dart';
import '../notifications/call_notification_service.dart';
import 'call_decline.dart';
import 'call_key_courier.dart';
import 'call_key_schedule.dart';
import 'call_member_state.dart';
import 'call_membership_writer.dart';
import 'call_moderation.dart';
import 'call_peer_keys.dart';
import 'call_removals.dart';
import 'call_sender_key_event.dart';
import 'call_summary_message.dart';

enum CallSessionRole { caller, callee }

enum CallSessionPhase { ringing, connecting, active, ended }

enum CallEndReason { hungUp, declinedByThem, missed, failed, removed }

extension CallEndMessage on CallSession {
  String? endMessage(AppLocalizations l10n) => switch (endReason) {
    CallEndReason.removed => switch (removedBy) {
      final moderator? => l10n.callsRemovedBy(
        room.unsafeGetUserFromMemoryOrFallback(moderator).calcDisplayname(),
      ),
      null => l10n.callsRemovedFromCall,
    },
    CallEndReason.failed => failure?.message(l10n),
    _ => null,
  };
}

const _ringTimeout = Duration(seconds: 45);
const emptyCallTimeout = Duration(seconds: 15);
const previousCallReleaseWait = Duration(seconds: 3);
const _membershipTtl = Duration(seconds: 120);
const _membershipRefreshInterval = Duration(seconds: 50);
const _membershipDebounce = Duration(seconds: 1);
const _remoteLeftConfirmDelay = Duration(seconds: 2);
const _foregroundWait = Duration(seconds: 3);
const _leaveKeyDelay = Duration(seconds: 2);
const _useKeyDelay = Duration(seconds: 2);
const _joinKeyGrace = Duration(seconds: 10);
const _maxKeyAge = Duration(minutes: 90);

class CallSession {
  final Client client;
  final String _roomId;
  Room _room;
  bool _roomSeen;
  final String callId;
  final CallSessionRole role;
  final bool lowDataMode;
  CallKind kind;

  Room get room {
    final live = client.getRoomById(_roomId);
    if (live == null) return _room;
    _roomSeen = true;
    return _room = live;
  }

  String get _myUserId => client.userID!;
  String get _myDeviceId => client.deviceID!;

  CallEngine? _engine;
  Future<void>? _engineTeardown;

  CallEngine get engine {
    if (_engine case final built?) return built;
    final built = _engine = _buildEngine();
    if (_engineTeardown != null) {
      unawaited(_releaseEngine(built, 'a call that had already ended'));
    }
    return built;
  }

  CallSessionPhase _phase;
  final _phaseController = StreamController<CallSessionPhase>.broadcast();
  CallSessionPhase get phase => _phase;
  Stream<CallSessionPhase> get phaseStream => _phaseController.stream;

  CallEndReason? endReason;
  CallFailure? failure;
  String? removedBy;

  DateTime? _activeAt;
  Timer? _aloneTimer;
  Timer? _membershipRefreshTimer;
  StreamSubscription<SyncUpdate>? _roomSub;
  StreamSubscription<SyncUpdate>? _syncSub;
  StreamSubscription<ToDeviceEvent>? _toDeviceSub;
  StreamSubscription<Event>? _declineSub;
  StreamSubscription<Event>? _summarySub;
  StreamSubscription<Event>? _moderationSub;
  StreamSubscription<void>? _localStateSub;
  StreamSubscription<CallEngineStatus>? _statusSub;
  StreamSubscription<LoginState>? _loginSub;
  bool _endedLocally = false;

  final Map<VoipParticipantId, int> _remotes = {};
  bool _everHadRemote = false;
  bool get everHadRemote => _everHadRemote;

  final _remoteJoinedController = StreamController<void>.broadcast();
  Stream<void> get remoteJoinedStream => _remoteJoinedController.stream;

  late final CallKeySchedule _keys = CallKeySchedule(
    leaveDelay: _leaveKeyDelay,
    useDelay: _useKeyDelay,
    joinGrace: _joinKeyGrace,
    maxAge: _maxKeyAge,
    onMade: _ownKeyMade,
    onUse: _useOwnKey,
  );
  final _peerKeys = CallPeerKeys();
  late final _removals = CallRemovals(callId);
  late final _courier = CallKeyCourier(
    client,
    callId: callId,
    baseDelay: keyDeliveryBaseDelay,
    maxDelay: keyDeliveryMaxDelay,
    stopped: () => ending,
  );

  bool _membershipLive = false;
  bool _membershipRequested = false;
  String? _lastPublishedMembership;
  String? _membershipEventId;
  int? _joinedAtMs;
  Timer? _membershipDebounceTimer;
  Timer? _remoteLeftConfirmTimer;
  int _consecutiveEmptyReconciles = 0;

  @visibleForTesting
  final CallEngine Function()? engineBuilder;

  static const _defaultKeyDeliveryBaseDelay = Duration(milliseconds: 300);
  static const _defaultKeyDeliveryMaxDelay = Duration(seconds: 4);

  final Duration keyDeliveryBaseDelay;
  final Duration keyDeliveryMaxDelay;
  final Duration ringTimeout;
  final http.Client? callsHttpClient;
  final CallConnectionOpener _connections;
  final ValueListenable<bool> _pictureInPictureCamera;
  final Future<void>? _previousCallReleased;

  CallSession._({
    required Room room,
    required this.callId,
    required this.role,
    required this.kind,
    required this.lowDataMode,
    required this._phase,
    required this._connections,
    this.engineBuilder,
    this.keyDeliveryBaseDelay = _defaultKeyDeliveryBaseDelay,
    this.keyDeliveryMaxDelay = _defaultKeyDeliveryMaxDelay,
    this.ringTimeout = _ringTimeout,
    this.callsHttpClient,
    ValueListenable<bool>? pictureInPictureCamera,
    this._previousCallReleased,
  }) : client = room.client,
       _roomId = room.id,
       _room = room,
       _roomSeen = room.client.getRoomById(room.id) != null,
       _pictureInPictureCamera =
           pictureInPictureCamera ??
           CallNotificationService.instance.pictureInPictureCamera;

  void _setPhase(CallSessionPhase phase) {
    if (_phase == CallSessionPhase.ended) return;
    _phase = phase;
    if (phase == CallSessionPhase.ended) _releaseListeners();
    _phaseController.add(phase);
  }

  final _endingStarted = Completer<void>();

  Future<void> get endingStarted => _endingStarted.future;

  bool get ending => _endingStarted.isCompleted;

  Future<void> get engineReleased => _engineTeardown ?? Future<void>.value();

  @visibleForTesting
  Future<void>? get previousCallReleased => _previousCallReleased;

  void _followSignInAndRoom() {
    _loginSub = client.onLoginStateChanged.stream.listen((state) {
      if (state == LoginState.loggedOut) unawaited(_endLocally());
    });
    _roomSub = client.onSync.stream.listen((update) {
      if (_leftRoom(update)) unawaited(_endLocally());
    });
    _moderationSub = LateDecryptions.of(client).timeline
        .listen(_handleModeration);
  }

  void _handleModeration(Event event) {
    if (event.room.id != _roomId || ending) return;
    final moderation = CallModeration.fromEvent(event);
    if (moderation == null || moderation.callId != callId) return;
    final moderator = event.senderId;
    if (!callModerationGate(room, actorId: moderator)(moderation.userId)) {
      return;
    }
    if (moderation.userId != _myUserId) {
      if (moderation is CallRemoval) {
        _removals.saw(moderation.userId, by: moderator);
        if (_syncSub != null) _reconcileRemoteMemberships();
      }
      return;
    }
    switch (moderation) {
      case CallRemoval():
        _endAsRemoved(moderator);
      case CallMute(:final membershipCreatedTs)
          when _membershipLive &&
              membershipCreatedTs == _joinedAtMs &&
              !_microphoneMuted:
        unawaited(
          runBestEffort(
            () => setMicrophoneMuted(true, by: moderator),
            label: 'mute at a moderator\'s request',
          ),
        );
      case CallMute():
        return;
    }
  }

  bool get _microphoneMuted =>
      _engine?.participants.where((p) => p.isLocal).firstOrNull?.audioMuted ??
      false;

  String? _mutedBy;
  String? get mutedBy => _mutedBy;

  Future<void> setMicrophoneMuted(bool muted, {String? by}) async {
    _mutedBy = muted ? by : null;
    await engine.setMicrophoneMuted(muted);
    unawaited(refreshMembership());
  }

  Future<void> mute(String userId) =>
      muteInCall(room, callId: callId, userId: userId);

  Future<void> remove(String userId) => removeFromCall(
    room,
    callId: callId,
    userId: userId,
    httpClient: callsHttpClient,
  );

  Future<void> _endLocally() async {
    if (_phase == CallSessionPhase.ended || _endedLocally) return;
    _endedLocally = true;
    endReason ??= CallEndReason.hungUp;
    await _end('the call ending locally');
  }

  Future<void> _end(String why) async {
    if (!_endingStarted.isCompleted) _endingStarted.complete();
    _releaseListeners();
    await _tearDownEngine(why);
    _setPhase(CallSessionPhase.ended);
  }

  CallEngine _buildEngine() {
    if (engineBuilder case final build?) return build();
    return CallMediaEngine(
      connections: _connections,
      spec: (roomId: _roomId, callId: callId),
      kind: kind,
      lowDataMode: lowDataMode,
    );
  }

  static CallSession startOutgoing(
    Room room,
    CallKind kind, {
    required CallConnectionOpener connections,
    bool lowDataMode = false,
    @visibleForTesting CallEngine Function()? engineBuilder,
    @visibleForTesting Duration? keyDeliveryBaseDelay,
    @visibleForTesting Duration? keyDeliveryMaxDelay,
    @visibleForTesting Duration? ringTimeout,
    @visibleForTesting http.Client? callsHttpClient,
    @visibleForTesting ValueListenable<bool>? pictureInPictureCamera,
  }) {
    final session = CallSession._(
      room: room,
      callId: room.client.generateUniqueTransactionId(),
      role: CallSessionRole.caller,
      kind: kind,
      lowDataMode: lowDataMode,
      phase: CallSessionPhase.connecting,
      connections: connections,
      engineBuilder: engineBuilder,
      keyDeliveryBaseDelay:
          keyDeliveryBaseDelay ?? _defaultKeyDeliveryBaseDelay,
      keyDeliveryMaxDelay: keyDeliveryMaxDelay ?? _defaultKeyDeliveryMaxDelay,
      ringTimeout: ringTimeout ?? _ringTimeout,
      callsHttpClient: callsHttpClient,
      pictureInPictureCamera: pictureInPictureCamera,
    );
    session._listenForDecline();
    session._followSignInAndRoom();
    unawaited(session._startOutgoingConnect());
    return session;
  }

  void _listenForDecline() {
    _declineSub = LateDecryptions.of(client).timeline
        .listen(_handleDeclineEvent);
  }

  void _handleDeclineEvent(Event event) {
    if (event.room.id != _roomId) return;
    if (event.messageType != callDeclineMsgtype) return;
    if (event.content.tryGet<String>('call_id') != callId) return;
    if (_phase == CallSessionPhase.ended) return;
    if (event.senderId == _myUserId) return;
    if (_everHadRemote) return;
    if (_otherJoinedMemberCount() != 1) return;
    endReason = CallEndReason.declinedByThem;
    unawaited(hangUp());
  }

  int _otherJoinedMemberCount() => room
      .getParticipants(const [Membership.join])
      .where((user) => user.id != _myUserId)
      .length;

  Future<String?>? _invite;

  Future<void> _startOutgoingConnect() async {
    final String? invite;
    try {
      final ready = engine.ready()..ignore();
      await ensurePermissions();
      if (ending) return;
      _startLocalMedia().ignore();
      await ready;
      if (ending) return;
      invite = await (_invite = _sendInvite());
    } catch (e, s) {
      if (_worthReporting(e)) reportCaught('start an outgoing call', e, s);
      await _failBeforeRinging(e);
      return;
    }
    if (invite == null) {
      final unsent = StateError('The call invite was not sent');
      reportCaught('send the call invite', unsent);
      await _failBeforeRinging(unsent);
      return;
    }
    if (ending) return;
    try {
      await _connect();
      _hangUpIfStillAlone(after: ringTimeout);
    } catch (e, s) {
      if (_worthReporting(e)) reportCaught('connect an outgoing call', e, s);
      await hangUp();
    }
  }

  Future<String?> _sendInvite() => room.sendEvent({
    'msgtype': callInviteMsgtype,
    'body': kind == CallKind.video
        ? 'Incoming video call'
        : 'Incoming voice call',
    'call_id': callId,
    'kind': kind.name,
  }, displayPendingEvent: false);

  Future<bool> _inviteDelivered() async {
    final invite = _invite;
    if (invite == null) return false;
    try {
      return await invite != null;
    } catch (_) {
      return false;
    }
  }

  Future<void> _failBeforeRinging(Object error) async {
    if (ending) return;
    failure = _failureOf(error);
    endReason = CallEndReason.failed;
    await _end('a call that never rang');
  }

  Future<void>? _localMedia;

  Future<void> _startLocalMedia() => _localMedia ??= _openLocalMedia();

  Future<void> _openLocalMedia() async {
    await ensurePermissions();
    if (ending) return;
    final built = engine;
    if (_cameraRefused) await built.setCameraEnabled(false);
    if (ending) return;
    await _followAppLifecycle(built);
    if (ending) return;
    await _previousCallReleased?.timeout(
      previousCallReleaseWait,
      onTimeout: () {},
    );
    if (ending) return;
    await built.startLocalMedia();
  }

  static CallSession forIncoming({
    required Room room,
    required String callId,
    required CallKind kind,
    required CallConnectionOpener connections,
    bool lowDataMode = false,
    @visibleForTesting CallEngine Function()? engineBuilder,
    @visibleForTesting Duration? keyDeliveryBaseDelay,
    @visibleForTesting Duration? keyDeliveryMaxDelay,
    @visibleForTesting http.Client? callsHttpClient,
    @visibleForTesting ValueListenable<bool>? pictureInPictureCamera,
    Future<void>? previousCallReleased,
  }) {
    return CallSession._(
        room: room,
        callId: callId,
        role: CallSessionRole.callee,
        kind: kind,
        lowDataMode: lowDataMode,
        phase: CallSessionPhase.ringing,
        connections: connections,
        engineBuilder: engineBuilder,
        keyDeliveryBaseDelay:
            keyDeliveryBaseDelay ?? _defaultKeyDeliveryBaseDelay,
        keyDeliveryMaxDelay: keyDeliveryMaxDelay ?? _defaultKeyDeliveryMaxDelay,
        callsHttpClient: callsHttpClient,
        pictureInPictureCamera: pictureInPictureCamera,
        previousCallReleased: previousCallReleased,
      )
      .._followSignInAndRoom()
      .._endOnceSummarizedUnjoined();
  }

  void _endOnceSummarizedUnjoined() {
    _summarySub = LateDecryptions.of(client).timeline.listen((event) {
      if (_everHadRemote || _phase == CallSessionPhase.ended) return;
      if (event.room.id != _roomId) return;
      if (!isCallSummaryMessage(event.messageType)) return;
      if (event.content.tryGet<String>('call_id') != callId) return;
      unawaited(hangUp(summarized: true));
    });
  }

  Future<void> accept() async {
    if (answeredOnAnotherDevice(room, callId)) {
      failure = const CallOnAnotherDevice();
      endReason = CallEndReason.failed;
      await _end('a call taken on another device');
      return;
    }
    try {
      await _connect();
      _hangUpIfStillAlone(after: emptyCallTimeout);
    } catch (e, s) {
      if (_worthReporting(e)) reportCaught('accept a call', e, s);
      await hangUp();
      rethrow;
    }
  }

  Future<void>? _permissionsFuture;
  bool _cameraRefused = false;

  Future<void> ensurePermissions() =>
      _permissionsFuture ??= _requestPermissions();

  // shortcut: a locked video answer with the camera never asked waits on the camera prompt, so the whole call stalls until Zuno is in front, give the camera the microphone's bail-out before the first App Store release
  Future<void> _requestPermissions() async {
    final video = kind == CallKind.video;
    final needed = [Permission.microphone, if (video) Permission.camera];
    if (ambientCapabilities.callKit) await _awaitMicrophonePrompt();
    final statuses = await needed.request();
    if (statuses[Permission.microphone] != PermissionStatus.granted) {
      throw const MicrophoneUnavailable();
    }
    _cameraRefused =
        video && statuses[Permission.camera] != PermissionStatus.granted;
  }

  Future<void> _awaitMicrophonePrompt() async {
    final status = await Permission.microphone.status;
    if (status.isGranted) return;
    if (status.isPermanentlyDenied || !await _reachesForeground()) {
      throw const MicrophoneUnavailable();
    }
  }

  Future<bool> _reachesForeground() async {
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      return true;
    }
    final resumed = Completer<bool>();
    final listener = AppLifecycleListener(
      onResume: () {
        if (!resumed.isCompleted) resumed.complete(true);
      },
    );
    try {
      return await resumed.future.timeout(
        _foregroundWait,
        onTimeout: () => false,
      );
    } finally {
      listener.dispose();
    }
  }

  Future<void> _connect() async {
    _setPhase(CallSessionPhase.connecting);
    StreamSubscription<void>? sessionWatch;
    try {
      await ensurePermissions();
      if (await _abandonEngineIfEnded()) return;

      final built = engine;
      final media = _startLocalMedia()..ignore();
      final first = _keys.start(
        _joinedAtMs ??= clock.now().millisecondsSinceEpoch,
      );
      await built.setOwnKey(senderKeySlot(first.gen), first.key);
      await built.sendWithSlot(senderKeySlot(first.gen));
      if (await _abandonEngineIfEnded()) return;
      _toDeviceSub = client.onToDeviceEvent.stream.listen(_handleToDeviceEvent);
      sessionWatch = _publishOnceSessionOpens(built);
      await Future.wait([built.join(), media], eagerError: true);
      if (await _abandonEngineIfEnded()) return;

      _statusSub = built.statusStream.listen(_followEngineStatus);
      _followEngineStatus(built.status);
      if (ending) return;
      _localStateSub = built.localStateChangedStream.listen(
        (_) => unawaited(
          runBestEffort(_publishOwnMembership, label: 'republish membership'),
        ),
      );
      _followRemoteMemberships();
      if (ending) return;

      await _publishOwnMembership();
      if (ending) return;
      _membershipRefreshTimer = Timer.periodic(
        _membershipRefreshInterval,
        (_) => _publishMembershipBestEffort(force: true),
      );
      _setPhase(CallSessionPhase.active);
      _activeAt = clock.now();
    } catch (e) {
      if (_hangUp == null) {
        if (e is CallRemovedException) {
          endReason = CallEndReason.removed;
        } else {
          failure = _failureOf(e);
          endReason = CallEndReason.failed;
        }
      }
      rethrow;
    } finally {
      unawaited(sessionWatch?.cancel());
    }
  }

  StreamSubscription<void> _publishOnceSessionOpens(CallEngine built) {
    _membershipLive = true;
    late final StreamSubscription<void> watch;
    watch = built.localStateChangedStream.listen((_) {
      if (built.localFociInfo == null) return;
      unawaited(watch.cancel());
      _publishOwnMembership().ignore();
      _followRemoteMemberships();
    });
    return watch;
  }

  void _followRemoteMemberships() {
    if (_syncSub != null || ending) return;
    _syncSub = client.onSync.stream.listen(
      (_) => _reconcileRemoteMemberships(),
    );
    _reconcileRemoteMemberships();
  }

  void _followEngineStatus(CallEngineStatus status) {
    if (_phase == CallSessionPhase.ended) return;
    switch (status) {
      case CallEngineStatus.failed:
        failure = const CallConnectionLost();
        endReason = CallEndReason.failed;
      case CallEngineStatus.removed:
        endReason = CallEndReason.removed;
      default:
        return;
    }
    unawaited(hangUp());
  }

  static bool _isForbidden(Object error) =>
      error is MatrixException && error.error == MatrixError.M_FORBIDDEN;

  static bool _shownToUser(Object error) =>
      _isForbidden(error) ||
      error is MicrophoneUnavailable ||
      error is CallFullException ||
      error is CallRemovedException ||
      error is CallsNotOffered;

  static bool _worthReporting(Object error) =>
      !_shownToUser(error) && !isExpectedCallsFailure(error);

  static CallFailure _failureOf(Object error) => switch (error) {
    _ when _isForbidden(error) => const CallNoPermissionToStart(),
    MicrophoneUnavailable() => const CallMicrophoneUnavailable(),
    CallFullException(:final maxParticipants) => CallFull(maxParticipants),
    CallsNotOffered() => const CallsNotAvailable(),
    _ => const CallDidNotConnect(),
  };

  AppLifecycleListener? _lifecycleListener;
  void Function()? _pictureInPictureListener;
  bool? _engineInBackground;

  Future<void> _followAppLifecycle(CallEngine engine) async {
    bool hidden(AppLifecycleState? state) => switch (state) {
      AppLifecycleState.hidden ||
      AppLifecycleState.paused ||
      AppLifecycleState.detached => true,
      _ => false,
    };

    Future<void> tell(bool inBackground) async {
      if (_engineInBackground == inBackground) return;
      _engineInBackground = inBackground;
      await runBestEffort(
        () => engine.setAppInBackground(inBackground),
        label: 'tell the engine the app is in the background: $inBackground',
      );
    }

    var appHidden = hidden(WidgetsBinding.instance.lifecycleState);
    bool inBackground() => appHidden && !_pictureInPictureCamera.value;

    _stopFollowingAppLifecycle();
    _lifecycleListener = AppLifecycleListener(
      onStateChange: (state) {
        if (state == AppLifecycleState.inactive) return;
        appHidden = hidden(state);
        unawaited(tell(inBackground()));
      },
    );
    void onPictureInPicture() => unawaited(tell(inBackground()));
    _pictureInPictureListener = onPictureInPicture;
    _pictureInPictureCamera.addListener(onPictureInPicture);
    await tell(inBackground());
  }

  void _stopFollowingAppLifecycle() {
    _lifecycleListener?.dispose();
    _lifecycleListener = null;
    final listener = _pictureInPictureListener;
    if (listener != null) _pictureInPictureCamera.removeListener(listener);
    _pictureInPictureListener = null;
  }

  Future<bool> _abandonEngineIfEnded() async {
    if (!ending) return false;
    await _tearDownEngine('a hangup during connect');
    return true;
  }

  Future<void> _tearDownEngine(String why) =>
      _engineTeardown ??= _tearDownEngineOnce(why);

  Future<void> _tearDownEngineOnce(String why) async {
    _stopFollowingAppLifecycle();
    if (_engine case final built?) await _releaseEngine(built, why);
  }

  Future<void> _releaseEngine(CallEngine built, String why) async {
    await runBestEffort(built.leave, label: 'leave engine after $why');
    await runBestEffort(built.dispose, label: 'dispose engine after $why');
  }

  void _hangUpIfStillAlone({required Duration after}) {
    if (ending || _everHadRemote) return;
    _aloneTimer = Timer(after, () {
      if (!_everHadRemote) unawaited(hangUp());
    });
  }

  void _handleToDeviceEvent(ToDeviceEvent event) {
    switch (event.type) {
      case EventTypes.Dummy:
        _resendOverNewOlmSession(event);
      case callSenderKeyEventType:
        _receiveSenderKey(event);
    }
  }

  VoipParticipantId? _olmSender(ToDeviceEvent event) =>
      switch (olmSenderDevice(client, event)) {
        DeviceKeys(:final userId, :final deviceId?) => VoipParticipantId(
          userId: userId,
          deviceId: deviceId,
        ),
        _ => null,
      };

  void _resendOverNewOlmSession(ToDeviceEvent event) {
    final id = _olmSender(event);
    if (id == null || !_remotes.containsKey(id)) return;
    _deliverSenderKey([id], resend: true);
  }

  void _receiveSenderKey(ToDeviceEvent event) {
    final id = _olmSender(event);
    if (id == null) return;
    final key = parseSenderKeyContent(event.content, callId: callId);
    if (key == null) return;
    final epoch = _currentCallJoins()
        .where(
          (join) =>
              join.userId == id.userId &&
              join.membership.deviceId == id.deviceId,
        )
        .firstOrNull
        ?.membership
        .createdAtMs;
    if (epoch != null && _peerKeys.restarted(id, epoch)) _forgetPeerKeys(id);
    if (_peerKeys.receive(id, key, epoch: epoch) case final apply?) {
      _loadPeerKey(id, apply);
    }
  }

  void _forgetPeerKeys(VoipParticipantId id) => _changeKeys(
    (engine) => engine.forgetPeer(id),
    'forget a participant\'s old keys',
  );

  void _loadPeerKey(VoipParticipantId id, SenderKey key) => _changeKeys(
    (engine) => engine.setPeerKey(id, senderKeySlot(key.gen), key.key),
    'apply a sender key we received',
  );

  void _ownKeyMade(SenderKey key) {
    _changeKeys(
      (engine) => engine.setOwnKey(senderKeySlot(key.gen), key.key),
      'load our new sender key',
    );
    _deliverSenderKey(_remotes.keys);
  }

  void _useOwnKey(int slot) => _changeKeys(
    (engine) => engine.sendWithSlot(slot),
    'switch the key we send with',
  );

  void _changeKeys(
    Future<void> Function(CallEngine engine) change,
    String label,
  ) {
    final engine = _engine;
    if (engine == null || ending) return;
    unawaited(_applyKeyChange(engine, change, label));
  }

  Future<void> _applyKeyChange(
    CallEngine engine,
    Future<void> Function(CallEngine engine) change,
    String label,
  ) async {
    try {
      await change(engine);
    } catch (e, s) {
      reportCaught(label, e, s);
      if (_phase == CallSessionPhase.ended) return;
      failure = const CallDidNotConnect();
      endReason = CallEndReason.failed;
      await hangUp();
    }
  }

  Iterable<CallJoin> _currentCallJoins() =>
      currentCallJoins(room, callId, _removals.current(room));

  void _deliverSenderKey(
    Iterable<VoipParticipantId> ids, {
    bool resend = false,
  }) {
    final key = _keys.latest;
    if (key == null) return;
    if (_courier.send(ids.where(_remotes.containsKey), key, resend: resend)) {
      _keys.shared(key);
    }
  }

  void _endAsRemoved(String by) {
    removedBy = by;
    endReason = CallEndReason.removed;
    unawaited(hangUp());
  }

  Future<void> refreshMembership() async {
    if (!_membershipLive || ending) return;
    final pendingTrailing = _membershipDebounceTimer;
    if (pendingTrailing == null) {
      _publishMembershipBestEffort();
    } else {
      pendingTrailing.cancel();
    }
    _membershipDebounceTimer = Timer(_membershipDebounce, () {
      _membershipDebounceTimer = null;
      if (_phase == CallSessionPhase.ended) return;
      _publishMembershipBestEffort();
    });
  }

  void _publishMembershipBestEffort({bool force = false}) {
    unawaited(
      runBestEffort(
        () => _publishOwnMembership(force: force),
        label: 'refresh membership',
      ),
    );
  }

  Future<void> _publishOwnMembership({bool force = false}) async {
    if (!_membershipLive || ending) return;
    final foci = engine.localFociInfo;
    if (foci == null) return;
    final fingerprint = jsonEncode({'kind': kind.name, 'foci': foci});
    if (!force && fingerprint == _lastPublishedMembership) return;
    final membership = RtcMembership(
      callId: callId,
      deviceId: _myDeviceId,
      kind: kind.name,
      expiresAtMs: clock.now().add(_membershipTtl).millisecondsSinceEpoch,
      createdAtMs: _joinedAtMs ??= clock.now().millisecondsSinceEpoch,
      fociActive: foci,
    );
    _membershipRequested = true;
    _membershipEventId = await writeOwnCallMembership(client, _roomId, {
      'memberships': [membership.toJson()],
    });
    _lastPublishedMembership = fingerprint;
  }

  Future<void> _clearOwnMembership() => runBestEffort(
    () =>
        writeOwnCallMembership(client, _roomId, leavingCallMembership(callId)),
    label: 'clear our call membership',
  );

  bool _leftRoom(SyncUpdate update) {
    if (update.rooms?.leave?.containsKey(_roomId) ?? false) return true;
    final live = client.getRoomById(_roomId);
    if (live == null) return _roomSeen && isServerSync(update);
    return live.membership == Membership.leave ||
        live.membership == Membership.ban;
  }

  void _reconcileRemoteMemberships() {
    final eng = _engine;
    if (eng == null) return;
    if (_roomSeen && client.getRoomById(_roomId) == null) return;
    final removals = _removals.current(room);
    if (removals[_myUserId] case final moderator?) {
      if (!ending) _endAsRemoved(moderator);
      return;
    }
    _peerKeys.forgetUsers(removals.keys.toSet()).forEach(_forgetPeerKeys);
    final seenThisPass = <VoipParticipantId>{};
    final newcomers = <VoipParticipantId>[];
    final staying = <VoipParticipantId>[];
    final restarted = <VoipParticipantId>[];
    var refusedNow = false;

    for (final (:userId, :membership, :eventId) in currentCallJoins(
      room,
      callId,
      removals,
    )) {
      if (userId == _myUserId) continue;
      final id = VoipParticipantId(
        userId: userId,
        deviceId: membership.deviceId,
      );
      seenThisPass.add(id);
      final known = _remotes[id];
      _remotes[id] = membership.createdAtMs;
      if (_peerKeys.restarted(id, membership.createdAtMs)) _forgetPeerKeys(id);
      if (_peerKeys.joined(id, membership.createdAtMs) case final key?) {
        _loadPeerKey(id, key);
      }
      if (_courier.refuses(id) && _courier.forget(id)) refusedNow = true;
      switch (known) {
        case null:
          newcomers.add(id);
        case final createdAt when createdAt != membership.createdAtMs:
          restarted.add(id);
        case _:
          staying.add(id);
      }
      if (!_everHadRemote) {
        _everHadRemote = true;
        if (!_remoteJoinedController.isClosed) {
          _remoteJoinedController.add(null);
        }
      }
      _aloneTimer?.cancel();
      eng.updateRemoteParticipant(
        id,
        membership.fociActive,
        membershipEventId: eventId,
      );
    }

    final departed = [
      for (final id in _remotes.keys)
        if (!seenThisPass.contains(id)) id,
    ];
    final hungUp =
        departed.isNotEmpty &&
        departed.every((id) => hasLeftCall(room, id.userId, callId));
    var removal = false;
    for (final id in departed) {
      eng.removeRemoteParticipant(id);
      _remotes.remove(id);
      _courier.forget(id);
      if (removals.containsKey(id.userId)) removal = true;
    }
    if (departed.isNotEmpty || refusedNow) _keys.departed(removal: removal);
    if (newcomers.isNotEmpty) _keys.joined();
    _deliverSenderKey([...staying, ...newcomers]);
    _deliverSenderKey(restarted, resend: true);

    if (seenThisPass.isNotEmpty) {
      _consecutiveEmptyReconciles = 0;
      _remoteLeftConfirmTimer?.cancel();
      _remoteLeftConfirmTimer = null;
      return;
    }
    _consecutiveEmptyReconciles++;
    if (!_everHadRemote || _phase != CallSessionPhase.active) return;
    if (hungUp || _consecutiveEmptyReconciles >= 2) {
      unawaited(hangUp());
      return;
    }
    _remoteLeftConfirmTimer ??= Timer(_remoteLeftConfirmDelay, () {
      _remoteLeftConfirmTimer = null;
      _reconcileRemoteMemberships();
    });
  }

  void _cancelTimers() {
    _aloneTimer?.cancel();
    _membershipRefreshTimer?.cancel();
    _membershipDebounceTimer?.cancel();
    _remoteLeftConfirmTimer?.cancel();
  }

  List<StreamSubscription<Object?>?> get _subscriptions => [
    _roomSub,
    _syncSub,
    _toDeviceSub,
    _declineSub,
    _summarySub,
    _moderationSub,
    _localStateSub,
    _statusSub,
    _loginSub,
  ];

  void _releaseListeners() {
    _cancelTimers();
    _courier.stopAll();
    _keys.dispose();
    _stopFollowingAppLifecycle();
    _peerKeys.clear();
    for (final subscription in _subscriptions) {
      unawaited(subscription?.cancel());
    }
  }

  Future<void>? _hangUp;
  bool _endedByUser = false;
  bool _summarized = false;

  bool get endedByUser => _endedByUser;

  Future<void> get hangUpFinished => _hangUp ?? Future<void>.value();

  Future<void> hangUp({bool byUser = false, bool summarized = false}) {
    if (_hangUp case final pending?) return pending;
    _endedByUser = byUser;
    _summarized = summarized;
    return _hangUp = _hangUpOnce();
  }

  Future<void> _hangUpOnce() async {
    if (_phase == CallSessionPhase.ended) return;
    final wasRinging = _phase == CallSessionPhase.ringing;
    final wasUnanswered = !_everHadRemote;
    final reason = endReason ??= wasRinging || wasUnanswered
        ? CallEndReason.missed
        : CallEndReason.hungUp;
    final durationMs = switch (_activeAt) {
      final activeAt? => clock.now().difference(activeAt).inMilliseconds,
      null => 0,
    };

    await _end('a hang-up');
    if (_endedLocally) return;
    await Future.wait([
      if (_membershipRequested) _clearOwnMembership(),
      if (!_summarized)
        _sendEndNotice(
          reason,
          wasUnanswered: wasUnanswered,
          durationMs: durationMs,
        ),
    ]);
  }

  Future<void> _sendEndNotice(
    CallEndReason reason, {
    required bool wasUnanswered,
    required int durationMs,
  }) async {
    if (role == CallSessionRole.callee && !_membershipRequested) {
      if (reason == CallEndReason.failed || reason == CallEndReason.removed) {
        return;
      }
      await runBestEffort(
        () => declineCall(room, callId),
        label: 'decline a call we never joined',
      );
      return;
    }
    if (role == CallSessionRole.caller && !await _inviteDelivered()) return;
    if (_othersStillInCall()) return;
    final status = switch (reason) {
      CallEndReason.declinedByThem => CallSummaryStatus.declined,
      _ when wasUnanswered => CallSummaryStatus.missed,
      CallEndReason.missed => CallSummaryStatus.missed,
      _ => CallSummaryStatus.ended,
    };
    await runBestEffort(
      () => room.sendEvent(
        CallSummary(
          callId: callId,
          kind: kind.name,
          status: status,
          durationMs: durationMs,
        ).toMessageContent(membershipEventId: _membershipEventId),
        displayPendingEvent: false,
      ),
      label: 'post the call summary',
    );
  }

  bool _othersStillInCall() => _currentCallJoins().any(
    (join) =>
        join.userId != _myUserId || join.membership.deviceId != _myDeviceId,
  );

  void dispose() {
    unawaited(
      _end('a call that was let go').whenComplete(() {
        _phaseController.close();
        _remoteJoinedController.close();
      }),
    );
  }
}

class MicrophoneUnavailable implements Exception {
  const MicrophoneUnavailable();
}
