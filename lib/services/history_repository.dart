import '../models/chat_message.dart';
import '../models/message_search_result.dart';
import 'app_database.dart';
import 'buffer_state_store.dart';
import 'sqlite_message_storage_service.dart';
import 'package:sqflite/sqflite.dart';

enum InboxFilter { allUnread, mentionsAndDMs, bookmarked }

class HistoryRepository {
  Future<ChatMessage?> resolve(String server, ChatMessage message) async {
    if (message.id != null) return byId(message.id!);
    final db = await AppDatabase.instance.database;
    final rows = await db.query('messages',
        where:
            'server_id = ? AND target = ? AND sender = ? AND time = ? AND text = ?',
        whereArgs: [
          server,
          message.target.toLowerCase(),
          message.sender,
          message.time.toUtc().toIso8601String(),
          message.text
        ],
        orderBy: 'id DESC',
        limit: 1);
    return rows.isEmpty ? null : _messages.fromRow(rows.first);
  }

  final _messages = SqliteMessageStorageService();
  Future<List<MessageSearchResult>> search(
      {String query = '',
      String? serverId,
      String? target,
      String? sender,
      DateTime? from,
      DateTime? until,
      bool bookmarks = false,
      int limit = 200}) async {
    final db = await AppDatabase.instance.database;
    final where = <String>['1 = 1'];
    final args = <Object?>[];
    if (serverId != null) {
      where.add('server_id = ?');
      args.add(serverId);
    }
    if (target != null && target.trim().isNotEmpty) {
      where.add('target = ?');
      args.add(target.trim().toLowerCase());
    }
    if (sender != null && sender.trim().isNotEmpty) {
      where.add('sender = ? COLLATE NOCASE');
      args.add(sender.trim());
    }
    if (from != null) {
      where.add('time >= ?');
      args.add(from.toUtc().toIso8601String());
    }
    if (until != null) {
      where.add('time < ?');
      args.add(until.toUtc().toIso8601String());
    }
    if (bookmarks) where.add('id IN (SELECT message_id FROM bookmarks)');
    if (query.trim().isNotEmpty) {
      // Treat input as quoted tokens, never as an FTS expression or regex.
      final terms = RegExp(r'[\p{L}\p{N}_]+', unicode: true)
          .allMatches(query)
          .map((m) => '"${m[0]}"')
          .join(' ');
      if (terms.isEmpty) return [];
      final schema = await db
          .rawQuery("SELECT sql FROM sqlite_master WHERE name='messages_fts'");
      if ((schema.first['sql'] as String).contains('VIRTUAL TABLE')) {
        where.add(
            'id IN (SELECT rowid FROM messages_fts WHERE messages_fts MATCH ?)');
        args.add(terms);
      } else {
        where.add("(text LIKE ? ESCAPE '\\' OR sender LIKE ? ESCAPE '\\')");
        final literal = query
            .replaceAll(r'\', r'\\')
            .replaceAll('%', r'\%')
            .replaceAll('_', r'\_');
        args.addAll(['%$literal%', '%$literal%']);
      }
    }
    final rows = await db.query('messages',
        where: where.join(' AND '),
        whereArgs: args,
        orderBy: 'time DESC, id DESC',
        limit: limit);
    return rows
        .map((r) => MessageSearchResult(
            serverId: r['server_id'] as String,
            target: r['target'] as String,
            message: _messages.fromRow(r)))
        .toList();
  }

  Future<ChatMessage?> byId(int id) async {
    final db = await AppDatabase.instance.database;
    final rows =
        await db.query('messages', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : _messages.fromRow(rows.single);
  }

  Future<List<ChatMessage>> around(
      String server, String target, ChatMessage message,
      {int radius = 30}) async {
    final db = await AppDatabase.instance.database;
    var anchor = message.id == null ? null : await byId(message.id!);
    anchor ??= await _messages.findIdentity(server, target,
        msgid: message.serverMsgId, localId: message.localId);
    if (anchor?.id == null) return [];
    final time = anchor!.time.toUtc().toIso8601String();
    final before = await db.query('messages',
        where:
            'server_id = ? AND target = ? AND (time < ? OR (time = ? AND id <= ?))',
        whereArgs: [server, target.toLowerCase(), time, time, anchor.id],
        orderBy: 'time DESC,id DESC',
        limit: radius + 1);
    final after = await db.query('messages',
        where:
            'server_id = ? AND target = ? AND (time > ? OR (time = ? AND id > ?))',
        whereArgs: [server, target.toLowerCase(), time, time, anchor.id],
        orderBy: 'time ASC,id ASC',
        limit: radius);
    return [...before.reversed, ...after].map(_messages.fromRow).toList();
  }

  Future<bool> bookmarked(int id) async {
    final db = await AppDatabase.instance.database;
    return (await db
            .query('bookmarks', where: 'message_id = ?', whereArgs: [id]))
        .isNotEmpty;
  }

  Future<void> setBookmark(int id, bool value) async {
    final db = await AppDatabase.instance.database;
    if (value) {
      if (await byId(id) == null) return;
      await db.insert(
          'bookmarks',
          {
            'message_id': id,
            'created_at': DateTime.now().toUtc().toIso8601String()
          },
          conflictAlgorithm: ConflictAlgorithm.ignore);
    } else {
      await db.delete('bookmarks', where: 'message_id = ?', whereArgs: [id]);
    }
  }

  Future<List<MessageSearchResult>> inbox(InboxFilter filter,
      {List<String>? servers, int limit = 500}) async {
    if (servers != null && servers.isEmpty) return [];
    final db = await AppDatabase.instance.database;
    final rows = await db.rawQuery(
        '''SELECT m.* FROM messages m LEFT JOIN buffer_state b ON m.server_id=b.server_id AND m.target=b.target
      WHERE ${filter == InboxFilter.bookmarked ? 'm.id IN (SELECT message_id FROM bookmarks)' : 'm.is_me=0 AND m.is_system=0 AND (b.last_read_time IS NULL OR m.time>b.last_read_time OR (m.time=b.last_read_time AND m.id>COALESCE(b.last_read_id,0)))'}
      ${filter == InboxFilter.mentionsAndDMs ? 'AND (m.is_private=1 OR m.is_highlight=1)' : ''}
      ${servers == null ? '' : 'AND m.server_id IN (${List.filled(servers.length, '?').join(',')})'}
      ORDER BY m.time DESC,m.id DESC LIMIT ?''', [...?servers, limit]);
    return rows
        .map((r) => MessageSearchResult(
            serverId: r['server_id'] as String,
            target: r['target'] as String,
            message: _messages.fromRow(r)))
        .toList();
  }

  Future<void> markRead(String server, String target) async {
    final latest = await _messages.getMessagesPage(
        serverId: server, target: target, limit: 1);
    if (latest.isNotEmpty) {
      await BufferStateStore().markRead(server, target, latest.last);
    }
  }

  Future<void> markAllRead(List<String> servers) async {
    final db = await AppDatabase.instance.database;
    for (final server in servers) {
      for (final row in await db.query('messages',
          columns: ['target'],
          where: 'server_id = ?',
          whereArgs: [server],
          distinct: true)) {
        await markRead(server, row['target'] as String);
      }
    }
  }
}
