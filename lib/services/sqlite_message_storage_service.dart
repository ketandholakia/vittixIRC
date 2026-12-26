import '../models/buffer_state.dart';
import 'package:sqflite/sqflite.dart';
import 'package:vittix_irc/models/chat_message.dart';
import 'package:vittix_irc/models/message_search_result.dart';

import 'app_database.dart';

class SqliteMessageStorageService {
  ChatMessage fromRow(Map<String, Object?> row) => _fromRow(row);
  Future<(ChatMessage, bool)> storeIncoming(
      String server, String target, ChatMessage message) async {
    final db = await AppDatabase.instance.database;
    return db.transaction((txn) async {
      var rows = <Map<String, Object?>>[];
      if (message.serverMsgId != null) {
        rows = await txn.query('messages',
            where: 'server_id = ? AND target = ? AND server_msg_id = ?',
            whereArgs: [server, target.toLowerCase(), message.serverMsgId]);
      }
      if (rows.isEmpty && message.localId != null) {
        rows = await txn.query('messages',
            where: 'server_id = ? AND local_id = ?',
            whereArgs: [server, message.localId]);
      }
      if (rows.isNotEmpty) {
        final previous = _fromRow(rows.single);
        final updated = previous.withDelivery(
            message.delivery == MessageDelivery.confirmed
                ? MessageDelivery.confirmed
                : previous.delivery,
            serverMsgId: message.serverMsgId,
            account: message.account,
            replyTo: message.replyTo,
            isHighlight: message.isHighlight || previous.isHighlight);
        await txn.update(
            'messages',
            {
              'server_msg_id': updated.serverMsgId,
              'account': updated.account,
              'reply_to': updated.replyTo,
              'is_highlight': updated.isHighlight ? 1 : 0,
              'delivery': updated.delivery.name
            },
            where: 'id = ?',
            whereArgs: [previous.id]);
        return (updated, false);
      }
      final id = await txn.insert('messages', {
        'server_id': server,
        'target': target.toLowerCase(),
        'sender': message.sender,
        'text': message.text,
        'time': message.time.toUtc().toIso8601String(),
        'is_me': message.isMe ? 1 : 0,
        'is_system': message.isSystem ? 1 : 0,
        'type': message.type.name,
        'local_id': message.localId,
        'delivery': message.delivery.name,
        'server_msg_id': message.serverMsgId,
        'reply_to': message.replyTo,
        'is_highlight': message.isHighlight ? 1 : 0,
        'is_private': target.startsWith('#') || target.startsWith('&') ? 0 : 1,
        'account': message.account
      });
      return (message.withDelivery(message.delivery, id: id), true);
    });
  }

  static const int maxMessagesPerChat = 200;

