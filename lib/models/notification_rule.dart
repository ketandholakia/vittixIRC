enum NotificationMode { allMessages, mentionsOnly, muted }

class NotificationRule {
  final NotificationMode mode;
  final List<String> keywords;
  final DateTime? snoozedUntil;
  const NotificationRule(
      {this.mode = NotificationMode.mentionsOnly,
      this.keywords = const [],
      this.snoozedUntil});
  bool snoozed([DateTime? now]) =>
      snoozedUntil?.isAfter(now ?? DateTime.now()) ?? false;
  bool silenced([DateTime? now]) =>
      mode == NotificationMode.muted || snoozed(now);
  ({bool notify, bool highlight}) evaluate(String text, String nick,
      {List<String> globalKeywords = const [], DateTime? now}) {
    final lower = text.toLowerCase();
    final highlight = (nick.isNotEmpty && lower.contains(nick.toLowerCase())) ||
        [...keywords, ...globalKeywords].any((word) =>
            word.trim().isNotEmpty &&
            lower.contains(word.trim().toLowerCase()));
    return (
      notify:
          !silenced(now) && (mode == NotificationMode.allMessages || highlight),
      highlight: highlight
    );
  }
}
