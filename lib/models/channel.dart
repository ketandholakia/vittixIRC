class Channel {
  final String name;
  final int unreadCount;
  final int mentionCount;
  final DateTime? lastActivity;
  final bool isPrivate;
  final bool pinned;
  final String modes;

  const Channel({
    required this.name,
    this.unreadCount = 0,
    this.mentionCount = 0,
    this.lastActivity,
    this.isPrivate = false,
    this.pinned = false,
    this.modes = '',
  });

  Channel copyWith({
    String? name,
    int? unreadCount,
    int? mentionCount,
    DateTime? lastActivity,
    bool? isPrivate,
    bool? pinned,
    String? modes,
  }) {
    return Channel(
      name: name ?? this.name,
      unreadCount: unreadCount ?? this.unreadCount,
      mentionCount: mentionCount ?? this.mentionCount,
      lastActivity: lastActivity ?? this.lastActivity,
      isPrivate: isPrivate ?? this.isPrivate,
      pinned: pinned ?? this.pinned,
      modes: modes ?? this.modes,
    );
  }
}
