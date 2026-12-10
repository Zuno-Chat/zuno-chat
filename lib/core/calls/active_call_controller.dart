import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:matrix/matrix.dart' hide CallSession;

import '../async/serial_lock.dart';
import '../errors/best_effort.dart';
import '../errors/caught_errors.dart';
import '../errors/global_error_handler.dart';
import '../l10n/l10n.dart';
import '../matrix/rooms/room_title.dart';
import '../platform/platform_capabilities.dart';
import '../ui/notice.dart';
import '../ui/screen_awake.dart';
import 'active_call_provider.dart';
import 'call_audio_route.dart';
import 'call_picture_in_picture.dart';
import 'call_proximity.dart';
import 'call_waiting_provider.dart';
import 'matrixrtc/call_moderation.dart';
import 'matrixrtc/call_session.dart';
import 'media/webrtc_backend.dart';
import 'models/call_engine_participant.dart';
import 'models/call_engine_status.dart';
import 'models/call_kind.dart';
import 'models/call_quality.dart';
import 'models/call_status.dart';
import 'models/call_surface.dart';
import 'models/voip_participant_id.dart';
import 'notifications/call_notification_service.dart';
import 'platform/call_audio_output.dart';
import 'platform/call_tone_player.dart';
import 'platform/ongoing_call_presenter.dart';
import 'platform/system_ring.dart';
import 'show_over_lockscreen.dart';

const _callConfirmPromptDelay = Duration(seconds: 30);
const endMessagesWait = Duration(seconds: 15);

typedef _PictureInPictureOffer = ({
  bool eligible,
  int width,
  int height,
  String? streamId,
  String? ownerTag,
});

final activeCallControllerProvider =
    NotifierProvider<ActiveCallControllers, ActiveCallController?>(
      ActiveCallControllers.new,
    );

class ActiveCallControllers extends Notifier<ActiveCallController?> {
  final _deviceEffects = SerialLock();
  ActiveCallController? _current;

  @override
  ActiveCallController? build() {
    ref.listen<CallSession?>(activeCallProvider, (_, session) {
      if (identical(_current?.session, session)) return;
      _current?.leave();
      state = _current = session == null ? null : _start(session);
    });
    ref.listen<String?>(
      callWaitingProvider,
      (_, waiting) => _current?.ringWaiting(_beeps(waiting)),
    );
    final silenced = SystemRing.instance.silenced;
    silenced.addListener(_onSilenced);
    ref.onDispose(() {
      silenced.removeListener(_onSilenced);
      _current?.close();
    });
    final session = ref.read(activeCallProvider);
    return _current = session == null ? null : _start(session);
  }

  static bool _beeps(String? waiting) =>
      waiting != null && !SystemRing.instance.silenced.value;

  void _onSilenced() {
    if (SystemRing.instance.silenced.value) _current?.ringWaiting(false);
  }

  ActiveCallController _start(CallSession session) {
    return ActiveCallController(
        session: session,
        ongoingCall: ref.read(ongoingCallPresenterProvider),
        tones: ref.read(callTonePlayerProvider),
        capabilities: ref.read(platformCapabilitiesProvider),
        deviceEffects: _deviceEffects,
        ownsDevice: () {
          if (!ref.mounted) return false;
          final current = ref.read(activeCallProvider);
          return current == null || identical(current, session);
        },
        release: () {
          if (ref.mounted) ref.read(activeCallProvider.notifier).clear(session);
        },
      )
      ..start()
      ..ringWaiting(
        _beeps(waitingRing(session, SystemRing.instance.ringing.value?.callId)),
      );
  }
}

class ActiveCallController extends ChangeNotifier {
  ActiveCallController({
    required this.session,
    required this._ongoingCall,
    required this._tones,
    required PlatformCapabilities capabilities,
    required this._deviceEffects,
    required this._ownsDevice,
    required this._release,
  }) : _audioOutput = callAudioOutputFor(capabilities),
       _systemPicksStartingRoute = capabilities.callKit;