  Future<void> addMessage({
    required String serverId,
    required String target,
    required ChatMessage message,
  }) async {
    final db = await AppDatabase.instance.database;

    await db.insert(
        'messages',
        {
          if (message.serverMsgId != null) 'server_msg_id': message.serverMsgId,
          if (message.account != null) 'account': message.account,
          'server_id': serverId,
          'target': target.toLowerCase(),
          'sender': message.sender,
          'text': message.text,
          'time': message.time.toUtc().toIso8601String(),
          'is_me': message.isMe ? 1 : 0,
          'is_system': message.isSystem ? 1 : 0,
          'type': message.type.name,
          'local_id': message.localId,
          'delivery': message.delivery.name,
          'failure_reason': message.failureReason,
          'reply_to': message.replyTo,
          'is_highlight': message.isHighlight ? 1 : 0,
          'is_private':
              target.startsWith('#') || target.startsWith('&') ? 0 : 1,
        },
        conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<ChatMessage?> findIdentity(String server, String target,
      {String? msgid, String? localId}) async {
    if (msgid == null && localId == null) return null;
    final db = await AppDatabase.instance.database;
    final rows = await db.query('messages',
        where:
            'server_id = ? AND target = ? AND ${msgid != null ? 'server_msg_id' : 'local_id'} = ?',
        whereArgs: [server, target.toLowerCase(), msgid ?? localId],
        limit: 1);
    return rows.isEmpty ? null : _fromRow(rows.single);
  }

  Future<void> updateDelivery(String serverId, ChatMessage message) async {
    final db = await AppDatabase.instance.database;
    await db.update(
        'messages',
        {
          if (message.serverMsgId != null) 'server_msg_id': message.serverMsgId,
          if (message.account != null) 'account': message.account,
          'text': message.text,
          'delivery': message.delivery.name,
          'failure_reason': message.failureReason,
        },
        where:
            "server_id = ? AND local_id = ? AND (delivery != 'confirmed' OR ? = 'confirmed')",
        whereArgs: [serverId, message.localId, message.delivery.name]);
  }

  Future<List<ChatMessage>> getMessages({
    required String serverId,
    required String target,
  }) async {
    final db = await AppDatabase.instance.database;

    final rows = await db.query(
      'messages',
      where: 'server_id = ? AND target = ?',
      whereArgs: [serverId, target.toLowerCase()],
      orderBy: 'time ASC, id ASC',
    );

    return rows.map(_fromRow).toList();
  }

  Future<List<ChatMessage>> getMessagesPage({
    required String serverId,
    required String target,
    MessageCursor? before,
    int limit = 50,
  }) async {
    final db = await AppDatabase.instance.database;

    final rows = await db.query(
      'messages',
      where:
          'server_id = ? AND target = ?${before == null ? '' : ' AND (time < ? OR (time = ? AND id < ?))'}',
      whereArgs: [
        serverId,
        target.toLowerCase(),
        if (before != null) ...[
          before.time.toUtc().toIso8601String(),
          before.time.toUtc().toIso8601String(),
          before.id
        ]
      ],
      orderBy: 'time DESC, id DESC',
      limit: limit,
    );

    return rows.reversed.map(_fromRow).toList();
  }

  /// Newest non-system message time for a target, used as the CHATHISTORY
  /// backfill cursor. Returns null when nothing is stored locally.
  Future<DateTime?> getLastMessageTime({
    required String serverId,
    required String target,
  }) async {
    final db = await AppDatabase.instance.database;

    final rows = await db.query(
      'messages',
      columns: ['time'],
      where:
          "server_id = ? AND target = ? AND is_system = 0 AND delivery IN ('sent', 'confirmed')",
      whereArgs: [serverId, target.toLowerCase()],
      orderBy: 'time DESC, id DESC',
      limit: 1,
    );

    if (rows.isEmpty) return null;
    return DateTime.tryParse(rows.first['time'] as String? ?? '');
  }

  Future<void> clearMessages({
    required String serverId,
    required String target,
  }) async {
    final db = await AppDatabase.instance.database;

    await db.delete(
      'messages',
      where: 'server_id = ? AND target = ?',
      whereArgs: [serverId, target.toLowerCase()],
    );
  }

  Future<int> clearAllMessages() async {
    final db = await AppDatabase.instance.database;
    return db.delete('messages');
  }

  Future<int> deleteMessagesOlderThan({
    required DateTime cutoff,
  }) async {
    final db = await AppDatabase.instance.database;

    return db.delete(
      'messages',
      where: 'time < ?',
      whereArgs: [cutoff.toIso8601String()],
    );
  }

  Future<List<MessageSearchResult>> searchMessages({
    required String serverId,
    required List<String> targets,
    required String query,
    int limit = 100,
  }) async {
    final q = query.trim();

    if (q.isEmpty || targets.isEmpty) return [];

    final db = await AppDatabase.instance.database;
    final placeholders = List.filled(targets.length, '?').join(',');

    final rows = await db.query(
      'messages',
      where: 'server_id = ? AND target IN ($placeholders) AND '
          '(LOWER(text) LIKE ? OR LOWER(sender) LIKE ?)',
      whereArgs: [
        serverId,
        ...targets.map((t) => t.toLowerCase()),
        '%${q.toLowerCase()}%',
        '%${q.toLowerCase()}%',
      ],
      orderBy: 'time DESC, id DESC',
      limit: limit,
    );

    return rows.map((row) {
      return MessageSearchResult(
        target: row['target'] as String,
        message: _fromRow(row),
      );
    }).toList();
  }

  ChatMessage _fromRow(Map<String, Object?> row) {
    final typeName = row['type'] as String? ?? 'normal';

    return ChatMessage(
      id: row['id'] as int?,
      serverMsgId: row['server_msg_id'] as String?,
      account: row['account'] as String?,
      replyTo: row['reply_to'] as String?,
      isHighlight: row['is_highlight'] == 1,
      sender: row['sender'] as String,
      target: row['target'] as String,
      text: row['text'] as String,
      time: DateTime.parse(row['time'] as String),
      isMe: (row['is_me'] as int? ?? 0) == 1,
      isSystem: (row['is_system'] as int? ?? 0) == 1,
      localId: row['local_id'] as String?,
      delivery: row['delivery'] == 'sending'
          ? MessageDelivery.failed
          : MessageDelivery.values.firstWhere((d) => d.name == row['delivery'],
              orElse: () => MessageDelivery.sent),
      failureReason: row['delivery'] == 'sending'
          ? 'App closed before send completed; delivery uncertain'
          : row['failure_reason'] as String?,
      type: ChatMessageType.values.firstWhere(
        (t) => t.name == typeName,
        orElse: () => ChatMessageType.normal,
      ),
    );
  }
}
