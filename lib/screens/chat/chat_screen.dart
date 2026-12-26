import 'widgets/chat_buffer_details.dart';
import '../../widgets/scoped_builder.dart';
import 'widgets/chat_timeline.dart';
import '../../widgets/reply_preview.dart';
import '../../models/message_search_result.dart';
import '../../models/buffer_state.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import 'package:vittix_irc/core/irc_command_help.dart';
import 'package:vittix_irc/core/irc_socket_service.dart';
import 'package:vittix_irc/models/app_settings.dart';
import 'package:vittix_irc/models/chat_message.dart';
import 'package:vittix_irc/services/app_settings_service.dart';
import 'package:vittix_irc/services/share_intent_service.dart';
import 'package:vittix_irc/services/shared_file_queue_service.dart';
import 'package:vittix_irc/services/volume_key_service.dart';
import 'package:vittix_irc/state/irc_session_controller.dart';
import 'package:vittix_irc/state/upload_controller.dart';
import 'package:vittix_irc/screens/chat/upload_queue_screen.dart';
import 'package:vittix_irc/screens/server/whois_screen.dart';
import 'package:vittix_irc/utils/nick_color_helper.dart';
import 'package:vittix_irc/utils/url_helper.dart';
import 'package:vittix_irc/widgets/app_badge.dart';
import 'package:vittix_irc/widgets/message_input.dart';

class ChatScreen extends StatefulWidget {
  final IrcSessionController controller;
  final String channelName;
  final String? initialSharedText;
  final bool? compactMessages;

  const ChatScreen({
    super.key,
    required this.controller,
    required this.channelName,
    this.initialSharedText,
    this.compactMessages,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  final _scrollCtrl = ScrollController();
  final _timelineKey = GlobalKey();
  final Map<String, GlobalKey> _messageKeys = {};
  final _messageInputKey = GlobalKey<MessageInputState>();
  final Set<String> _selectedMessages = {};
  final _uploadController = UploadController();
  final _settingsService = AppSettingsService();
  AppSettings _settings = const AppSettings();
  bool _loadingOlder = false;
  double _oldMaxScrollExtent = 0;
  double _lastViewInsetBottom = 0;
  StreamSubscription<List<SharedMediaFile>>? _shareSub;
  StreamSubscription<String>? _volumeKeySub;
  Timer? _typingDoneTimer;
  Timer? _typingRefreshTimer;
  DateTime? _lastTypingSentAt;
  bool _showTypingIndicator = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _lastViewSlice = _viewSlice();
    widget.controller.addListener(_onControllerChanged);
    _restoreContinuity();
    _scrollCtrl.addListener(_onScroll);
    // Consuming shared files/text touches ScaffoldMessenger, which is not
    // allowed until after the first frame has built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _consumePendingSharedFiles();
      _consumePendingSharedText();
    });
    _shareSub = ShareIntentService.instance.sharedFiles.listen((_) {
      _consumePendingSharedFiles();
      _consumePendingSharedText();
    });

    _loadSettings();

