import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';

class AppDatabase {
  static final AppDatabase instance = AppDatabase._init();
  static Database? _database;
  Future<Database>? _opening;

  AppDatabase._init();

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await (_opening ??= _initDB('vittix_chat_history.db'));
    return _database!;
  }

  Future<Database> _initDB(String filePath) async {
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, filePath);

    return await openDatabase(
      path,
      version: 4,
      onCreate: _createDB,
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) await _addDeliveryColumns(db);
        if (oldVersion < 3) await _addContinuity(db);
        if (oldVersion < 4) await _addDiscovery(db);
      },
    );
  }

  Future<void> _createDB(Database db, int version) async {
    await db.execute('''
      CREATE TABLE messages (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        server_id TEXT NOT NULL,
        target TEXT NOT NULL,
        sender TEXT NOT NULL,
        text TEXT NOT NULL,
        time TEXT NOT NULL,
        is_me INTEGER NOT NULL DEFAULT 0,
        is_system INTEGER NOT NULL DEFAULT 0,
        type TEXT NOT NULL DEFAULT 'normal'
      )
    ''');

    // Create indexes to optimize targeted lookups and sorting by time
    await db.execute(
        'CREATE INDEX idx_server_target ON messages (server_id, target)');
    await db.execute('CREATE INDEX idx_time ON messages (time)');
    await _addDeliveryColumns(db);
    await _addContinuity(db);
    await _addDiscovery(db);
  }

  Future<void> _addDeliveryColumns(Database db) async {
    await db.execute('ALTER TABLE messages ADD COLUMN local_id TEXT');
    await db.execute(
        "ALTER TABLE messages ADD COLUMN delivery TEXT NOT NULL DEFAULT 'sent'");
    await db.execute('ALTER TABLE messages ADD COLUMN failure_reason TEXT');
    await db.execute(
        'CREATE UNIQUE INDEX idx_message_local_id ON messages (server_id, local_id)');
  }

  Future<void> _addContinuity(Database db) async {
    for (final row in await db.query('messages', columns: ['id', 'time'])) {
      final time = DateTime.tryParse(row['time'] as String);
      if (time != null) {
        await db.update('messages', {'time': time.toUtc().toIso8601String()},
            where: 'id = ?', whereArgs: [row['id']]);
      }
    }
    await db.execute('ALTER TABLE messages ADD COLUMN server_msg_id TEXT');
    await db.execute('ALTER TABLE messages ADD COLUMN account TEXT');
    await db.execute(
        'CREATE UNIQUE INDEX idx_server_message ON messages(server_id, target, server_msg_id) WHERE server_msg_id IS NOT NULL');
    await db.execute(
        'CREATE INDEX idx_message_cursor ON messages(server_id, target, time, id)');
    await db.execute(
        "CREATE TABLE buffer_state (server_id TEXT NOT NULL, target TEXT NOT NULL, draft TEXT NOT NULL DEFAULT '', selection_base INTEGER NOT NULL DEFAULT 0, selection_extent INTEGER NOT NULL DEFAULT 0, last_read_time TEXT, last_read_id INTEGER, last_read_msg_id TEXT, scroll_id INTEGER, scroll_base_id INTEGER, scroll_anchor_offset REAL, scroll_offset REAL, PRIMARY KEY(server_id, target))");
  }

  Future<void> close() async {
    final db = await instance.database;
    await db.close();
    _database = null;
    _opening = null;
  }

  Future<void> _addDiscovery(Database db) async {
    await db
        .execute('ALTER TABLE buffer_state ADD COLUMN draft_reply_id INTEGER');
    await db.execute('ALTER TABLE messages ADD COLUMN reply_to TEXT');
    await db.execute(
        'ALTER TABLE messages ADD COLUMN is_highlight INTEGER NOT NULL DEFAULT 0');
    await db.execute(
        'ALTER TABLE messages ADD COLUMN is_private INTEGER NOT NULL DEFAULT 0');
    await db.execute(
        "UPDATE messages SET is_private = CASE WHEN substr(target,1,1) IN ('#','&') THEN 0 ELSE 1 END");
    await db.execute(
        'CREATE TABLE bookmarks(message_id INTEGER PRIMARY KEY, created_at TEXT NOT NULL)');
    await db.execute(
        "CREATE TABLE notification_rules(server_id TEXT NOT NULL, target TEXT NOT NULL, mode TEXT NOT NULL, keywords TEXT NOT NULL DEFAULT '[]', snoozed_until TEXT, PRIMARY KEY(server_id,target))");
    await db.execute(
        'CREATE INDEX idx_history_sender ON messages(server_id,sender COLLATE NOCASE,time,id)');
    // FTS availability varies across platform SQLite builds.
    try {
      await db.execute(
          'CREATE VIRTUAL TABLE messages_fts USING fts4(text,sender,tokenize=unicode61)');
    } catch (_) {
      try {
        await db.execute(
            'CREATE VIRTUAL TABLE messages_fts USING fts5(text,sender,tokenize=unicode61)');
      } catch (_) {
        await db.execute(
            'CREATE TABLE messages_fts(rowid INTEGER PRIMARY KEY,text TEXT,sender TEXT)');
      }
    }
    await db.execute(
        'INSERT INTO messages_fts(rowid,text,sender) SELECT id,text,sender FROM messages');
    await db.execute(
        'CREATE TRIGGER messages_search_insert AFTER INSERT ON messages BEGIN INSERT INTO messages_fts(rowid,text,sender) VALUES(new.id,new.text,new.sender); END');
    await db.execute(
        'CREATE TRIGGER messages_search_update AFTER UPDATE OF text,sender ON messages BEGIN DELETE FROM messages_fts WHERE rowid=old.id; INSERT INTO messages_fts(rowid,text,sender) VALUES(new.id,new.text,new.sender); END');
    await db.execute(
        'CREATE TRIGGER messages_search_delete AFTER DELETE ON messages BEGIN DELETE FROM messages_fts WHERE rowid=old.id; DELETE FROM bookmarks WHERE message_id=old.id; END');
  }
}
