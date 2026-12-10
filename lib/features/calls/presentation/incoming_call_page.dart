import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/calls/active_call_controller.dart';
import '../../../core/calls/active_call_provider.dart';
import '../../../core/calls/call_waiting_provider.dart';
import '../../../core/calls/matrixrtc/call_decline.dart';
import '../../../core/calls/matrixrtc/incoming_call.dart';
import '../../../core/calls/matrixrtc/resolved_call_ids_provider.dart';
import '../../../core/calls/models/call_kind.dart';
import '../../../core/calls/platform/incoming_call_presenter.dart';
import '../../../core/calls/platform/system_ring.dart';
import '../../../core/calls/ring_identity.dart';
import '../../../core/calls/show_over_lockscreen.dart';
import '../../../core/errors/best_effort.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/matrix/media/avatars/mxc_avatar.dart';
import '../../../core/matrix/rooms/room_title.dart';
import '../../../core/platform/platform_capabilities.dart';
import '../../../core/ui/close_own_route.dart';
import '../../../core/ui/zuno_colors.dart';
import '../../../core/ui/zuno_theme.dart';
import 'call_bar.dart';
import 'call_page.dart';
import 'call_stage.dart';

class IncomingCallPage extends ConsumerStatefulWidget {
  final IncomingCall call;

  const IncomingCallPage({required this.call, super.key});

  @override
  ConsumerState<IncomingCallPage> createState() => _IncomingCallPageState();
}

class _IncomingCallPageState extends ConsumerState<IncomingCallPage> {
  static final _volumeKeys = {
    LogicalKeyboardKey.audioVolumeUp,
    LogicalKeyboardKey.audioVolumeDown,
  };

  late final IncomingCallPresenter _incomingCallPresenter;
  late final bool _ownsRing;
  bool _resolved = false;
  bool _swallowingVolumeKey = false;