  final CallSession session;
  final OngoingCallPresenter _ongoingCall;
  final CallTonePlayer _tones;
  final CallAudioOutput _audioOutput;
  final bool _systemPicksStartingRoute;
  final SerialLock _deviceEffects;
  final bool Function() _ownsDevice;
  final void Function() _release;

  StreamSubscription<CallSessionPhase>? _phaseSub;
  StreamSubscription<void>? _remoteJoinedSub;
  StreamSubscription<List<CallEngineParticipant>>? _participantsSub;
  StreamSubscription<CallEngineStatus>? _statusSub;
  StreamSubscription<void>? _localStateSub;
  final Map<VoipParticipantId, RTCVideoRenderer> _renderers = {};
  List<CallEngineParticipant> _roster = const [];
  List<CallEngineParticipant>? _pendingRoster;
  Future<void>? _reconciling;
  List<CallEngineParticipant> _participants = const [];
  CallEngineParticipant? _local;
  List<CallEngineParticipant> _remotes = const [];
  Set<VoipParticipantId> _present = const {};
  CallEngineStatus? _engineStatus;
  late CallAudioRoute _audioRoute = startingRoute(session.kind, const {});
  Set<CallAudioRoute> _headsets = const {};
  Future<void> _headsetSync = Future.value();
  bool _routeChosen = false;
  DateTime? _talkingSince;
  Timer? _talkedLongEnoughTimer;
  bool _talkedLongEnough = false;
  bool _started = false;
  bool _finished = false;
  bool _screenOpen = false;
  bool _released = false;
  _PictureInPictureOffer? _sentPictureInPicture;
  bool? _sentProximityScreenOff;

  List<CallEngineParticipant> get participants => _participants;

  CallEngineParticipant? get local => _local;

  User? get mutedBy => switch (session.mutedBy) {
    final moderator? when _local?.audioMuted ?? false => userOf(moderator),
    _ => null,
  };

  List<CallEngineParticipant> get remotes => _remotes;

  RTCVideoRenderer? rendererFor(VoipParticipantId id) => _renderers[id];

  CallAudioRoute get audioRoute => _audioRoute;

  DateTime? get talkingSince => _talkingSince;

  bool get talkedLongEnough => _talkedLongEnough;

  CallStatus get status {
    final local = _local;
    return callStatus(
      ending: session.ending,
      calling: session.role == CallSessionRole.caller && !session.everHadRemote,
      connecting: connecting,
      someoneHere: !connecting && _remotes.isNotEmpty,
      mediaArrived: _talkingSince != null,
      keysPending:
          local == null || encrypting(local) || _remotes.every(encrypting),
    );
  }

  bool get finished => _finished;

  bool get connecting => session.phase != CallSessionPhase.active;

  bool get reconnecting => _engineStatus == CallEngineStatus.reconnecting;

  CallQuality get quality =>
      connecting ? CallQuality.good : session.engine.quality;

  CallEngineParticipant? get videoRemote =>
      _finished ? null : pictureInPictureRemote(_participants);

  CallSurface get surface {
    if (_finished) return CallSurface.none;
    if (_pictureInPicture.value) return CallSurface.pictureInPicture;
    if (_screenOpen) return CallSurface.screen;
    return videoRemote == null ? CallSurface.bar : CallSurface.window;
  }

  bool get replaced => !_ownsDevice();

  bool get screenOpen => _screenOpen;

  set screenOpen(bool open) {
    if (_screenOpen == open || _released) return;
    _screenOpen = open;
    _resyncVideo();
    _syncProximityScreenOff();
    _syncShowOverLockscreen();
    _notify();
    _releaseIfDone();
  }

  User? userFor(CallEngineParticipant participant) =>
      switch (_userIdOf(participant)) {
        final userId? => userOf(userId),
        null => null,
      };

