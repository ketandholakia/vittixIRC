import 'dart:convert';
import '../models/notification_rule.dart';
import 'app_database.dart';
import 'package:sqflite/sqflite.dart';

class NotificationRuleStore {
  static NotificationRule defaultFor(String target) => NotificationRule(
      mode: target.startsWith('#') || target.startsWith('&')
          ? NotificationMode.mentionsOnly
          : NotificationMode.allMessages);
  Future<NotificationRule> load(String server, String target) async {
    final db = await AppDatabase.instance.database;
    final rows = await db.query('notification_rules',
        where: 'server_id = ? AND target = ?',
        whereArgs: [server, target.toLowerCase()]);
    if (rows.isEmpty) return defaultFor(target);
    return fromRow(rows.single);
  }

  NotificationRule fromRow(Map<String, Object?> row) => NotificationRule(
      mode: NotificationMode.values.firstWhere((m) => m.name == row['mode'],
          orElse: () => NotificationMode.mentionsOnly),
      keywords: (jsonDecode(row['keywords'] as String) as List).cast<String>(),
      snoozedUntil: DateTime.tryParse(row['snoozed_until'] as String? ?? ''));
  Future<Map<String, NotificationRule>> forServer(String server) async {
    final db = await AppDatabase.instance.database;
    return {
      for (final row in await db.query('notification_rules',
          where: 'server_id = ?', whereArgs: [server]))
        row['target'] as String: fromRow(row)
    };
  }

  Future<void> save(String server, String target, NotificationRule rule) async {
    final db = await AppDatabase.instance.database;
    await db.insert(
        'notification_rules',
        {
          'server_id': server,
          'target': target.toLowerCase(),
          'mode': rule.mode.name,
          'keywords': jsonEncode(rule.keywords),
          'snoozed_until': rule.snoozedUntil?.toUtc().toIso8601String()
        },
        conflictAlgorithm: ConflictAlgorithm.replace);
  }
}
