import '../../models/app_settings.dart';
import '../../services/history_repository.dart';
import '../../services/buffer_state_store.dart';
import 'dart:async';
import '../../models/buffer_state.dart';
import '../../models/chat_message.dart';
import '../../models/notification_rule.dart';
import '../../services/notification_rule_store.dart';
import '../../services/notification_service.dart';
import 'session_context.dart';
import 'history_coordinator.dart';

class NotificationCoordinator extends SessionDomain {
  final HistoryCoordinator playback;
  final bool Function(String) isBlockedNick;
  Future<void> Function(String, ChatMessage)? notificationSink;
  NotificationCoordinator(super.context,
      {required this.playback, required this.isBlockedNick});
  AppSettings get _settings => context.settings();
  HistoryRepository get history => playback.history;
  BufferStateStore get buffers => playback.buffers;
  bool isLatestWindow(String target) => playback.isLatestWindow(target);
  final notificationRules = NotificationRuleStore();
  final Map<String, NotificationRule> rulesByTarget = {};
  Timer? _snoozeTimer;
  Future<void> reloadRules() async {
    final loaded = await notificationRules.forServer(server.id);
    if (disposed) return;
    rulesByTarget
      ..clear()
      ..addAll(loaded);
    _snoozeTimer?.cancel();
    final deadlines = rulesByTarget.values
        .map((r) => r.snoozedUntil)
        .whereType<DateTime>()
        .where((t) => t.isAfter(DateTime.now()))
        .toList()
      ..sort();
    if (deadlines.isNotEmpty && !disposed) {
      _snoozeTimer = Timer(deadlines.first.difference(DateTime.now()), () {
        if (!disposed) reloadRules();
      });
    }
    notifyListeners();
  }

  Future<void> saveNotificationRule(
      String target, NotificationRule rule) async {
    await notificationRules.save(server.id, target, rule);
    await reloadRules();
  }

  Future<void> markReadExplicit(String target) async {
    await history.markRead(server.id, target);
    readStates.remove(target.toLowerCase());
    state = state.copyWith(
        channels: state.channels
            .map((c) => c.name.toLowerCase() == target.toLowerCase()
                ? c.copyWith(unreadCount: 0, mentionCount: 0)
                : c)
            .toList());
    notifyListeners();
  }

  String? visibleTarget;
  bool atLatest = false;
  bool foreground = true;
  final Map<String, BufferState> readStates = {};
  void setViewport(String target,
      {required bool visible, required bool atLatest, bool foreground = true}) {
    visibleTarget = visible ? target.toLowerCase() : null;
    this.atLatest = atLatest && isLatestWindow(target);
    this.foreground = foreground;
    if (visible && atLatest && foreground) unawaited(markBufferRead(target));
  }

  Future<void> markBufferRead(String target) async {
    if (visibleTarget != target.toLowerCase() || !foreground || !atLatest) {
      return;
    }
    final messages = messagesFor(target)
        .where((m) => m.id != null && m.delivery != MessageDelivery.failed)
        .toList();
    if (messages.isEmpty) return;
    final current = readStates[target.toLowerCase()];
    if (current != null && current.includes(messages.last)) return;
    await buffers.markRead(server.id, target, messages.last);
    readStates[target.toLowerCase()] = await buffers.load(server.id, target);
    state = state.copyWith(
        channels: state.channels
            .map((c) => c.name.toLowerCase() == target.toLowerCase()
                ? c.copyWith(unreadCount: 0, mentionCount: 0)
                : c)
            .toList());
    notifyListeners();
  }

  Future<void> maybeNotify({
    required String target,
    required ChatMessage msg,
    required bool isPrivate,
  }) async {
    if (msg.isMe) return;
    if (isBlockedNick(msg.sender)) return;

    final activeTarget = state.activeTarget?.toLowerCase();
    final currentTarget = target.toLowerCase();

    if (activeTarget == currentTarget &&
        visibleTarget == currentTarget &&
        foreground &&
        atLatest) {
      return;
    }

    final rule = await notificationRules.load(server.id, target);
    final decision = rule.evaluate(msg.text, currentNick,
        globalKeywords: _settings.globalHighlightKeywords);
    if (!decision.notify) return;
    final isMention = decision.highlight;
    final shouldNotifyPrivate =
        isPrivate && _settings.privateMessageNotifications;
    final shouldNotifyMention = !isPrivate &&
        ((isMention && _settings.mentionNotifications) ||
            rule.mode == NotificationMode.allMessages);

    if (!shouldNotifyPrivate && !shouldNotifyMention) return;

    final title = isPrivate
        ? 'Private message from ${msg.sender}'
        : isMention
            ? 'Mention in $target'
            : 'Message in $target';
    final body = isPrivate ? msg.text : '${msg.sender}: ${msg.text}';

    if (notificationSink != null) {
      await notificationSink!(target, msg);
      return;
    }
    await NotificationService.instance.showMessageNotification(
      title: title,
      body: body,
      payload: '${server.id}|$target',
    );
  }

  void incrementUnread(String target, {bool mention = false}) {
    final channels = state.channels.map((c) {
      if (c.name.toLowerCase() == target.toLowerCase()) {
        return c.copyWith(
            unreadCount: c.unreadCount + 1,
            mentionCount: c.mentionCount + (mention ? 1 : 0));
      }
      return c;
    }).toList();

    state = state.copyWith(channels: channels);
    notifyListeners();
  }

  void dispose() {
    _snoozeTimer?.cancel();
    _snoozeTimer = null;
    readStates.clear();
  }
}