  @override
  void initState() {
    super.initState();
    _incomingCallPresenter = ref.read(incomingCallPresenterProvider);
    _ownsRing = !ref.read(platformCapabilitiesProvider).callKit;
    unawaited(_loadIdentity());
    ref.listenManual(resolvedCallIdsProvider, (_, resolved) {
      if (resolved.contains(widget.call.callId)) _settle();
    });
    if (ref.read(resolvedCallIdsProvider).contains(widget.call.callId)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _settle());
      return;
    }
    ShowOverLockscreen.instance.claim(this);
    if (_ownsRing) {
      SystemRing.instance.set(
        roomId: widget.call.room.id,
        callId: widget.call.callId,
      );
      HardwareKeyboard.instance.addHandler(_silenceOnVolumeKey);
    }
    ref.listenManual<String?>(
      callWaitingProvider,
      (_, _) => _ringAloudUnlessWaiting(),
      fireImmediately: true,
    );
  }

  void _ringAloudUnlessWaiting() {
    final callId = widget.call.callId;
    if (_resolved) return;
    if (waitingRing(ref.read(activeCallProvider), callId) != null) return;
    if (SystemRing.instance.ringing.value?.callId != callId) return;
    unawaited(_incomingCallPresenter.ringAloud(callId));
  }

  bool _silenceOnVolumeKey(KeyEvent event) {
    if (_resolved || !_volumeKeys.contains(event.logicalKey)) return false;
    if (event is KeyDownEvent) {
      _swallowingVolumeKey = !SystemRing.instance.silenced.value;
      if (_swallowingVolumeKey) _silence();
    }
    return _swallowingVolumeKey;
  }

  void _silence() =>
      unawaited(_incomingCallPresenter.silence(widget.call.callId));

  Future<void> _loadIdentity() async {
    await loadRingIdentity(widget.call, allowNetwork: true);
    if (mounted) setState(() {});
  }

  void _releaseRing() {
    if (_ownsRing) SystemRing.instance.clear(widget.call.callId);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_silenceOnVolumeKey);
    _releaseRing();
    unawaited(
      _incomingCallPresenter.cancelIncoming(
        roomId: widget.call.room.id,
        callId: widget.call.callId,
      ),
    );
    ShowOverLockscreen.instance.release(this);
    super.dispose();
  }

  void _settle() {
    if (_resolved) return;
    _resolved = true;
    _dismiss();
  }

  void _dismiss() {
    _releaseRing();
    if (mounted) closeOwnRoute(context);
  }

  void _accept() {
    if (_resolved) return;
    _resolved = true;
    final session = ref.read(activeCallProvider.notifier).answer(widget.call);
    if (session == null) {
      _dismiss();
      return;
    }
    _releaseRing();
    if (!mounted) return;
    final call = ref.read(activeCallControllerProvider);
    if (call != null) {
      showAnsweredCallScreen(Navigator.of(context), call, replace: true);
    }
    session.accept().ignore();
  }

  void _decline() {
    if (_resolved) return;
    _resolved = true;
    final IncomingCall(:room, :callId) = widget.call;
    ref.read(resolvedCallIdsProvider.notifier).markResolved(callId);
    _dismiss();
    unawaited(
      runBestEffort(
        () => declineCall(room, callId),
        label: 'decline a call from its ring screen',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final call = widget.call;
    final identity = ringIdentity(call, context.l10n);
    final waiting = ref.watch(callWaitingProvider) == call.callId;
    final onTheLine = waiting ? ref.watch(activeCallControllerProvider) : null;
    return PopScope(
      canPop: false,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Theme(
          data: zunoDarkTheme,
          child: Builder(
            builder: (context) {
              final theme = Theme.of(context);
              final l10n = context.l10n;
              return Scaffold(
                body: SafeArea(
                  child: Column(
                    children: [
                      if (onTheLine != null) _CallOnTheLine(call: onTheLine),
                      Expanded(
                        child: CallPortrait(
                          avatarBuilder: (radius) => MxcAvatar(
                            client: call.room.client,
                            avatarUrl: identity.avatarUrl,
                            fallbackText: identity.name,
                            toneSeed: identity.toneSeed,
                            radius: radius,
                          ),
                          name: identity.name,
                          details: [
                            if (identity.caller case final caller?)
                              Text(
                                caller,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.titleMedium,
                              ),
                            Text(
                              call.kind == CallKind.video
                                  ? l10n.callsIncomingVideo
                                  : l10n.callsIncomingVoice,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyLarge!.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            if (_ownsRing)
                              ValueListenableBuilder(
                                valueListenable: SystemRing.instance.silenced,
                                builder: (context, silenced, _) => silenced
                                    ? const SizedBox.shrink()
                                    : Padding(
                                        padding: const EdgeInsets.only(top: 16),
                                        child: FilledButton.tonalIcon(
                                          onPressed: _silence,
                                          icon: const Icon(Icons.volume_off),
                                          label: Text(l10n.callsSilence),
                                        ),
                                      ),
                              ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(48, 8, 48, 32),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Flexible(
                              child: _RingActionButton(
                                icon: Icons.call_end,
                                color: callEndColor,
                                label: l10n.callsDecline,
                                onPressed: _decline,
                              ),
                            ),
                            Flexible(
                              child: _RingActionButton(
                                icon: call.kind == CallKind.video
                                    ? Icons.videocam
                                    : Icons.call,
                                color: callAcceptColor,
                                label: waiting
                                    ? l10n.callsEndAndAnswer
                                    : l10n.callsAccept,
                                onPressed: _accept,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _RingActionButton extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label;
  final VoidCallback onPressed;

  const _RingActionButton({
    required this.icon,
    required this.color,
    required this.label,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          icon: Icon(icon),
          iconSize: 30,
          tooltip: label,
          style: IconButton.styleFrom(
            backgroundColor: color,
            foregroundColor: onCallActionColor,
            fixedSize: const Size(72, 72),
          ),
          onPressed: onPressed,
        ),
        const SizedBox(height: 8),
        ExcludeSemantics(
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.labelLarge,
          ),
        ),
      ],
    );
  }
}

class _CallOnTheLine extends StatelessWidget {
  final ActiveCallController call;

  const _CallOnTheLine({required this.call});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
      child: ListenableBuilder(
        listenable: call,
        builder: (context, _) => CallTitleStatus(
          call: call,
          title: l10n.callsOnCallWith(roomTitle(call.session.room, l10n)),
          style: theme.textTheme.bodyMedium!.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
          alignment: MainAxisAlignment.center,
        ),
      ),
    );
  }
}
