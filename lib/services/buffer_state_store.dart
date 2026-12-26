import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';
import '../models/buffer_state.dart';
import '../models/chat_message.dart';
import 'app_database.dart';

class BufferStateStore {
  static final Map<String, Future<void>> _writes = {};
  String _key(String server, String target) =>
      '$server|${target.toLowerCase()}';
  Future<void> _enqueue(
      String server, String target, Future<void> Function() action) {
    final key = _key(server, target);
    final future = (_writes[key] ?? Future.value()).then((_) => action());
    final safe = future.catchError((Object error) {});
    _writes[key] = safe;
    safe.then((_) {
      if (identical(_writes[key], safe)) _writes.remove(key);
    });
    return future;
  }

  Future<BufferState> load(String server, String target) async {
    await _writes[_key(server, target)];
    final db = await AppDatabase.instance.database;
    final rows = await db.query('buffer_state',
        where: 'server_id = ? AND target = ?',
        whereArgs: [server, target.toLowerCase()]);
    return rows.isEmpty
        ? const BufferState()
        : BufferState.fromRow(rows.single);
  }

  Future<void> _patch(
      String server, String target, Map<String, Object?> values) async {
    final db = await AppDatabase.instance.database;
    await db.transaction((txn) async {
      await txn.insert(
          'buffer_state', {'server_id': server, 'target': target.toLowerCase()},
          conflictAlgorithm: ConflictAlgorithm.ignore);
      await txn.update('buffer_state', values,
          where: 'server_id = ? AND target = ?',
          whereArgs: [server, target.toLowerCase()]);
    });
  }

  Future<void> saveDraft(
          String server, String target, String text, TextSelection selection) =>
      _enqueue(
          server,
          target,
          () => _patch(server, target, {
                'draft': text,
                'selection_base': selection.baseOffset.clamp(0, text.length),
                'selection_extent': selection.extentOffset.clamp(0, text.length)
              }));
  Future<void> saveReplyDraft(String server, String target, int? id) =>
      _patch(server, target, {'draft_reply_id': id});
  Future<void> saveScroll(
          String server, String target, int? anchor, double offset,
          {int? baseId, double? anchorOffset}) =>
      _patch(server, target, {
        'scroll_id': anchor,
        'scroll_offset': offset,
        'scroll_base_id': baseId,
        'scroll_anchor_offset': anchorOffset
      });
  Future<void> replaceDraftIfMatches(
          String server, String target, String expected, String replacement) =>
      _enqueue(server, target, () async {
        final db = await AppDatabase.instance.database;
        await db.update(
            'buffer_state',
            {
              'draft': replacement,
              'selection_base': replacement.length,
              'selection_extent': replacement.length,
              if (replacement.isEmpty) 'draft_reply_id': null
            },
            where: 'server_id = ? AND target = ? AND draft = ?',
            whereArgs: [server, target.toLowerCase(), expected]);
      });
  Future<void> markRead(
      String server, String target, ChatMessage message) async {
    final db = await AppDatabase.instance.database;
    await db.transaction((txn) async {
      await txn.insert(
          'buffer_state', {'server_id': server, 'target': target.toLowerCase()},
          conflictAlgorithm: ConflictAlgorithm.ignore);
      final stamp = message.time.toUtc().toIso8601String();
      await txn.update(
          'buffer_state',
          {
            'last_read_time': stamp,
            'last_read_id': message.id,
            'last_read_msg_id': message.serverMsgId
          },
          where:
              'server_id = ? AND target = ? AND (last_read_time IS NULL OR last_read_time < ? OR (last_read_time = ? AND COALESCE(last_read_id, 0) <= ?))',
          whereArgs: [
            server,
            target.toLowerCase(),
            stamp,
            stamp,
            message.id ?? 0
          ]);
    });
  }
}
