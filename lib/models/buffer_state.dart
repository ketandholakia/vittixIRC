import 'package:flutter/services.dart';
import 'chat_message.dart';

class MessageCursor {
  final DateTime time;
  final int id;
  const MessageCursor(this.time, this.id);
  static MessageCursor? from(ChatMessage message) =>
      message.id == null ? null : MessageCursor(message.time, message.id!);
}

class BufferState {
  final String draft;
  final int? draftReplyId;
  final TextSelection selection;
  final DateTime? readTime;
  final int? readId;
  final String? readMsgId;
  final int? scrollId;
  final int? scrollBaseId;
  final double? scrollAnchorOffset;
  final double? scrollOffset;
  const BufferState(
      {this.draft = '',
      this.draftReplyId,
      this.selection = const TextSelection.collapsed(offset: 0),
      this.readTime,
      this.readId,
      this.readMsgId,
      this.scrollId,
      this.scrollBaseId,
      this.scrollAnchorOffset,
      this.scrollOffset});
  bool includes(ChatMessage message) {
    if (readTime == null) return false;
    final order = message.time.compareTo(readTime!);
    return order < 0 ||
        (order == 0 &&
            ((message.serverMsgId != null &&
                    message.serverMsgId == readMsgId) ||
                (message.id != null &&
                    readId != null &&
                    message.id! <= readId!)));
  }

  factory BufferState.fromRow(Map<String, Object?> row) => BufferState(
      draft: row['draft'] as String? ?? '',
      draftReplyId: row['draft_reply_id'] as int?,
      selection: TextSelection(
          baseOffset: row['selection_base'] as int? ?? 0,
          extentOffset: row['selection_extent'] as int? ?? 0),
      readTime: DateTime.tryParse(row['last_read_time'] as String? ?? ''),
      readId: row['last_read_id'] as int?,
      readMsgId: row['last_read_msg_id'] as String?,
      scrollId: row['scroll_id'] as int?,
      scrollBaseId: row['scroll_base_id'] as int?,
      scrollAnchorOffset: (row['scroll_anchor_offset'] as num?)?.toDouble(),
      scrollOffset: (row['scroll_offset'] as num?)?.toDouble());
}
