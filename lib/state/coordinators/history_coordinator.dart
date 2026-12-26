import 'dart:async';
import '../../core/irc_parser.dart';
import '../../models/chat_message.dart';
import '../../models/message_search_result.dart';
import '../../models/buffer_state.dart';
import 'session_context.dart';
import '../../core/batch_registry.dart';
import '../../services/buffer_state_store.dart';
import '../../services/history_repository.dart';
import 'message_window_policy.dart';

class HistoryCoordinator extends SessionDomain {
  final history = HistoryRepository();
  final batches = BatchRegistry();
  final buffers = BufferStateStore();
  final MessageWindowPolicy windows;
  final Future<void> Function(String, {bool isPrivate}) openTarget;
  final ChatMessage? Function(String, ChatMessage) matchEcho;
  final Map<String, MessageCursor?> _historyCursors = {};
  HistoryCoordinator(super.context,
      {required this.openTarget,
      required this.matchEcho,
      required this.windows});
  String _normalizeTarget(String target) => target.trim();
  static int compareMessages(ChatMessage a, ChatMessage b) {
    final order = a.time.compareTo(b.time);
    return order == 0 ? (a.id ?? 0).compareTo(b.id ?? 0) : order;
  }

  List<ChatMessage> mergeMessages(List<ChatMessage> messages) {
    final merged = <ChatMessage>[];
    for (final message in messages) {
      final index = merged.indexWhere((m) =>
          (message.serverMsgId != null &&
              m.serverMsgId == message.serverMsgId) ||
          (message.localId != null && m.localId == message.localId) ||
          (message.id != null && m.id == message.id) ||
          ((message.id == null || m.id == null) &&
              m.time == message.time &&
              m.sender == message.sender &&
              m.text == message.text &&
              m.type == message.type));
      if (index < 0) {
        merged.add(message);
      } else if (merged[index].id == null && message.id != null) {
        merged[index] = message;
      }
    }
    return merged..sort(compareMessages);
  }

  Future<bool> acceptIncoming(String target, ChatMessage message,
      {bool backfill = false}) async {
    final key = target.toLowerCase();
    final echo = backfill ? null : matchEcho(target, message);
    final incoming = echo == null
        ? message
        : echo.withDelivery(MessageDelivery.confirmed,
            serverMsgId: message.serverMsgId, account: message.account);
    final stored = await storage.storeIncoming(server.id, target, incoming);
    if (disposed) return false;
    final map = Map<String, List<ChatMessage>>.from(state.messagesByTarget);
    final list = List<ChatMessage>.from(map[key] ?? []);
    final index = list.indexWhere((m) =>
        (stored.$1.id != null && m.id == stored.$1.id) ||
        (stored.$1.localId != null && m.localId == stored.$1.localId) ||
        (stored.$1.serverMsgId != null &&
            m.serverMsgId == stored.$1.serverMsgId));
    if (index < 0) {
      list.add(stored.$1);
    } else {
      list[index] = stored.$1;
    }
    map[key] = list..sort(compareMessages);
    state = state.copyWith(messagesByTarget: map);
    notifyListeners();
    return stored.$2 && echo == null;
  }

  Future<void> requestHistoryBackfill(String target) async {
    final normalizedTarget = _normalizeTarget(target);
    if (normalizedTarget.isEmpty) return;

    final last = await storage.getLastMessageTime(
      serverId: server.id,
      target: normalizedTarget,
    );

    final from = last ?? DateTime.now().subtract(const Duration(hours: 24));
    final fromParam = IrcParser.formatChathistoryTimestamp(from);

    await irc.sendRaw('CHATHISTORY AFTER $normalizedTarget $fromParam 100');
  }

  Future<void> loadMessages(String target) async {
    final normalizedTarget = _normalizeTarget(target);
    final key = normalizedTarget.toLowerCase();
    final messages = await storage.getMessagesPage(
      serverId: server.id,
      target: normalizedTarget,
      limit: 50,
    );

    final messagesMap = Map<String, List<ChatMessage>>.from(
      state.messagesByTarget,
    );
    final hasMoreMap = Map<String, bool>.from(
      state.hasMoreHistoryByTarget,
    );
    final existing = List<ChatMessage>.from(messagesMap[key] ?? const []);
    if (messages.isNotEmpty && !_historyCursors.containsKey(key)) {
      _historyCursors[key] = MessageCursor.from(messages.first);
    }

    final merged = mergeMessages([...messages, ...existing]);

    messagesMap[key] = merged;
    hasMoreMap[key] = messages.length == 50;

    state = state.copyWith(
      messagesByTarget: messagesMap,
      hasMoreHistoryByTarget: hasMoreMap,
    );
    notifyListeners();
  }

