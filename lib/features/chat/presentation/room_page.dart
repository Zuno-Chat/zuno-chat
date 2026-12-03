import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:matrix/matrix.dart';

import '../../../core/calls/active_call_provider.dart';
import '../../../core/calls/matrixrtc/active_room_call.dart';
import '../../../core/calls/matrixrtc/call_unread_correction_provider.dart';
import '../../../core/calls/models/call_kind.dart';
import '../../../core/calls/module/calls_offer_provider.dart';
import '../../../core/errors/best_effort.dart';
import '../../../core/errors/caught_errors.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/matrix/events/read_receipts.dart';
import '../../../core/matrix/media/media_audio_session.dart';
import '../../../core/matrix/media/voice/voice_recording.dart';
import '../../../core/matrix/rooms/permissions/room_permission.dart';
import '../../../core/matrix/rooms/room_changes.dart';
import '../../../core/matrix/rooms/room_timeline_reload.dart';
import '../../../core/matrix/rooms/room_title.dart';
import '../../../core/matrix/sync/connectivity_provider.dart';
import '../../../core/matrix/sync/sync_coordinator_provider.dart';
import '../../../core/navigation/chat_route.dart';
import '../../../core/navigation/launch_route.dart';
import '../../../core/notifications/messages/message_notifications.dart';
import '../../../core/platform/platform_capabilities.dart';
import '../../../core/security/recovery_code.dart';
import '../../../core/security/recovery_code_leak.dart';
import '../../../core/security/security_providers.dart';
import '../../../core/settings/app_preferences_provider.dart';
import '../../../core/share/inbound_share.dart';
import '../../../core/ui/bottom_bars.dart';
import '../../../core/ui/close_own_route.dart';
import '../../../core/ui/inline_feedback.dart';
import '../../../core/ui/keep_clear.dart';
import '../../../core/ui/notice.dart';
import '../../../core/ui/route_settled.dart';
import '../../../core/ui/zuno_motion.dart';
import '../../calls/presentation/active_call_banner.dart';
import '../../calls/presentation/room_calls.dart';
import '../../communities/presentation/join_requests_view.dart';
import '../../location/presentation/live_location_banner.dart';
import '../../room_info/presentation/person_sheet.dart';
import '../../room_info/presentation/room_info_page.dart';
import '../../security_alerts/presentation/security_alert_banners.dart';
import '../data/chat_timeline.dart';
import '../data/discarded_sends.dart';
import '../data/message_kinds.dart';
import '../data/room_sender.dart';
import '../data/typing_announcer.dart';
import '../data/unsent.dart';
import 'attachment_menu.dart';
import 'chat_wallpaper.dart';
import 'emoji_panel.dart';
import 'media_viewer/media_viewer_page.dart';
import 'mention_suggestions.dart';
import 'message_actions.dart';
import 'message_composer.dart';
import 'message_list_view.dart';
import 'pending_invite_banner.dart';
import 'recovery_code_warning.dart';
import 'reply_target_cache.dart';
import 'room_app_bar.dart';
import 'room_menu.dart';
import 'voice_recorder.dart';

const _doubleTapReaction = '❤️';
const _scrollToBottomThreshold = 300.0;

class RoomPage extends ConsumerStatefulWidget {
  final Room room;
  final InboundShare? pendingShare;

  const RoomPage({required this.room, this.pendingShare, super.key});

  @override
  ConsumerState<RoomPage> createState() => _RoomPageState();
}

void openChat(
  NavigatorState navigator,
  Room room, {
  InboundShare? share,
  bool instant = false,
  RoutePush? push,
}) {
  final page = pageRoute<void>(
    instant: instant,
    builder: (_) => RoomPage(room: room, pendingShare: share),
  );
  if (!returnToChat(navigator, room.id)) {
    unawaited((push ?? navigator.push<void>)(page));
  } else if (share != null) {
    unawaited(navigator.pushReplacement(page));
  }
}

