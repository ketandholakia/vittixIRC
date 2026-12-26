import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vittix_irc/models/chat_message.dart';
import 'package:vittix_irc/services/app_database.dart';
import 'package:vittix_irc/services/sqlite_message_storage_service.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('v1 history survives v2 migration and delivery states round-trip',
      () async {
    final temp = await Directory.systemTemp.createTemp('virc_migration_');
    await databaseFactory.setDatabasesPath(temp.path);
    final legacy = await openDatabase(
        p.join(temp.path, 'vittix_chat_history.db'),
        version: 1, onCreate: (db, _) async {
      await db.execute(
          'CREATE TABLE messages (id INTEGER PRIMARY KEY AUTOINCREMENT, server_id TEXT NOT NULL, target TEXT NOT NULL, sender TEXT NOT NULL, text TEXT NOT NULL, time TEXT NOT NULL, is_me INTEGER NOT NULL DEFAULT 0, is_system INTEGER NOT NULL DEFAULT 0, type TEXT NOT NULL DEFAULT \'normal\')');
    });
    await legacy.insert('messages', {
      'server_id': 's',
      'target': '#test',
      'sender': 'friend',
      'text': 'old history',
      'time': '2026-01-01T00:00:00.000Z'
    });
    await legacy.close();
    final db = await AppDatabase.instance.database;
    expect(await db.getVersion(), 4);
    final storage = SqliteMessageStorageService();
    expect(
        (await storage.getMessages(serverId: 's', target: '#test'))
            .single
            .delivery,
        MessageDelivery.sent);
    for (final status in MessageDelivery.values) {
      final message = ChatMessage(
          sender: 'me',
          target: '#test',
          text: status.name,
          time: DateTime.utc(2026, 1, 2),
          isMe: true,
          localId: status.name,
          delivery: status);
      await storage.addMessage(
          serverId: 's', target: '#test', message: message);
    }
    final loaded = await storage.getMessages(serverId: 's', target: '#test');
    expect(loaded.length, 5);
    expect(loaded.first.text, 'old history');
    expect(loaded.firstWhere((m) => m.localId == 'sending').delivery,
        MessageDelivery.failed);
    final failed = loaded.firstWhere((m) => m.localId == 'failed');
    await storage.updateDelivery(
        's', failed.withDelivery(MessageDelivery.sent));
    expect(
        (await storage.getMessages(serverId: 's', target: '#test'))
            .firstWhere((m) => m.localId == 'failed')
            .delivery,
        MessageDelivery.sent);
    final futureFailure = ChatMessage(
        sender: 'me',
        target: '#test',
        text: 'unsent',
        time: DateTime.utc(2027),
        isMe: true,
        localId: 'future',
        delivery: MessageDelivery.failed);
    await storage.addMessage(
        serverId: 's', target: '#test', message: futureFailure);
    expect(await storage.getLastMessageTime(serverId: 's', target: '#test'),
        DateTime.utc(2026, 1, 2));
    await AppDatabase.instance.close();
  });

  test('fresh database initializes delivery schema once for concurrent readers',
      () async {
    final temp = await Directory.systemTemp.createTemp('virc_fresh_');
    await databaseFactory.setDatabasesPath(temp.path);
    final databases = await Future.wait(
        [AppDatabase.instance.database, AppDatabase.instance.database]);
    expect(identical(databases[0], databases[1]), isTrue);
    final columns =
        await databases.first.rawQuery('PRAGMA table_info(messages)');
    expect(columns.map((c) => c['name']),
        containsAll(['local_id', 'delivery', 'failure_reason']));
    await AppDatabase.instance.close();
  });
}