  UserId? _userIdOf(CallEngineParticipant participant) =>
      participant.isLocal ? session.room.client.userID : participant.id.userId;

  User userOf(UserId userId) =>
      session.room.unsafeGetUserFromMemoryOrFallback(userId);

  bool encrypting(CallEngineParticipant participant) {
    if (participant.isLocal) return !participant.encrypted;
    return !((_local?.encrypted ?? false) && participant.encrypted);
  }

  void start() {
    _pictureInPicture.addListener(_onPictureInPicture);
    _phaseSub = session.phaseStream.listen(_onPhase);
    _remoteJoinedSub = session.remoteJoinedStream.listen(
      (_) => _syncRingback(),
    );
    _syncRingback();
    if (session.phase == CallSessionPhase.ended) {
      scheduleMicrotask(leave);
      return;
    }
    unawaited(_tones.prepareJoinCue());
    unawaited(session.endingStarted.then((_) => _onEnding()));
    unawaited(_attachEngine());
    unawaited(_init());
  }

  void leave() => unawaited(_finish());

  void close() {
    if (_released) return;
    _released = true;
    _talkedLongEnoughTimer?.cancel();
    _pictureInPicture.removeListener(_onPictureInPicture);
    _cancelSubscriptions();
    _audioOutput.unwatch();
  }

  Future<void> toggleMute() =>
      session.setMicrophoneMuted(!(_local?.audioMuted ?? false));

  Future<bool> toggleCamera() async {
    final turningOn =
        session.kind == CallKind.voice || !(_local?.videoEnabled ?? false);
    try {
      await _toggleCameraOrThrow();
      return true;
    } on CameraRefused {
      return !turningOn;
    } catch (e, s) {
      reportCaught('toggle camera', e, s);
      return !turningOn;
    }
  }

  Future<void> switchCamera() => session.engine.switchCamera();

  bool Function(CallEngineParticipant participant) moderationGate() {
    final canModerate = callModerationGate(session.room);
    return (participant) => switch (_userIdOf(participant)) {
      final userId? => canModerate(userId),
      null => false,
    };
  }

  Future<void> mute(CallEngineParticipant participant) =>
      session.mute(participant.id.userId);

  Future<void> remove(CallEngineParticipant participant) =>
      session.remove(participant.id.userId);

  Future<void> toggleSpeaker() =>
      _setAudioRoute(toggledRoute(_audioRoute, _headsets));

  Future<void> hangUp() => session.hangUp(byUser: true);

  void _notify() {
    if (!_released) notifyListeners();
  }

  Future<void> _init() async {
    try {
      await session.ensurePermissions();
    } catch (_) {
      return;
    }
    if (_finished) return;
    await _deviceEffects.run(() async {
      if (_finished) return;
      unawaited(_startOngoingCall());
      _started = true;
      if (session.kind == CallKind.video) ScreenAwake.instance.claim(this);
    });
    if (_finished) return;
    _syncShowOverLockscreen();
    final snapshot = await _audioOutput.read();
    _headsets = snapshot.headsets;
    if (_finished) return;
    if (!_routeChosen) {
      final live = snapshot.route;
      _audioRoute = _systemPicksStartingRoute && live != null
          ? live
          : startingRoute(session.kind, _headsets, continuing: live);
      _routeChosen = true;
    }
    _notify();
    _audioOutput.watch(_onAudioDevicesChanged);
    final started = await _deviceEffects.run(_beginCallAudio);
    if (started != null) _onHeadsets(started.headsets);
    _syncProximityScreenOff();
  }

  Future<CallAudioSnapshot?> _beginCallAudio() async {
    if (_finished) return null;
    try {
      return await _audioOutput.begin(_audioRoute);
    } catch (error, stack) {
      reportCaught('start call audio', error, stack);
      return null;
    }
  }