class _RoomPageState extends ConsumerState<RoomPage>
    with WidgetsBindingObserver, RouteSettled<RoomPage> {
  final _input = TextEditingController();
  late final _emojiPanel = EmojiPanelController(
    text: () => _input,
    preferences: ref.read(sharedPreferencesProvider),
  );
  final _scrollController = ScrollController();
  final _showScrollToBottom = ValueNotifier(false);
  late final TypingAnnouncer _typing;
  late final VoiceRecorder _recorder;
  final _timelineNotifier = ChatTimeline();
  Timeline? get _timeline => _timelineNotifier.value;
  set _timeline(Timeline? timeline) => _timelineNotifier.value = timeline;
  Timeline? _pendingTimeline;
  bool _checkingSend = false;
  Event? _editingEvent;
  String _draftBeforeEdit = '';
  Event? _replyingToEvent;

  StreamSubscription<SyncUpdate>? _syncSub;
  String? _lastMarkedReadEventId;
  bool _historyStalled = false;

  late var _replyTargets = _newReplyTargets();
  bool _gettingFile = false;

  bool _isForeground = true;

  RoomSender get _sender => ref.read(roomSenderProvider(widget.room));

  late final _unsent = ref.read(unsentProvider);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final unsent = _unsent.textOf(widget.room);
    if (unsent.isNotEmpty) _showInComposer(unsent);
    _input.addListener(_keepUnsent);
    _typing = TypingAnnouncer(
      room: widget.room,
      input: _input,
      enabled: () => ref.read(sendTypingIndicatorProvider),
    );
    final room = widget.room;
    _recorder = VoiceRecorder(
      setup: voiceRecordingSetup(ref.read(platformCapabilitiesProvider)),
      audio: ref.read(mediaAudioSessionProvider),
      onRecorded: (clip) => _sender.sendVoice(
        clip.bytes,
        duration: clip.duration,
        waveform: clip.waveform,
      ),
      onProblem: _onRecordingProblem,
      keep: (clip) => _unsent.keepVoice(room, clip),
      kept: () => _unsent.voiceOf(room),
    );
    final share = widget.pendingShare;
    if (share != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _applyPendingShare(share),
      );
    }
    unawaited(
      MessageNotifications.instance.cancelMessageNotification(widget.room.id),
    );
    _scrollController.addListener(_maybeLoadMoreHistory);
    _scrollController.addListener(_updateScrollToBottomVisibility);
    unawaited(_loadTimeline());
    _syncSub = widget.room.client.onSync.stream.listen((_) {
      if (mounted && _historyStalled) _resumeHistory();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    markChatRoute(context, widget.room.id);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final isForeground = chatInFront(state);
    if (isForeground == _isForeground) return;
    _isForeground = isForeground;
    if (!isForeground) return;
    unawaited(
      MessageNotifications.instance.cancelMessageNotification(widget.room.id),
    );
    _markLatestRead();
  }

  void _keepUnsent() => _unsent.keepText(
    widget.room,
    _editingEvent == null ? _input.text : _draftBeforeEdit,
  );

  ReplyTargetCache _newReplyTargets() =>
      ReplyTargetCache(widget.room.getEventById);

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollController.removeListener(_maybeLoadMoreHistory);
    _scrollController.removeListener(_updateScrollToBottomVisibility);
    _scrollController.dispose();
    _showScrollToBottom.dispose();
    _replyTargets.dispose();
    _timelineNotifier.dispose();
    _timeline?.cancelSubscriptions();
    _pendingTimeline?.cancelSubscriptions();
    _syncSub?.cancel();
    _typing.dispose();
    _input.dispose();
    _emojiPanel.dispose();
    _recorder.dispose();
    super.dispose();
  }

  Future<void> _openRoomInfo() async {
    final navigator = Navigator.of(context);
    final result = await navigator.push<RoomInfoResult>(
      MaterialPageRoute(
        builder: (_) => RoomInfoPage(
          room: widget.room,
          viewerChat: _viewerChat,
          onStartCall: (kind) {
            navigator.pop();
            unawaited(_startCall(kind));
          },
        ),
      ),
    );
    if (result == RoomInfoResult.left && mounted) navigator.pop();
  }

  void _openSender(Event event) => unawaited(
    openPersonSheet(
      context,
      ref,
      room: widget.room,
      user: event.senderFromMemoryOrFallback,
    ),
  );

  Future<void> _startCall(CallKind kind) =>
      startRoomCall(context, ref, widget.room, kind);

  void _applyPendingShare(InboundShare share) {
    if (!mounted) return;
    final text = share.text;
    if (text != null) {
      _showInComposer(_input.text.isEmpty ? text : '${_input.text}\n$text');
    }
    unawaited(sendSharedFiles(context, ref, widget.room, share.files));
  }

  void _showAttachmentMenu() => unawaited(
    showAttachmentMenu(
      context,
      ref,
      widget.room,
      onFetchingFile: (fetching) {
        if (mounted) setState(() => _gettingFile = fetching);
      },
    ),
  );

  @override
  void onRouteSettled() {
    setState(() {});
    _applyPendingTimeline();
  }

  void _applyPendingTimeline() {
    final timeline = _pendingTimeline;
    if (timeline == null) return;
    _pendingTimeline = null;
    setState(() => _timeline = timeline);
    _markLatestRead();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _maybeLoadMoreHistory(),
    );
  }

  Future<void> _loadTimeline() async {
    final timeline = await widget.room.getTimeline(
      onUpdate: () {
        if (!mounted || _timeline == null) return;
        _timelineNotifier.changed();
        _markLatestRead();
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _maybeLoadMoreHistory(),
        );
      },
    );
    if (!mounted) {
      timeline.cancelSubscriptions();
      return;
    }
    _pendingTimeline = timeline;
    unawaited(
      ref.read(discardedSendsProvider).settle(widget.room, timeline.events),
    );
    if (routeSettled) _applyPendingTimeline();
  }

  Future<void> _reloadMessages() async {
    _timeline?.cancelSubscriptions();
    _replyTargets.dispose();
    setState(() {
      _timeline = null;
      _replyTargets = _newReplyTargets();
      _historyStalled = false;
    });
    try {
      await reloadRoomTimeline(
        widget.room,
        sync: ref.read(syncCoordinatorProvider),
      );
    } catch (e, s) {
      reportCaught('reload messages', e, s);
      if (mounted) {
        ScaffoldMessenger.of(context).sayFailed(
          context.l10n,
          e,
          failed: context.l10n.chatMessagesNotReloaded,
        );
      }
    }
    await _loadTimeline();
  }

  void _onRecordingProblem(VoiceRecordingProblem problem) {
    if (!mounted) return;
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    switch (problem) {
      case VoiceRecordingProblem.microphoneDenied:
        messenger.say(l10n.chatMicrophoneAccessNeeded);
      case VoiceRecordingProblem.didNotStart:
        messenger.say(l10n.chatRecordingDidNotStart);
      case VoiceRecordingProblem.notSent:
        messenger.sayFailed(l10n, null, failed: l10n.chatVoiceMessageNotSent);
    }
  }

  void _markLatestRead() {
    if (!_isForeground) return;
    final timeline = _timeline;
    if (timeline == null) return;
    final latest = timeline.events.where(canCarryReadMarker).firstOrNull;
    if (latest == null || latest.eventId == _lastMarkedReadEventId) return;
    final eventId = latest.eventId;
    _lastMarkedReadEventId = eventId;
    unawaited(
      runBestEffort(
        () => markRoomRead(widget.room, eventId),
        label: 'setReadMarker',
      ).then((ok) {
        if (!ok && _lastMarkedReadEventId == eventId) {
          _lastMarkedReadEventId = null;
        }
      }),
    );
    ref.read(callUnreadCorrectionProvider.notifier).clearFor(widget.room.id);
  }

  void _maybeLoadMoreHistory() {
    if (!mounted || _historyStalled) return;
    final timeline = _timeline;
    if (timeline == null || !timeline.canRequestHistory) return;
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels < position.maxScrollExtent - 400) return;
    if (ref.read(isOfflineProvider).value ?? false) return;
    unawaited(_requestHistory(timeline));
  }

  Future<void> _requestHistory(Timeline timeline) async {
    final ok = await runBestEffort(
      timeline.requestHistory,
      label: 'requestHistory',
    );
    if (!ok) _historyStalled = true;
  }

  void _resumeHistory() {
    _historyStalled = false;
    _maybeLoadMoreHistory();
  }

  void _retryAfterReconnect() {
    _markLatestRead();
    _resumeHistory();
    _sender.retryAll(_timeline);
  }

  void _updateScrollToBottomVisibility() {
    if (!_scrollController.hasClients) return;
    _showScrollToBottom.value =
        _scrollController.position.pixels > _scrollToBottomThreshold;
  }

  void _scrollToBottom() {
    if (!_scrollController.hasClients) return;
    final duration = ZunoDurations.motion(context, ZunoDurations.page);
    if (duration == Duration.zero) {
      _scrollController.jumpTo(0);
      return;
    }
    _scrollController.animateTo(0, duration: duration, curve: Curves.easeOut);
  }

  void _send() {
    final text = _input.text.trim();
    if (text.isEmpty || _checkingSend) return;
    unawaited(
      _confirmThenSend(
        text,
        editing: _editingEvent,
        replyingTo: _replyingToEvent,
      ),
    );
  }

  Future<void> _confirmThenSend(
    String text, {
    Event? editing,
    Event? replyingTo,
  }) async {
    _checkingSend = true;
    final bool confirmed;
    try {
      confirmed = await _confirmSending(text);
    } finally {
      _checkingSend = false;
    }
    if (!confirmed || !mounted) return;
    setState(() {
      if (_editingEvent == null) _input.clear();
      _leaveEdit();
      _replyingToEvent = null;
    });
    await _sender.sendText(text, editing: editing, replyingTo: replyingTo);
  }

  Future<bool> _confirmSending(String text) async {
    final wordlist = await _recoveryWordlist();
    if (!mounted) return false;
    return !messageRevealsRecoveryCode(text, wordlist) ||
        await confirmSendingRecoveryCode(context);
  }

  Future<RecoveryWordlist?> _recoveryWordlist() async {
    try {
      return await ref.read(recoveryWordlistProvider.future);
    } catch (_) {
      return null;
    }
  }

  void _closeEmojiAfterFrame() {
    if (!_emojiPanel.open) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _emojiPanel.close();
    });
  }

  void _showInComposer(String text) {
    _input.text = text;
    _input.selection = TextSelection.collapsed(offset: text.length);
  }

  void _leaveEdit() {
    if (_editingEvent == null) return;
    _editingEvent = null;
    _showInComposer(_draftBeforeEdit);
    _draftBeforeEdit = '';
  }

  late final _viewerChat = ViewerChat(
    room: widget.room,
    timeline: _timelineNotifier,
    startReply: (event) => _returnFromViewer(_startReply, event),
    startEdit: (event) => _returnFromViewer(_startEdit, event),
  );

  void _returnFromViewer(void Function(Event event) start, Event event) {
    if (!mounted) return;
    returnToOwnRoute(context);
    start(event);
  }

  void _openMedia(Event event) =>
      unawaited(openMediaViewer(context, chat: _viewerChat, opened: event));

  void _startReply(Event event) {
    setState(() {
      _leaveEdit();
      _replyingToEvent = event;
    });
  }

  void _startEdit(Event event) {
    setState(() {
      if (_editingEvent == null) _draftBeforeEdit = _input.text;
      _replyingToEvent = null;
      _editingEvent = event;
      _showInComposer(displayBody(event, _timeline!));
    });
  }

  void _cancelCompose() {
    setState(() {
      _leaveEdit();
      _replyingToEvent = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final showHiddenMessages = ref.watch(showHiddenMessagesProvider);
    final sender = ref.watch(roomSenderProvider(widget.room));
    ref.listen<AsyncValue<bool>>(isOfflineProvider, (previous, next) {
      if (becameOnline(previous, next)) _retryAfterReconnect();
    });
    return RoomChangesBuilder(
      changes: RoomChanges.state(widget.room),
      builder: (context) => _page(context, sender, showHiddenMessages),
    );
  }

  Widget _page(
    BuildContext context,
    RoomSender sender,
    bool showHiddenMessages,
  ) {
    final timeline = _timeline;
    final canCall = roomCanCall(
      widget.room,
      callsOffered: ref.watch(callsOfferedProvider),
    );
    final l10n = context.l10n;
    final canPost = canPostInRoom(widget.room);
    if (!canPost) _closeEmojiAfterFrame();

    return EmojiPanelBackGuard(
      controller: _emojiPanel,
      child: Scaffold(
        appBar: RoomAppBar(
          room: widget.room,
          canCall: canCall,
          onOpenInfo: _openRoomInfo,
          onStartCall: _startCall,
          menuBuilder: (_) => roomMenuItems(
            context,
            ref,
            widget.room,
            onOpenInfo: _openRoomInfo,
            onReload: () => unawaited(_reloadMessages()),
          ),
        ),
        body: SafeArea(
          child: Stack(
            children: [
              const ChatWallpaperBackground(),
              Positioned.fill(
                child: LayoutBuilder(
                  builder: (context, body) => Column(
                    children: [
                      SecurityAlertBanners.room(widget.room),
                      PendingInviteBanner(room: widget.room),
                      JoinRequestsBanner(room: widget.room),
                      if (canCall) _RoomCallBanner(room: widget.room),
                      LiveLocationBanner(room: widget.room),
                      Expanded(
                        child: timeline == null
                            ? _TimelinePlaceholder(loading: routeSettled)
                            : Stack(
                                children: [
                                  ListenableBuilder(
                                    listenable: sender,
                                    builder: (_, _) => MessageListView(
                                      room: widget.room,
                                      timeline: _timelineNotifier,
                                      controller: _scrollController,
                                      showHiddenMessages: showHiddenMessages,
                                      canRespond: canPost,
                                      failedSends: sender.failed,
                                      sendingGalleryIds:
                                          sender.sendingGalleryIds,
                                      pendingSends: sender.pending,
                                      replyTargets: _replyTargets,
                                      onLongPress: (event, gallery) =>
                                          showMessageActions(
                                            context,
                                            ref,
                                            room: widget.room,
                                            timeline: timeline,
                                            event: event,
                                            gallery: gallery,
                                            onReply: _startReply,
                                            onEdit: _startEdit,
                                          ),
                                      onDoubleTap: (event) => reactToMessage(
                                        context,
                                        event,
                                        timeline,
                                        _doubleTapReaction,
                                      ),
                                      onSwipeReply: _startReply,
                                      onResend: sender.resend,
                                      onRetryFailedSend: sender.retry,
                                      onOpenMedia: _openMedia,
                                      onOpenSender: _openSender,
                                      onBackgroundTap: _emojiPanel.close,
                                    ),
                                  ),
                                  Positioned(
                                    right: 12,
                                    bottom: 12,
                                    child: _ScrollToLatestButton(
                                      visible: _showScrollToBottom,
                                      onPressed: _scrollToBottom,
                                    ),
                                  ),
                                ],
                              ),
                      ),
                      KeepClearArea(
                        child: BottomBars(
                          maxHeight: body.maxHeight,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (timeline != null &&
                                  (_editingEvent != null ||
                                      _replyingToEvent != null))
                                ListenableBuilder(
                                  listenable: _timelineNotifier,
                                  builder: (context, _) => ComposeBar(
                                    title: _editingEvent != null
                                        ? l10n.chatEditingMessage
                                        : l10n.chatReplyingTo(
                                            _replyingToEvent!
                                                .senderFromMemoryOrFallback
                                                .calcDisplayname(),
                                          ),
                                    snippet: previewSnippet(
                                      l10n,
                                      _editingEvent ?? _replyingToEvent!,
                                      timeline,
                                    ),
                                    onCancel: _cancelCompose,
                                  ),
                                ),
                              if (!widget.room.isDirectChat && canPost)
                                MentionSuggestions(
                                  room: widget.room,
                                  controller: _input,
                                ),
                              if (canPost) ...[
                                MessageComposer(
                                  controller: _input,
                                  emojiPanel: _emojiPanel,
                                  onSend: _send,
                                  onAttach: _showAttachmentMenu,
                                  attaching: _gettingFile,
                                  recorder: _recorder,
                                ),
                                EmojiPanel(controller: _emojiPanel),
                              ] else
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 12,
                                  ),
                                  child: Center(
                                    child: Text(
                                      widget.room.isAbandonedDMRoom
                                          ? l10n.chatPartnerLeft(
                                              roomTitle(widget.room, l10n),
                                            )
                                          : l10n.chatCannotSend,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RoomCallBanner extends ConsumerStatefulWidget {
  final Room room;

  const _RoomCallBanner({required this.room});

  @override
  ConsumerState<_RoomCallBanner> createState() => _RoomCallBannerState();
}

class _RoomCallBannerState extends ConsumerState<_RoomCallBanner> {
  bool _shown = false;

  bool _whileShown(SyncUpdate _) => _shown;

  @override
  Widget build(BuildContext context) {
    final ownCall = ref.watch(activeCallProvider)?.callId;
    return RoomChangesBuilder(
      changes: RoomChanges.where(widget.room.client, syncs: _whileShown),
      builder: (context) {
        final room = widget.room;
        final ownUserId = room.client.userID;
        final call = ownUserId == null
            ? null
            : findActiveRoomCall(room, excludeUserId: ownUserId);
        _shown = call != null && ownCall != call.callId;
        if (call == null || !_shown) return const SizedBox.shrink();
        return ActiveCallBanner(
          call: call,
          onJoin: () => joinRoomCall(context, ref, room, call),
        );
      },
    );
  }
}

class _TimelinePlaceholder extends StatelessWidget {
  final bool loading;

  const _TimelinePlaceholder({required this.loading});

  @override
  Widget build(BuildContext context) {
    if (!loading) return const SizedBox.expand();
    return const Center(child: InlineSpinner(size: 24));
  }
}

class _ScrollToLatestButton extends StatelessWidget {
  final ValueListenable<bool> visible;
  final VoidCallback onPressed;

  const _ScrollToLatestButton({required this.visible, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ValueListenableBuilder<bool>(
      valueListenable: visible,
      builder: (context, show, _) {
        if (!show) return const SizedBox.shrink();
        return Tooltip(
          message: context.l10n.chatScrollToLatest,
          child: Material(
            color: colors.surfaceContainerHighest,
            shape: CircleBorder(side: BorderSide(color: colors.outlineVariant)),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onPressed,
              child: SizedBox(
                width: 40,
                height: 40,
                child: Icon(
                  Icons.keyboard_arrow_down,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