    if (_isPrivateMessage) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widget.controller.requestWhois(_displayTarget);
      });
    }

    if (widget.initialSharedText != null &&
        widget.initialSharedText!.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _messageInputKey.currentState
            ?.insertSharedText(widget.initialSharedText!);
      });
    }

    // Rebuild only when the typing indicator's visibility flips (its state
    // auto-expires ~6s after the last TYPING event).
    _typingRefreshTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      final hasTyping =
          widget.controller.typingUsersFor(_displayTarget).isNotEmpty;
      if (hasTyping != _showTypingIndicator && mounted) {
        setState(() => _showTypingIndicator = hasTyping);
      }
    });
  }

  ChatMessage? _replyParent;
  bool _jumpingHighlight = false;
  BufferState? _openingBuffer;
  bool _restoringContinuity = true;
  bool _foreground = true;
  Future<void> _restoreContinuity() async {
    final saved = await widget.controller.buffers
        .load(widget.controller.server.id, _displayTarget);
    if (saved.draftReplyId != null) {
      _replyParent = await widget.controller.history.byId(saved.draftReplyId!);
    }
    await widget.controller.loadMessages(_displayTarget);
    while (mounted &&
        (saved.scrollId != null || saved.readTime != null) &&
        widget.controller.messagesFor(_displayTarget).isNotEmpty &&
        (saved.scrollId != null
            ? !widget.controller
                .messagesFor(_displayTarget)
                .any((m) => m.id == (saved.scrollBaseId ?? saved.scrollId))
            : widget.controller
                .messagesFor(_displayTarget)
                .first
                .time
                .isAfter(saved.readTime!)) &&
        widget.controller.hasMoreHistory(_displayTarget)) {
      await widget.controller.loadOlderMessages(_displayTarget);
    }
    if (!mounted) return;
    setState(() {
      _openingBuffer = saved;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      if (_scrollCtrl.hasClients) {
        final messages = widget.controller.messagesFor(_displayTarget);
        final unread = saved.readTime == null
            ? -1
            : messages.indexWhere((m) => !m.isMe && !saved.includes(m));
        _scrollCtrl.jumpTo((saved.scrollOffset ??
                (unread >= 0 ? 0.0 : _scrollCtrl.position.maxScrollExtent))
            .clamp(0.0, _scrollCtrl.position.maxScrollExtent));
        final highlightIndex = messages
            .indexWhere((m) => m.id == widget.controller.highlightedMessageId);
        if (widget.controller.highlightedMessageId != null &&
            highlightIndex >= 0) {
          await _restoreAnchor(messages, highlightIndex, 0);
          if (mounted) {
            _restoringContinuity = false;
            _updateReadViewport();
          }
          return;
        }
        final anchor = saved.scrollId == null
            ? unread
            : messages.indexWhere((m) => m.id == saved.scrollId);
        if (anchor >= 0) {
          await _restoreAnchor(messages, anchor, saved.scrollAnchorOffset ?? 0);
        }
      }
      if (!mounted) return;
      _restoringContinuity = false;
      _updateReadViewport();
    });
  }

  Future<void> _restoreAnchor(
      List<ChatMessage> messages, int index, double offset) async {
    for (var attempt = 0;
        attempt < 40 && mounted && _scrollCtrl.hasClients;
        attempt++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_scrollCtrl.hasClients) return;
      final box = _messageKeys[_messageKey(messages[index])]
          ?.currentContext
          ?.findRenderObject();
      final viewport = _timelineKey.currentContext?.findRenderObject();
      if (box is RenderBox && viewport is RenderBox && box.attached) {
        final delta = box.localToGlobal(Offset.zero).dy -
            viewport.localToGlobal(Offset.zero).dy -
            offset;
        _scrollCtrl.jumpTo((_scrollCtrl.offset + delta)
            .clamp(0.0, _scrollCtrl.position.maxScrollExtent));
        return;
      }
      final rendered = <int>[];
      for (var i = 0; i < messages.length; i++) {
        if (_messageKeys[_messageKey(messages[i])]?.currentContext != null) {
          rendered.add(i);
        }
      }
      if (rendered.isEmpty) continue;
      final mean = _scrollCtrl.position.viewportDimension /
          (rendered.length.clamp(1, 100));
      final nearest = index < rendered.first ? rendered.first : rendered.last;
      final next = (_scrollCtrl.offset + (index - nearest) * mean)
          .clamp(0.0, _scrollCtrl.position.maxScrollExtent);
      if (next == _scrollCtrl.offset) return;
      _scrollCtrl.jumpTo(next);
    }
  }

  void _updateReadViewport() {
    widget.controller.setViewport(_displayTarget,
        visible: mounted &&
            !_restoringContinuity &&
            (ModalRoute.of(context)?.isCurrent ?? true),
        atLatest: _isNearBottom,
        foreground: _foreground);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _updateReadViewport();
  }

  Object? _lastViewSlice;
  Object _viewSlice() => (
        widget.controller.messagesFor(_displayTarget),
        widget.controller.state.status,
        widget.controller.usersFor(_displayTarget),
        widget.controller.state.typingByTarget[_displayTarget.toLowerCase()],
        widget.controller.highlightedMessageId,
        widget.controller.state.highlightedMessageTime,
        widget.controller.isLoadingHistory(_displayTarget),
        widget.controller.hasMoreHistory(_displayTarget),
        _isPrivateMessage
            ? Object.hashAll(widget.controller.state.channels
                .where((c) => c.isPrivate)
                .map((c) => (c.name, c.unreadCount)))
            : null
      );
  void _onControllerChanged() {
    if (!mounted) return;
    final slice = _viewSlice();
    if (slice == _lastViewSlice) return;
    _lastViewSlice = slice;
    final retained =
        widget.controller.messagesFor(_displayTarget).map(_messageKey).toSet();
    _messageKeys.removeWhere((key, _) => !retained.contains(key));
    _selectedMessages.removeWhere((key) => !retained.contains(key));
    _updateReadViewport();
    setState(() {});
    final messages = widget.controller.messagesFor(_displayTarget);
    if (widget.controller.state.highlightedMessageTime != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _scrollToHighlightedMessage(messages);
      });
      return;
    }

    if (!_restoringContinuity && _isNearBottom && !_loadingOlder) {
      _scrollToBottom();
    }
  }

  Widget _buildPrivateTargetTabs() {
    final privateTargets = _privateTargets;
    if (privateTargets.length < 2) return const SizedBox.shrink();
    final activeTarget = _displayTarget.toLowerCase();
    final sortedTargets = [
      ...privateTargets.where((target) => target.toLowerCase() == activeTarget),
      ...privateTargets.where((target) => target.toLowerCase() != activeTarget),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      child: Container(
        height: 64,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                itemCount: sortedTargets.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (_, index) {
                  final target = sortedTargets[index];
                  final selected = target.toLowerCase() == activeTarget;
                  final color = NickColorHelper.forNick(context, target);
                  final unread = widget.controller.state.channels
                      .where((channel) =>
                          channel.name.toLowerCase() == target.toLowerCase())
                      .map((channel) => channel.unreadCount)
                      .fold<int>(0, (value, element) => element);

                  return ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 210),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () async => widget.controller.selectTarget(target),
                      child: AnimatedContainer(
                        duration: Duration(
                            milliseconds:
                                MediaQuery.disableAnimationsOf(context)
                                    ? 0
                                    : 180),
                        padding: const EdgeInsets.only(left: 10, right: 4),
                        decoration: BoxDecoration(
                          color: selected
                              ? Theme.of(context).colorScheme.primaryContainer
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                          border: Border(
                            bottom: BorderSide(
                              color: selected
                                  ? Theme.of(context).colorScheme.primary
                                  : Colors.transparent,
                              width: 2.5,
                            ),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 22,
                              height: 22,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: color.withValues(alpha: 0.14),
                                shape: BoxShape.circle,
                              ),
                              child: Text(
                                target.isEmpty ? '?' : target[0].toUpperCase(),
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: color,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                target,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                softWrap: false,
                                style: TextStyle(
                                  fontWeight: selected
                                      ? FontWeight.w800
                                      : FontWeight.w700,
                                  color: selected
                                      ? Theme.of(context)
                                          .colorScheme
                                          .onPrimaryContainer
                                      : Theme.of(context).colorScheme.onSurface,
                                ),
                              ),
                            ),
                            if (unread > 0) ...[
                              const SizedBox(width: 8),
                              AppBadge(
                                label: unread.toString(),
                                backgroundColor: selected
                                    ? Theme.of(context).colorScheme.error
                                    : Theme.of(context).colorScheme.primary,
                              ),
                            ],
                            const SizedBox(width: 2),
                            InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () async {
                                await widget.controller
                                    .closePrivateTarget(target);
                              },
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: Icon(
                                  Icons.close,
                                  size: 15,
                                  color: selected
                                      ? Theme.of(context)
                                          .colorScheme
                                          .onPrimaryContainer
                                      : Theme.of(context)
                                          .colorScheme
                                          .onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                      .animate()
                      .fadeIn(
                          duration: Duration(
                              milliseconds:
                                  MediaQuery.disableAnimationsOf(context)
                                      ? 0
                                      : 160))
                      .slideY(
                        begin: 0.08,
                        end: 0,
                        duration: Duration(
                            milliseconds:
                                MediaQuery.disableAnimationsOf(context)
                                    ? 0
                                    : 160),
                        curve: Curves.easeOut,
                      );
                },
              ),
            ),
            PopupMenuButton<String>(
              tooltip: 'Private chats',
              icon: const Icon(Icons.more_horiz),
              onSelected: (target) async {
                if (target == '__close_active__') {
                  await widget.controller.closePrivateTarget(_displayTarget);
                  return;
                }

                await widget.controller.selectTarget(target);
              },
              itemBuilder: (_) => [
                for (final target in sortedTargets)
                  PopupMenuItem<String>(
                    value: target,
                    child: Row(
                      children: [
                        Icon(
                          Icons.chat_bubble_outline,
                          size: 18,
                          color: NickColorHelper.forNick(context, target),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            target,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (widget.controller.state.channels
                                .where((channel) =>
                                    channel.name.toLowerCase() ==
                                    target.toLowerCase())
                                .map((channel) => channel.unreadCount)
                                .fold<int>(0, (value, element) => element) >
                            0)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.primary,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              widget.controller.state.channels
                                  .where((channel) =>
                                      channel.name.toLowerCase() ==
                                      target.toLowerCase())
                                  .map((channel) => channel.unreadCount)
                                  .fold<int>(0, (value, element) => element)
                                  .toString(),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                color: Theme.of(context).colorScheme.onPrimary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                const PopupMenuDivider(),
                PopupMenuItem<String>(
                  value: '__close_active__',
                  child: Row(
                    children: [
                      Icon(
                        Icons.close,
                        size: 18,
                        color: Theme.of(context).colorScheme.error,
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Close active PM',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                if (sortedTargets.isEmpty)
                  const PopupMenuItem<String>(
                    enabled: false,
                    child: Text('No private chats'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _onScroll() async {
    if (!_scrollCtrl.hasClients) return;

    if (mounted) {
      setState(() {});
    }

    if (_restoringContinuity) return;
    _updateReadViewport();
    final messages = widget.controller.messagesFor(_displayTarget);
    if (messages.isNotEmpty) {
      unawaited(widget.controller.buffers.saveScroll(
          widget.controller.server.id,
          _displayTarget,
          _visibleAnchor(messages)?.$1,
          _scrollCtrl.offset,
          baseId: messages.first.id,
          anchorOffset: _visibleAnchor(messages)?.$2));
    }
    if (_loadingOlder) return;

    if (_scrollCtrl.position.pixels <= 80) {
      _loadingOlder = true;
      _oldMaxScrollExtent = _scrollCtrl.position.maxScrollExtent;

      await widget.controller.loadOlderMessages(_displayTarget);

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_scrollCtrl.hasClients) return;

        final newMax = _scrollCtrl.position.maxScrollExtent;
        final diff = newMax - _oldMaxScrollExtent;

        _scrollCtrl.jumpTo(_scrollCtrl.position.pixels + diff);
        _loadingOlder = false;
      });
    }
  }

  Future<void> _loadSettings() async {
    final settings = await _settingsService.getSettings();

    if (!mounted) return;

    setState(() {
      _settings = settings;
    });

    await _configureVolumeKeys();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollCtrl.hasClients) return;

      if (MediaQuery.disableAnimationsOf(context)) {
        _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
        return;
      }
      _scrollCtrl.animateTo(
        _scrollCtrl.position.maxScrollExtent,
        duration: Duration(
            milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 250),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _goToBottom() async {
    if (!widget.controller.isLatestWindow(_displayTarget)) {
      await widget.controller.returnToLatest(_displayTarget);
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!mounted || !_scrollCtrl.hasClients) return;

    if (MediaQuery.disableAnimationsOf(context)) {
      _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
      return;
    }
    _scrollCtrl.animateTo(
      _scrollCtrl.position.maxScrollExtent,
      duration: Duration(
          milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 250),
      curve: Curves.easeOut,
    );
  }

  bool get _isNearBottom {
    if (!widget.controller.isLatestWindow(_displayTarget)) return false;
    if (!_scrollCtrl.hasClients) return true;
    final position = _scrollCtrl.position;
    return (position.maxScrollExtent - position.pixels) <= 80;
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted) return;

    final view = View.of(context);
    final newBottomInset = view.viewInsets.bottom / view.devicePixelRatio;
    final keyboardOpened =
        newBottomInset > _lastViewInsetBottom && newBottomInset > 0;

    _lastViewInsetBottom = newBottomInset;

    if (keyboardOpened && _isNearBottom) {
      _scrollToBottom();
    }
  }

  Future<void> _configureVolumeKeys() async {
    await VolumeKeyService.instance.setEnabled(true);

    await _volumeKeySub?.cancel();
    _volumeKeySub = null;

    _volumeKeySub = VolumeKeyService.instance.events.listen((event) {
      if (!mounted) return;

      if (event == 'volume_up') {
        if (_settings.volumeKeysAdjustChatFont) {
          _changeChatFontSize(1);
        } else {
          _messageInputKey.currentState?.previousHistory();
        }
      } else if (event == 'volume_down') {
        if (_settings.volumeKeysAdjustChatFont) {
          _changeChatFontSize(-1);
        } else {
          _messageInputKey.currentState?.nextHistory();
        }
      }
    });
  }

  double _clampChatFontSize(double size) {
    return size
        .clamp(
          AppSettings.minChatFontSize,
          AppSettings.maxChatFontSize,
        )
        .toDouble();
  }

  Future<void> _changeChatFontSize(double delta) async {
    final nextSize = _clampChatFontSize(_settings.chatFontSize + delta);
    if (nextSize == _settings.chatFontSize) return;

    final updated = _settings.copyWith(chatFontSize: nextSize);

    setState(() {
      _settings = updated;
    });

    await _settingsService.saveSettings(updated);

    if (!mounted) return;

    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Chat text size ${nextSize.toStringAsFixed(0)} pt'),
        duration: const Duration(milliseconds: 900),
      ),
    );
  }

  void _consumePendingSharedFiles() {
    final files = SharedFileQueueService.instance.consumePendingFiles();

    if (files.isEmpty) return;

    _uploadController.addFiles(files);

    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('${files.length} file(s) added to upload queue'),
      ),
    );
  }

  void _consumePendingSharedText() {
    final texts = SharedFileQueueService.instance.consumePendingText();

    if (texts.isEmpty) return;

    final input = _messageInputKey.currentState;
    if (input == null) return;

    for (final text in texts) {
      input.insertSharedText(text);
    }

    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('${texts.length} shared text item(s) added to composer'),
      ),
    );
  }

  void _openUploadQueue() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => UploadQueueScreen(
          controller: _uploadController,
        ),
      ),
    );
  }

  String _selectionKey(ChatMessage message) {
    return '${message.sender}_${message.target}_${message.time.toIso8601String()}_${message.text.hashCode}';
  }

  void _toggleMessageSelection(ChatMessage message) {
    final key = _selectionKey(message);
    setState(() {
      if (!_selectedMessages.add(key)) {
        _selectedMessages.remove(key);
      }
    });
  }

  @override
  void dispose() {
    widget.controller
        .setViewport(_displayTarget, visible: false, atLatest: false);
    VolumeKeyService.instance.setEnabled(false);
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(_onControllerChanged);
    _scrollCtrl.removeListener(_onScroll);
    _shareSub?.cancel();
    _volumeKeySub?.cancel();
    _typingDoneTimer?.cancel();
    _typingRefreshTimer?.cancel();
    _scrollCtrl.dispose();
    _messageKeys.clear();
    _uploadController.dispose();
    super.dispose();
  }

  String _messageKey(ChatMessage message) {
    return message.localId ??
        message.id?.toString() ??
        message.serverMsgId ??
        '${message.sender}_${message.target}_${message.time.toIso8601String()}_${message.text.hashCode}';
  }

  (int?, double)? _visibleAnchor(List<ChatMessage> messages) {
    final viewport = _timelineKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox) return null;
    final top = viewport.localToGlobal(Offset.zero).dy;
    for (final message in messages) {
      final box = _messageKeys[_messageKey(message)]
          ?.currentContext
          ?.findRenderObject();
      if (box is RenderBox &&
          box.attached &&
          box.localToGlobal(Offset.zero).dy + box.size.height > top) {
        return (message.id, box.localToGlobal(Offset.zero).dy - top);
      }
    }
    return null;
  }

  Future<void> _scrollToHighlightedMessage(List<ChatMessage> messages) async {
    if (_jumpingHighlight || _restoringContinuity) return;
    final id = widget.controller.highlightedMessageId;
    final time = widget.controller.state.highlightedMessageTime;
    final index = messages.indexWhere((m) => id != null
        ? m.id == id
        : time != null && m.time.isAtSameMomentAs(time));
    if (index < 0) return;
    _jumpingHighlight = true;
    await _restoreAnchor(messages, index, 0);
    _jumpingHighlight = false;
  }

  IrcConnectionStatus get status => widget.controller.state.status;
  String get _displayTarget => widget.channelName;

  List<ChatMessage> get messages {
    final targets = <String>{
      widget.channelName.trim().toLowerCase(),
      _displayTarget.trim().toLowerCase(),
    };

    final merged = <ChatMessage>[];
    final seen = <String>{};

    for (final target in targets) {
      for (final message in widget.controller.messagesFor(target)) {
        final key =
            '${message.sender}|${message.target.trim().toLowerCase()}|${message.time.toIso8601String()}|${message.text}|${message.type.name}|${message.isMe}|${message.isSystem}';
        if (seen.add(key)) {
          merged.add(message);
        }
      }
    }

    merged.sort((a, b) => a.time.compareTo(b.time));
    return merged;
  }

  Future<void> _reconnect() async {
    await widget.controller.addSystemMessage(
      _displayTarget,
      'Reconnecting...',
    );

    try {
      await widget.controller.irc.connect(widget.controller.server);

      await widget.controller.addSystemMessage(
        _displayTarget,
        'Reconnected',
      );
    } catch (e) {
      await widget.controller.addSystemMessage(
        _displayTarget,
        'Reconnect failed: $e',
      );
    }
  }

  Future<SendResult> _sendMessage(String text) async {
    _sendTypingDone();
    final parent = _replyParent;
    final result = parent == null
        ? await widget.controller.sendMessage(_displayTarget, text)
        : await widget.controller.sendReply(_displayTarget, text, parent);
    if (result.isSent && mounted && identical(_replyParent, parent)) {
      setState(() => _replyParent = null);
      await widget.controller.buffers
          .saveReplyDraft(widget.controller.server.id, _displayTarget, null);
    }
    return result;
  }

  void _onInputTextChanged(String text) {
    if (text.trim().isEmpty) {
      _sendTypingDone();
      return;
    }

    final now = DateTime.now();
    final last = _lastTypingSentAt;
    if (last == null || now.difference(last).inSeconds >= 3) {
      _lastTypingSentAt = now;
      widget.controller.irc.sendTyping(_displayTarget, true);
    }

    _typingDoneTimer?.cancel();
    _typingDoneTimer = Timer(const Duration(seconds: 6), _sendTypingDone);
  }

  void _sendTypingDone() {
    _typingDoneTimer?.cancel();
    _typingDoneTimer = null;
    _lastTypingSentAt = null;
    widget.controller.irc.sendTyping(_displayTarget, false);
  }

  Widget _buildTypingIndicator() {
    final users = widget.controller.typingUsersFor(_displayTarget);
    if (users.isEmpty) return const SizedBox.shrink();

    final shown = users.take(2).toList();
    final text = shown.length == 1
        ? '${shown.first} is typing…'
        : '${shown.join(' and ')} are typing…';

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
              fontStyle: FontStyle.italic,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
      ),
    );
  }

  bool get _isPrivateMessage => !_displayTarget.startsWith('#');

  List<String> get _privateTargets {
    return widget.controller.state.channels
        .where((channel) => channel.isPrivate)
        .map((channel) => channel.name)
        .toList();
  }

  Future<void> _switchPrivateTarget(int direction) async {
    if (!_isPrivateMessage) return;

    final privateTargets = _privateTargets;
    if (privateTargets.length < 2) return;

    final currentIndex = privateTargets.indexWhere(
      (target) => target.toLowerCase() == _displayTarget.toLowerCase(),
    );
    if (currentIndex == -1) return;

    final nextIndex = currentIndex + direction;
    if (nextIndex < 0 || nextIndex >= privateTargets.length) return;

    await widget.controller.selectTarget(privateTargets[nextIndex]);
  }

  Future<void> _handleHorizontalSwipe(DragEndDetails details) async {
    final velocity = details.primaryVelocity;
    if (velocity == null || velocity.abs() < 250) return;

    if (velocity < 0) {
      await _switchPrivateTarget(1);
      return;
    }

    await _switchPrivateTarget(-1);
  }

  Widget _buildUsersDrawer() => ScopedBuilder(
      source: widget.controller,
      select: () => (
            widget.controller.usersFor(_displayTarget),
            widget.controller.whoisFor(_displayTarget),
            widget.controller.messagesFor(_displayTarget),
            widget.controller.state.friendOnlineStatus,
            Object.hashAll(widget.controller.friendNicks)
          ),
      builder: (context, _) => ChatBufferDetails(
          controller: widget.controller,
          target: _displayTarget,
          onUserActions: _showUserActions,
          onClear: _confirmClearChatHistory));

  Future<void> _confirmClearChatHistory(String target) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Clear chat history?'),
          content: Text(
            'This will delete local message history for $target. This cannot be undone.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton.tonal(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Clear'),
            ),
          ],
        );
      },
    );

    if (confirmed != true) return;

    await widget.controller.clearMessages(target);
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Cleared chat history for $target')),
    );
  }

  String _cleanNick(String user) {
    return user
        .replaceAll('@', '')
        .replaceAll('+', '')
        .replaceAll('%', '')
        .replaceAll('&', '')
        .replaceAll('~', '')
        .trim();
  }

  void _showUserActions(String rawUser) {
    final nick = _cleanNick(rawUser);

    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (_) {
        return SafeArea(
          child: Wrap(
            children: [
              ListTile(
                leading: const Icon(Icons.info_outline),
                title: const Text('WHOIS'),
                subtitle: Text(nick),
                onTap: () {
                  Navigator.pop(context);
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => WhoisScreen(
                        controller: widget.controller,
                        nick: nick,
                      ),
                    ),
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.chat_bubble_outline),
                title: const Text('Private Message'),
                subtitle: Text('Open chat with $nick'),
                onTap: () async {
                  Navigator.pop(context);
                  await widget.controller.openTarget(
                    nick,
                    isPrivate: true,
                  );
                },
              ),
              if (_displayTarget.startsWith('#'))
                ListTile(
                  leading: const Icon(Icons.person_add),
                  title: const Text('Invite to Channel'),
                  subtitle: Text('Invite $nick to $_displayTarget'),
                  onTap: () async {
                    Navigator.pop(context);

                    await widget.controller.handleCommand(
                      _displayTarget,
                      '/invite $nick $_displayTarget',
                    );
                  },
                ),
              if (_displayTarget.startsWith('#')) ...[
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.logout),
                  title: const Text('Kick'),
                  subtitle: Text('Kick $nick from $_displayTarget'),
                  onTap: () async {
                    Navigator.pop(context);
                    await widget.controller.handleCommand(
                      _displayTarget,
                      '/kick $nick Kicked',
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.block),
                  title: const Text('Ban'),
                  subtitle: Text('Ban $nick from $_displayTarget'),
                  onTap: () async {
                    Navigator.pop(context);
                    await widget.controller.handleCommand(
                      _displayTarget,
                      '/ban $nick',
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.admin_panel_settings),
                  title: const Text('Op'),
                  subtitle: Text('Give operator to $nick'),
                  onTap: () async {
                    Navigator.pop(context);
                    await widget.controller.handleCommand(
                      _displayTarget,
                      '/op $nick',
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.remove_moderator),
                  title: const Text('Deop'),
                  subtitle: Text('Remove operator from $nick'),
                  onTap: () async {
                    Navigator.pop(context);
                    await widget.controller.handleCommand(
                      _displayTarget,
                      '/deop $nick',
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.record_voice_over),
                  title: const Text('Voice'),
                  subtitle: Text('Give voice to $nick'),
                  onTap: () async {
                    Navigator.pop(context);
                    await widget.controller.handleCommand(
                      _displayTarget,
                      '/voice $nick',
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.voice_over_off),
                  title: const Text('Devoice'),
                  subtitle: Text('Remove voice from $nick'),
                  onTap: () async {
                    Navigator.pop(context);
                    await widget.controller.handleCommand(
                      _displayTarget,
                      '/devoice $nick',
                    );
                  },
                ),
              ],
              ListTile(
                leading: const Icon(Icons.alternate_email),
                title: const Text('Mention'),
                subtitle: Text('$nick:'),
                onTap: () {
                  Navigator.pop(context);
                  widget.controller.addSystemMessage(
                    _displayTarget,
                    'Mention copied: $nick:',
                  );
                  Clipboard.setData(
                    ClipboardData(text: '$nick: '),
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.copy),
                title: const Text('Copy Nick'),
                subtitle: Text(nick),
                onTap: () {
                  Navigator.pop(context);
                  Clipboard.setData(
                    ClipboardData(text: nick),
                  );
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Copied $nick'),
                    ),
                  );
                },
              ),
              ListTile(
                leading: Icon(
                  widget.controller.isBlockedNick(nick)
                      ? Icons.volume_up
                      : Icons.block,
                ),
                title: Text(
                  widget.controller.isBlockedNick(nick) ? 'Unblock' : 'Block',
                ),
                subtitle: Text(
                  widget.controller.isBlockedNick(nick)
                      ? 'Allow messages from $nick again'
                      : 'Ignore messages from $nick\nExamples: $nick, $nick!*@*, ${nick.split('!').first}*',
                ),
                onTap: () async {
                  final wasBlocked = widget.controller.isBlockedNick(nick);
                  Navigator.pop(context);
                  if (wasBlocked) {
                    await widget.controller.unblockNick(nick);
                  } else {
                    await widget.controller.blockNick(nick);
                  }

                  if (!mounted) return;

                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                          wasBlocked ? 'Unblocked $nick' : 'Blocked $nick'),
                    ),
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _showMessageActions(ChatMessage original) async {
    final message = await widget.controller.history
            .resolve(widget.controller.server.id, original) ??
        original;
    final saved = message.id == null
        ? false
        : await widget.controller.history.bookmarked(message.id!);
    if (!mounted) return;
    final text = message.text;
    final urls = UrlHelper.extractUrls(text);

    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (_) {
        return SafeArea(
          child: Wrap(
            children: [
              ListTile(
                  leading: const Icon(Icons.reply),
                  title: const Text('Reply'),
                  onTap: () {
                    Navigator.pop(context);
                    setState(() => _replyParent = message);
                    widget.controller.buffers.saveReplyDraft(
                        widget.controller.server.id,
                        _displayTarget,
                        message.id);
                  }),
              if (message.id != null)
                ListTile(
                    leading: Icon(saved
                        ? Icons.bookmark_remove
                        : Icons.bookmark_add_outlined),
                    title: Text(saved ? 'Remove bookmark' : 'Bookmark message'),
                    onTap: () async {
                      Navigator.pop(context);
                      await widget.controller.history
                          .setBookmark(message.id!, !saved);
                      widget.controller.notifyListeners();
                    }),
              ListTile(
                leading: const Icon(Icons.copy),
                title: const Text('Copy Message'),
                onTap: () {
                  Navigator.pop(context);
                  Clipboard.setData(ClipboardData(text: text));

                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Message copied')),
                  );
                },
              ),
              for (final url in urls)
                ListTile(
                  leading: const Icon(Icons.link),
                  title: Text(
                    url,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: const Text('Copy link'),
                  onTap: () {
                    Navigator.pop(context);
                    Clipboard.setData(ClipboardData(text: url));

                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Link copied')),
                    );
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final keyboardInset = MediaQuery.of(context).viewInsets.bottom;
    final users = widget.controller.usersFor(_displayTarget);
    final allMessages = widget.controller.messagesFor(_displayTarget);
    final messages = allMessages;
    final loadingHistory = widget.controller.isLoadingHistory(_displayTarget);
    final hasMoreHistory = widget.controller.hasMoreHistory(_displayTarget);

    return Scaffold(
      endDrawer: Drawer(
        child: _buildUsersDrawer(),
      ),
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragEnd: _isPrivateMessage ? _handleHorizontalSwipe : null,
        child: Stack(
          children: [
            Column(
              children: [
                if (_isPrivateMessage) _buildPrivateTargetTabs(),
                if (loadingHistory || !hasMoreHistory)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Center(
                      child: loadingHistory
                          ? const CircularProgressIndicator()
                          : Text(
                              'Start of history',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                    ),
                  )
                else
                  const SizedBox(height: 8),
                Expanded(
                    child: ScopedBuilder(
                  source: widget.controller,
                  select: () => (
                    widget.controller.messagesFor(_displayTarget),
                    widget.controller.highlightedMessageId,
                    widget.controller.state.highlightedMessageTime
                  ),
                  configuration: (
                    _settings,
                    widget.compactMessages,
                    _openingBuffer,
                    keyboardInset,
                    Object.hashAllUnordered(_selectedMessages)
                  ),
                  builder: (context, value) => ChatTimeline(
                    messages: value.$1,
                    scrollController: _scrollCtrl,
                    timelineKey: _timelineKey,
                    keyboardInset: keyboardInset,
                    openingBuffer: _openingBuffer,
                    settings: _settings,
                    isPrivate: _isPrivateMessage,
                    compact:
                        widget.compactMessages ?? _settings.compactMessages,
                    highlightedId: value.$2,
                    highlightedTime: value.$3,
                    selected: Set.unmodifiable(_selectedMessages),
                    target: _displayTarget,
                    messageKey: _messageKey,
                    rowKey: (msg) => _messageKeys.putIfAbsent(
                        _messageKey(msg), () => GlobalKey()),
                    onMessageActions: (msg) {
                      _toggleMessageSelection(msg);
                      _showMessageActions(msg);
                    },
                    onRetry: (msg) => _messageInputKey.currentState
                        ?.insertSharedText(msg.text),
                    onSenderTap: _showUserActions,
                    replyPreview: (msg) => msg.replyTo == null
                        ? null
                        : ReplyPreview(
                            server: widget.controller.server.id,
                            target: _displayTarget,
                            parentId: msg.replyTo!,
                            onOpen: (parent) => widget.controller
                                .openSearchResult(MessageSearchResult(
                                    serverId: widget.controller.server.id,
                                    target: _displayTarget,
                                    message: parent))),
                  ),
                )),
                const Divider(height: 1),
                _buildTypingIndicator(),
                if (!widget.controller.irc.isRegistered)
                  TextButton.icon(
                      onPressed: _reconnect,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Reconnect')),
                if (_replyParent != null)
                  ListTile(
                      leading: const Icon(Icons.reply),
                      title: Text('Replying to ${_replyParent!.sender}'),
                      subtitle: Text(_replyParent!.text,
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      trailing: IconButton(
                          tooltip: 'Cancel reply',
                          icon: const Icon(Icons.close),
                          onPressed: () {
                            setState(() => _replyParent = null);
                            widget.controller.buffers.saveReplyDraft(
                                widget.controller.server.id,
                                _displayTarget,
                                null);
                          })),
                MessageInput(
                  draftStore: widget.controller.buffers,
                  serverId: widget.controller.server.id,
                  target: _displayTarget,
                  pausedReason: widget.controller.irc.isRegistered
                      ? null
                      : '${widget.controller.statusText} · sending paused',
                  key: _messageInputKey,
                  hintText: 'Message $_displayTarget',
                  commandSuggestions:
                      ircCommandHelpList.map((e) => e.command).toList(),
                  nickSuggestions: users
                      .map((u) => u.replaceAll('@', '').replaceAll('+', ''))
                      .toList(),
                  uploadController: _uploadController,
                  onOpenUploadQueue: _openUploadQueue,
                  onTextChanged: _onInputTextChanged,
                  onSend: _sendMessage,
                )
              ],
            ),
            if (_scrollCtrl.hasClients && !_isNearBottom && messages.isNotEmpty)
              Positioned(
                right: 16,
                bottom: status == IrcConnectionStatus.connected
                    ? 88 + MediaQuery.of(context).padding.bottom
                    : 24 + MediaQuery.of(context).padding.bottom,
                child: AnimatedScale(
                  scale: 1,
                  duration: Duration(
                      milliseconds:
                          MediaQuery.disableAnimationsOf(context) ? 0 : 180),
                  curve: Curves.easeOut,
                  child: FloatingActionButton.small(
                    heroTag: 'go_to_bottom_$_displayTarget',
                    onPressed: _goToBottom,
                    tooltip: 'Go to bottom',
                    child: const Icon(Icons.arrow_downward),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