  Future<void> _startOngoingCall() => _ongoingCall
      .start(
        title: roomTitle(session.room, deviceLocalizations()),
        withCamera: session.kind == CallKind.video,
      )
      .catchError(
        (Object e, StackTrace s) =>
            reportCaught('start the ongoing-call notice', e, s),
      );

  void _onEnding() {
    if (_finished || _released) return;
    _notify();
    _syncRingback();
  }

  void _onPhase(CallSessionPhase phase) {
    if (_finished) return;
    _notify();
    _syncRingback();
    _syncPresence();
    if (phase == CallSessionPhase.ended) leave();
  }

  Future<void> _attachEngine() async {
    if (_finished || _released) return;
    _participantsSub ??= session.engine.participantsStream.listen((p) {
      unawaited(_reconcile(p));
    });
    _statusSub ??= session.engine.statusStream.listen((status) {
      _engineStatus = status;
      _notify();
    });
    _localStateSub ??= session.engine.localStateChangedStream.listen(
      (_) => _notify(),
    );
    _engineStatus = session.engine.status;
    await _reconcile(session.engine.participants);
  }

  ValueListenable<bool> get _pictureInPicture =>
      CallNotificationService.instance.inPictureInPicture;

  void _onPictureInPicture() {
    _resyncVideo();
    _notify();
  }

  void _resyncVideo() {
    if (_finished) return;
    unawaited(_reconcile(_roster));
  }

  Set<VoipParticipantId> _shownVideo(List<CallEngineParticipant> participants) {
    if (surface == CallSurface.screen) {
      return {
        for (final participant in participants)
          if (participant.videoEnabled) participant.id,
      };
    }
    final remote = pictureInPictureRemote(participants);
    return {?remote?.id};
  }

  Future<RTCVideoRenderer?> _createRenderer() async {
    final renderer = RTCVideoRenderer();
    try {
      await renderer.initialize();
      return renderer;
    } catch (e, s) {
      reportCaught('create call video', e, s);
      unawaited(_releaseRenderer(renderer));
      return null;
    }
  }

  Future<void> _reconcile(List<CallEngineParticipant> participants) {
    _roster = participants;
    _pendingRoster = participants;
    return _reconciling ??= _drainRoster();
  }

  Future<void> _drainRoster() async {
    try {
      while (!_finished) {
        final next = _pendingRoster;
        if (next == null) return;
        _pendingRoster = null;
        await _reconcileRenderers(next);
      }
    } finally {
      _reconciling = null;
    }
  }

  Future<void> _reconcileRenderers(
    List<CallEngineParticipant> participants,
  ) async {
    if (_finished) return;
    final shown = _shownVideo(participants);
    for (final participant in participants) {
      final stream = participant.videoEnabled ? participant.videoStream : null;
      var renderer = _renderers[participant.id];
      if (renderer == null) {
        if (stream == null) continue;
        renderer = await _createRenderer();
        if (_finished) {
          if (renderer != null) await _releaseRenderer(renderer);
          return;
        }
        if (renderer == null) continue;
        renderer.onResize = _syncPictureInPicture;
        _renderers[participant.id] = renderer;
      }
      final wanted = shown.contains(participant.id) ? stream : null;
      if (!_sameVideo(renderer.srcObject, wanted)) renderer.srcObject = wanted;
    }
    final liveIds = participants.map((p) => p.id).toSet();
    final stale = _renderers.keys.where((id) => !liveIds.contains(id)).toList();
    for (final id in stale) {
      final renderer = _renderers.remove(id);
      if (renderer != null) await _releaseRenderer(renderer);
    }
    if (_finished) return;
    _participants = participants;
    _local = participants.where((p) => p.isLocal).firstOrNull;
    _remotes = [
      for (final participant in participants)
        if (!participant.isLocal) participant,
    ];
    _syncPresence();
    if (_remotes.any((remote) => remote.sendingMedia) &&
        _talkingSince == null) {
      _talkingSince = clock.now();
      _talkedLongEnoughTimer = Timer(_callConfirmPromptDelay, () {
        _talkedLongEnough = true;
        _notify();
      });
    }
    _notify();
    _syncPictureInPicture();
  }

