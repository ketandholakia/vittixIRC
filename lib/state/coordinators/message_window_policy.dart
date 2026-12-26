import '../../models/chat_message.dart';
import '../irc_session_state.dart';

/// SQLite is authoritative; this only bounds loaded, replaceable view windows.
class MessageWindowPolicy {
  final int activeLimit, inactiveLimit;
  final keepOldest = <String>{};
  final contextWindows = <String>{};
  final Map<String, int> anchors = {};
  MessageWindowPolicy({this.activeLimit = 300, this.inactiveLimit = 100}) {
    if (activeLimit < 1 || inactiveLimit < 1) {
      throw ArgumentError('Message limits must be positive');
    }
  }
  IrcSessionState bound(IrcSessionState state) {
    Map<String, List<ChatMessage>>? changed;
    Map<String, bool>? hasMore;
    for (final entry in state.messagesByTarget.entries) {
      final limit = entry.key == state.activeTarget?.toLowerCase()
          ? activeLimit
          : inactiveLimit;
      if (entry.value.length <= limit) continue;
      changed ??= {...state.messagesByTarget};
      final oldest = keepOldest.contains(entry.key);
      final anchor = anchors[entry.key];
      final index =
          anchor == null ? -1 : entry.value.indexWhere((m) => m.id == anchor);
      final start = index >= 0
          ? (index - limit ~/ 2).clamp(0, entry.value.length - limit)
          : oldest
              ? 0
              : entry.value.length - limit;
      changed[entry.key] =
          List.unmodifiable(entry.value.skip(start).take(limit));
      if (oldest) {
        contextWindows.add(entry.key);
      } else {
        hasMore ??= {...state.hasMoreHistoryByTarget};
        hasMore[entry.key] = true;
      }
    }
    return changed == null
        ? state
        : state.copyWith(
            messagesByTarget: changed, hasMoreHistoryByTarget: hasMore);
  }
}