  Future<void> loadOlderMessages(String target) async {
    final key = target.toLowerCase();

    final isLoading = state.loadingHistoryByTarget[key] ?? false;
    final hasMore = state.hasMoreHistoryByTarget[key] ?? true;

    if (isLoading || !hasMore) return;

    final loadingMap = Map<String, bool>.from(state.loadingHistoryByTarget);
    loadingMap[key] = true;

    state = state.copyWith(loadingHistoryByTarget: loadingMap);
    notifyListeners();

    final loaded = messagesFor(target);
    final cursor = loaded.isEmpty
        ? _historyCursors[key]
        : MessageCursor.from(loaded.first);
    windows.keepOldest.add(key);
    windows.anchors.remove(key);

    final olderMessages = await storage.getMessagesPage(
      serverId: server.id,
      target: target,
      before: cursor,
      limit: 50,
    );

    final messagesMap = Map<String, List<ChatMessage>>.from(
      state.messagesByTarget,
    );
    final existing = List<ChatMessage>.from(messagesMap[key] ?? const []);
    messagesMap[key] = mergeMessages([...olderMessages, ...existing]);

    final hasMoreMap = Map<String, bool>.from(state.hasMoreHistoryByTarget);

    if (olderMessages.isNotEmpty) {
      _historyCursors[key] = MessageCursor.from(olderMessages.first);
    }
    hasMoreMap[key] = olderMessages.length == 50;
    loadingMap[key] = false;

    state = state.copyWith(
      messagesByTarget: messagesMap,
      hasMoreHistoryByTarget: hasMoreMap,
      loadingHistoryByTarget: loadingMap,
    );
    notifyListeners();
  }

  Future<void> clearMessages(String target) async {
    final normalizedTarget = _normalizeTarget(target);
    final key = normalizedTarget.toLowerCase();

    await storage.clearMessages(
      serverId: server.id,
      target: normalizedTarget,
    );

    final messagesMap = Map<String, List<ChatMessage>>.from(
      state.messagesByTarget,
    );
    final hasMoreMap = Map<String, bool>.from(
      state.hasMoreHistoryByTarget,
    );
    final loadingMap = Map<String, bool>.from(
      state.loadingHistoryByTarget,
    );

    messagesMap[key] = const [];
    hasMoreMap[key] = false;
    _historyCursors.remove(key);
    loadingMap[key] = false;

    state = state.copyWith(
      messagesByTarget: messagesMap,
      hasMoreHistoryByTarget: hasMoreMap,
      loadingHistoryByTarget: loadingMap,
    );

    notifyListeners();
  }

  bool isLoadingHistory(String target) {
    return state.loadingHistoryByTarget[target.toLowerCase()] ?? false;
  }

  bool hasMoreHistory(String target) {
    return state.hasMoreHistoryByTarget[target.toLowerCase()] ?? false;
  }

  Future<void> openSearchResult(MessageSearchResult result) async {
    await openTarget(result.target,
        isPrivate:
            !result.target.startsWith('#') && !result.target.startsWith('&'));
    final window =
        await history.around(server.id, result.target, result.message);
    if (window.isNotEmpty) {
      final key = result.target.toLowerCase();
      windows.keepOldest.add(key);
      if (result.message.id != null) windows.anchors[key] = result.message.id!;
      final map = Map<String, List<ChatMessage>>.from(state.messagesByTarget);
      map[result.target.toLowerCase()] = window;
      _historyCursors[result.target.toLowerCase()] =
          MessageCursor.from(window.first);
      state = state.copyWith(messagesByTarget: map, hasMoreHistoryByTarget: {
        ...state.hasMoreHistoryByTarget,
        result.target.toLowerCase(): true
      });
    }
    state = state.copyWith(highlightedMessageTime: result.message.time);
    final latest = await storage.getMessagesPage(
        serverId: server.id, target: result.target, limit: 1);
    if (window.isNotEmpty &&
        latest.isNotEmpty &&
        window.last.id != latest.last.id) {
      _contextWindows.add(result.target.toLowerCase());
    } else {
      _contextWindows.remove(result.target.toLowerCase());
    }
    highlightedMessageId = result.message.id;
    notifyListeners();
  }

  int? highlightedMessageId;
  Set<String> get _contextWindows => windows.contextWindows;
  bool isLatestWindow(String target) =>
      !_contextWindows.contains(target.toLowerCase());
  Future<void> returnToLatest(String target) async {
    final key = target.toLowerCase();
    _contextWindows.remove(key);
    windows.keepOldest.remove(key);
    windows.anchors.remove(key);
    _historyCursors.remove(key);
    state = state.copyWith(
        messagesByTarget: {...state.messagesByTarget, key: []},
        clearHighlight: true);
    highlightedMessageId = null;
    await loadMessages(target);
  }

  void clearHighlightedMessage() {
    highlightedMessageId = null;
    state = state.copyWith(clearHighlight: true);
    notifyListeners();
  }

  bool isBackfill(String line) =>
      batches.isHistory(IrcParser.tagValueFromLine(line, 'batch'));
  void trackBatch(String line) => batches.track(line);
  void resetConnection() {
    batches.clear();
  }
}