  bool _sameVideo(MediaStream? attached, MediaStream? wanted) =>
      attached?.id == wanted?.id && attached?.ownerTag == wanted?.ownerTag;

  Future<void> _releaseRenderer(RTCVideoRenderer renderer) =>
      runBestEffort(renderer.dispose, label: 'release call video');

  void _syncPictureInPicture() {
    if (_finished) return;
    final remote = pictureInPictureRemote(_participants);
    final renderer = _renderers[remote?.id];
    final aspect = pictureInPictureAspect(
      renderer?.videoWidth ?? 0,
      renderer?.videoHeight ?? 0,
    );
    final video = remote?.videoStream;
    _sendPictureInPicture((
      eligible: remote != null,
      width: aspect.width,
      height: aspect.height,
      streamId: video?.id,
      ownerTag: video?.ownerTag,
    ));
  }

  void _sendPictureInPicture(_PictureInPictureOffer next) {
    if (next == _sentPictureInPicture) return;
    _sentPictureInPicture = next;
    unawaited(
      runBestEffort(
        () => CallNotificationService.instance.setPictureInPicture(
          eligible: next.eligible,
          aspectWidth: next.width,
          aspectHeight: next.height,
          streamId: next.streamId,
          ownerTag: next.ownerTag,
        ),
        label: 'offer picture-in-picture',
      ),
    );
  }

  void _syncProximityScreenOff() {
    if (!_started || _finished) return;
    _sendProximityScreenOff(
      proximityScreenOffWanted(
        kind: session.kind,
        audioRoute: _audioRoute,
        screenOpen: _screenOpen,
      ),
    );
  }

  void _sendProximityScreenOff(bool enabled) {
    if (enabled == _sentProximityScreenOff) return;
    _sentProximityScreenOff = enabled;
    unawaited(
      runBestEffort(
        () => CallNotificationService.instance.setProximityScreenOff(enabled),
        label: 'blank the screen at the ear',
      ),
    );
  }

  void _syncShowOverLockscreen() {
    if (!_started || _finished) return;
    if (!_screenOpen) {
      ShowOverLockscreen.instance.release(this);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_started && !_finished && _screenOpen) {
        ShowOverLockscreen.instance.claim(this);
      }
    });
  }

  void ringWaiting(bool waiting) {
    if (!_finished) _tone(CallTone.waiting, on: waiting);
  }

  void _syncRingback() {
    if (session.role != CallSessionRole.caller) return;
    _tone(CallTone.ringback, on: !session.everHadRemote && !session.ending);
  }

  void _tone(CallTone tone, {required bool on}) =>
      unawaited(on ? _tones.start(tone) : _tones.stop(tone));

  void _syncPresence() {
    if (_finished || session.ending) return;
    final before = _present;
    final present = _present = connecting
        ? const <VoipParticipantId>{}
        : {for (final remote in _remotes) remote.id};
    if (!before.containsAll(present) && _ownsDevice()) {
      unawaited(_tones.playJoinCue());
    }
  }

  void _onAudioDevicesChanged() {
    _headsetSync = _headsetSync.then((_) => _syncHeadsets());
  }

  Future<void> _syncHeadsets() async {
    final snapshot = await _audioOutput.read();
    if (_finished || _onHeadsets(snapshot.headsets)) return;
    final actual = snapshot.route;
    if (actual == null || actual == _audioRoute) return;
    _audioRoute = actual;
    _notify();
    _syncProximityScreenOff();
  }

  bool _onHeadsets(Set<CallAudioRoute> headsets) {
    if (_finished) return true;
    final next = routeAfterHeadsetChange(
      route: _audioRoute,
      before: _headsets,
      after: headsets,
      kind: session.kind,
    );
    _headsets = headsets;
    if (next == null) return false;
    unawaited(_setAudioRoute(next));
    return true;
  }

  Future<void> _setAudioRoute(CallAudioRoute route) async {
    if (_finished) return;
    _audioRoute = route;
    _routeChosen = true;
    _notify();
    _syncProximityScreenOff();
    await runBestEffort(
      () => _audioOutput.apply(route),
      label: 'route call audio',
    );
  }

  Future<void> _toggleCameraOrThrow() async {
    if (session.kind == CallKind.voice) {
      await session.engine.switchToVideo();
      if (_finished) return;
      ScreenAwake.instance.claim(this);
      session.kind = CallKind.video;
      _letOngoingCallUseCamera();
      if (_audioRoute == CallAudioRoute.earpiece) {
        unawaited(_setAudioRoute(CallAudioRoute.speaker));
      }
      _syncProximityScreenOff();
      _notify();
      unawaited(session.refreshMembership());
      return;
    }
    final cameraOn = _local?.videoEnabled ?? false;
    await session.engine.setCameraEnabled(!cameraOn);
    if (!cameraOn) _letOngoingCallUseCamera();
    unawaited(session.refreshMembership());
  }

  void _letOngoingCallUseCamera() => unawaited(
    _deviceEffects.run(() async {
      if (_finished || !_started || !_ownsDevice()) return;
      await _startOngoingCall();
    }),
  );

  Future<void> _finish() async {
    if (_finished) return;
    _finished = true;
    _talkedLongEnoughTimer?.cancel();
    _release();
    _notify();
    for (final tone in CallTone.values) {
      _tone(tone, on: false);
    }
    ShowOverLockscreen.instance.release(this);
    ScreenAwake.instance.release(this);
    _audioOutput.unwatch();
    await _deviceEffects.run(_releaseDevice);
    _releaseMedia();
    if (session.endMessage(deviceLocalizations()) case final message?) {
      globalScaffoldMessengerKey.currentState?.say(message);
    }
    _releaseIfDone();
    await _stopOngoingCallOnceSent();
  }

  Future<void> _releaseDevice() async {
    if (!_ownsDevice()) return;
    final offered = _sentPictureInPicture;
    final aspect = offered == null
        ? pictureInPictureAspect(0, 0)
        : (width: offered.width, height: offered.height);
    _sendPictureInPicture((
      eligible: false,
      width: aspect.width,
      height: aspect.height,
      streamId: null,
      ownerTag: null,
    ));
    _sendProximityScreenOff(false);
    await runBestEffort(_audioOutput.end, label: 'stop call audio');
    await ShowOverLockscreen.instance.releaseUnclaimed();
  }

  Future<void> _stopOngoingCallOnceSent() async {
    await runBestEffort(
      () => session.hangUpFinished.timeout(endMessagesWait, onTimeout: () {}),
      label: 'wait for the call\'s last messages',
    );
    await _deviceEffects.run(() async {
      if (!_ownsDevice()) return;
      await runBestEffort(
        _ongoingCall.stop,
        label: 'stop the ongoing-call notice',
      );
    });
  }

  void _releaseMedia() {
    _pictureInPicture.removeListener(_onPictureInPicture);
    _cancelSubscriptions();
    _pendingRoster = null;
    for (final renderer in _renderers.values) {
      unawaited(_releaseRenderer(renderer));
    }
    _renderers.clear();
  }

  void _releaseIfDone() {
    if (!_finished || _screenOpen || _released) return;
    _released = true;
    dispose();
  }

  void _cancelSubscriptions() {
    unawaited(_phaseSub?.cancel());
    unawaited(_remoteJoinedSub?.cancel());
    unawaited(_participantsSub?.cancel());
    unawaited(_statusSub?.cancel());
    unawaited(_localStateSub?.cancel());
  }
}
