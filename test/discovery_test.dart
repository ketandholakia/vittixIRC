import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vittix_irc/core/irc_parser.dart';
import 'package:vittix_irc/core/irc_reply.dart';
import 'package:vittix_irc/core/irc_socket_service.dart';
import 'package:vittix_irc/models/chat_message.dart';
import 'package:vittix_irc/models/message_search_result.dart';
import 'package:vittix_irc/models/notification_rule.dart';
import 'package:vittix_irc/models/app_settings.dart';
import 'package:vittix_irc/services/app_database.dart';
import 'package:vittix_irc/services/app_settings_service.dart';
import 'package:vittix_irc/services/history_repository.dart';
import 'package:vittix_irc/services/notification_rule_store.dart';
import 'package:vittix_irc/services/sqlite_message_storage_service.dart';
import 'package:vittix_irc/services/preview_cache.dart';
import 'package:vittix_irc/services/preview_loader.dart';
import 'package:vittix_irc/services/server_storage_service.dart';
import 'package:vittix_irc/screens/chat/mentions_hub_screen.dart';
import 'package:vittix_irc/screens/chat/global_message_search_screen.dart';
import 'package:vittix_irc/screens/server/add_server_screen.dart';
import 'package:vittix_irc/screens/chat/chat_screen.dart';
import 'package:vittix_irc/screens/settings/notification_preferences_screen.dart';
import 'package:vittix_irc/widgets/chat_bubble.dart';
import 'package:vittix_irc/state/irc_session_controller.dart';
import 'package:vittix_irc/widgets/media_preview.dart';
import 'package:vittix_irc/widgets/reply_preview.dart';
import 'messaging_reliability_test.dart' show config;

class ReplySocket extends IrcSocketService {
  final bool tags;
  final List<String> wire = [];
  ReplySocket(this.tags);
  @override
  bool get isRegistered => true;
  @override
  bool hasCapability(String name) => tags && name == 'message-tags';
  @override
  Future<SendResult> sendRaw(String line) async {
    wire.add(line);
    return const SendResult(SendOutcome.sent);
  }
}

class ChunkedPreviewClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(
          Stream.fromIterable([List.filled(800, 65), List.filled(800, 66)]),
          200,
          headers: {'content-type': 'image/png'});
}

void main() {
  test(
      'global keywords persist and create highlight badges without regex interpretation',
      () async {
    await AppSettingsService()
        .saveSettings(const AppSettings(globalHighlightKeywords: ['deploy.*']));
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    controller.notificationSink = (_, __) async {};
    await controller.reloadSettings();
    await controller
        .handleLine('@msgid=global :alice!u@h PRIVMSG #test :DEPLOY.* ready');
    expect(controller.state.channels.single.mentionCount, 1);
    expect((await HistoryRepository().inbox(InboxFilter.mentionsAndDMs)).length,
        1);
    controller.dispose();
    await irc.dispose();
  });
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  final storage = SqliteMessageStorageService(), history = HistoryRepository();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('virc_discovery_');
    await databaseFactory.setDatabasesPath(temp.path);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in [
      'vittix_irc/volume_keys',
      'vittix_irc/volume_keys/events',
      'receive_sharing_intent/events-media'
    ]) {
      messenger.setMockMethodCallHandler(
          MethodChannel(name), (_) async => null);
    }
  });
  tearDown(() async {
    await AppDatabase.instance.close();
  });
  test(
      'unknown-length preview streams stop as soon as the size limit is crossed',
      () async {
    final loader = PreviewLoader(
        client: ChunkedPreviewClient(),
        disk: DiskPreviewCache(Directory(p.join(temp.path, 'stream'))));
    final payload =
        await loader.load('https://example.test/chunked', maxBytes: 1024);
    expect(payload.tooLarge, isTrue);
    expect(payload.data, isNull);
    expect(payload.length, 1600);
  });
  Future<ChatMessage> add(String text,
          {String server = 'test',
          String target = '#test',
          String sender = 'alice',
          String? msgid,
          DateTime? time,
          String? replyTo,
          bool highlight = false}) async =>
      (await storage.storeIncoming(
              server,
              target,
              ChatMessage(
                  sender: sender,
                  target: target,
                  text: text,
                  time: time ?? DateTime.utc(2026),
                  serverMsgId: msgid,
                  replyTo: replyTo,
                  isHighlight: highlight)))
          .$1;
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 15));
      });
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Widget app(Widget child) => MaterialApp(home: Scaffold(body: child));

  test(
      'v3 -> v4 preserves delivery, identity, buffer drafts and builds search index',
      () async {
    final legacy = await openDatabase(
        p.join(temp.path, 'vittix_chat_history.db'),
        version: 3, onCreate: (db, _) async {
      await db.execute(
          "CREATE TABLE messages(id INTEGER PRIMARY KEY AUTOINCREMENT,server_id TEXT,target TEXT,sender TEXT,text TEXT,time TEXT,is_me INTEGER DEFAULT 0,is_system INTEGER DEFAULT 0,type TEXT DEFAULT 'normal',local_id TEXT,delivery TEXT,failure_reason TEXT,server_msg_id TEXT,account TEXT)");
      await db.execute(
          'CREATE TABLE buffer_state(server_id TEXT,target TEXT,draft TEXT,selection_base INTEGER,selection_extent INTEGER,last_read_time TEXT,last_read_id INTEGER,last_read_msg_id TEXT,scroll_id INTEGER,scroll_base_id INTEGER,scroll_anchor_offset REAL,scroll_offset REAL,PRIMARY KEY(server_id,target))');
      await db.insert('messages', {
        'server_id': 'test',
        'target': '#test',
        'sender': 'alice',
        'text': 'historical hello',
        'time': '2026-01-01T00:00:00.000Z',
        'local_id': 'local',
        'delivery': 'failed',
        'failure_reason': 'offline',
        'server_msg_id': 'id',
        'account': 'account'
      });
      await db.insert('buffer_state', {
        'server_id': 'test',
        'target': '#test',
        'draft': 'keep draft',
        'selection_base': 2,
        'selection_extent': 5,
        'scroll_id': 1,
        'scroll_offset': 42.0
      });
    });
    await legacy.close();
    final db = await AppDatabase.instance.database;
    expect(await db.getVersion(), 4);
    final message = (await db.query('messages')).single;
    for (final pair in {
      'local_id': 'local',
      'delivery': 'failed',
      'failure_reason': 'offline',
      'server_msg_id': 'id',
      'account': 'account'
    }.entries) {
      expect(message[pair.key], pair.value);
    }
    expect((await db.query('buffer_state')).single['draft'], 'keep draft');
    expect((await history.search(query: 'historical')).single.message.id, 1);
  });

  test(
      'notification modes, literal keywords, global triggers and snooze expiry',
      () {
    final now = DateTime.utc(2026);
    expect(
        NotificationRuleStore.defaultFor('#room')
            .evaluate('ordinary', 'nick')
            .notify,
        isFalse);
    expect(
        NotificationRuleStore.defaultFor('friend')
            .evaluate('ordinary', 'nick')
            .notify,
        isTrue);
    expect(
        const NotificationRule(mode: NotificationMode.allMessages)
            .evaluate('ordinary', 'nick')
            .notify,
        isTrue);
    expect(
        const NotificationRule(
            mode: NotificationMode.muted,
            keywords: ['urgent']).evaluate('urgent nick', 'nick').notify,
        isFalse);
    final rule = NotificationRule(
        keywords: ['[build].*'],
        snoozedUntil: now.add(const Duration(minutes: 15)));
    expect(rule.evaluate('NICK [build].*', 'nick', now: now).notify, isFalse);
    expect(
        rule
            .evaluate('[BUILD].*', 'nick',
                now: now.add(const Duration(minutes: 16)))
            .notify,
        isTrue);
    expect(
        rule
            .evaluate('build anything', 'nick',
                now: now.add(const Duration(minutes: 16)))
            .highlight,
        isFalse);
    expect(
        const NotificationRule()
            .evaluate('Deployment', 'nick', globalKeywords: ['deploy']).notify,
        isTrue);
  });

  test('rules persist and expired snoozes refresh header state automatically',
      () async {
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    await controller.saveNotificationRule(
        '#test',
        NotificationRule(
            mode: NotificationMode.allMessages,
            keywords: ['build'],
            snoozedUntil:
                DateTime.now().add(const Duration(milliseconds: 80))));
    expect(controller.rulesByTarget['#test']!.snoozed(), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 140));
    expect(controller.rulesByTarget['#test']!.snoozed(), isFalse);
    expect((await NotificationRuleStore().load(config.id, '#test')).keywords,
        ['build']);
    controller.dispose();
    await irc.dispose();
  });

  test('muted and replay messages never notify or increment badges', () async {
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    var notifications = 0;
    controller.notificationSink = (_, __) async {
      notifications++;
    };
    await controller.saveNotificationRule(
        '#test', const NotificationRule(mode: NotificationMode.muted));
    await controller
        .handleLine('@msgid=muted :alice!u@h PRIVMSG #test :tester urgent');
    expect(notifications, 0);
    expect(controller.totalUnreadCount, 0);
    await controller.saveNotificationRule(
        '#test', const NotificationRule(mode: NotificationMode.allMessages));
    await controller
        .handleLine('@msgid=live :alice!u@h PRIVMSG #test :ordinary');
    expect(notifications, 1);
    expect(controller.totalUnreadCount, 1);
    await controller.handleLine(':s BATCH +history chathistory #test');
    await controller.handleLine(
        '@batch=history;msgid=old :alice!u@h PRIVMSG #test :tester old');
    expect(notifications, 1);
    expect(controller.totalUnreadCount, 1);
    expect(
        (await storage.getMessages(serverId: config.id, target: '#test'))
            .length,
        3);
    controller.dispose();
    await irc.dispose();
  });

  test(
      'full indexed search combines scope, sender, target and exclusive date range',
      () async {
    await add('release needle',
        server: 'a',
        target: '#one',
        sender: 'Alice',
        time: DateTime.utc(2026, 1, 2));
    await add('release needle',
        server: 'b',
        target: '#two',
        sender: 'bob',
        time: DateTime.utc(2026, 1, 3));
    await add('different',
        server: 'a',
        target: '#one',
        sender: 'Alice',
        time: DateTime.utc(2026, 1, 2));
    final results = await history.search(
        query: 'needle',
        serverId: 'a',
        target: '#one',
        sender: 'alice',
        from: DateTime.utc(2026, 1, 2),
        until: DateTime.utc(2026, 1, 3));
    expect(results.length, 1);
    expect(results.single.serverId, 'a');
    expect((await history.search(query: 'needle')).length, 2);
    expect(await history.search(query: '" OR * --'), isEmpty);
    final db = await AppDatabase.instance.database;
    await db.update('messages', {'text': 'updated token'},
        where: 'id=?', whereArgs: [results.single.message.id]);
    expect((await history.search(query: 'updated')).length, 1);
    expect((await history.search(query: 'needle')).length, 1);
  });

  test(
      'jump loads an unloaded (time,id) window and does not advance read state',
      () async {
    ChatMessage? anchor;
    for (var i = 0; i < 140; i++) {
      final m = await add('line $i',
          msgid: '$i', time: DateTime.utc(2026).add(Duration(seconds: i)));
      if (i == 12) anchor = m;
    }
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    await controller.loadMessages('#test');
    expect(controller.messagesFor('#test').any((m) => m.id == anchor!.id),
        isFalse);
    await controller.openSearchResult(MessageSearchResult(
        serverId: 'test', target: '#test', message: anchor!));
    expect(
        controller.messagesFor('#test').any((m) => m.id == anchor!.id), isTrue);
    expect(controller.highlightedMessageId, anchor.id);
    expect(controller.isLatestWindow('#test'), isFalse);
    controller.setViewport('#test', visible: true, atLatest: true);
    await controller.markBufferRead('#test');
    expect((await controller.buffers.load('test', '#test')).readId, isNull);
    await controller.returnToLatest('#test');
    expect(controller.isLatestWindow('#test'), isTrue);
    controller.dispose();
    await irc.dispose();
  });

  for (final tags in [true, false]) {
    test(
        'replies ${tags ? 'use IRCv3 tags' : 'fall back to quoting'} and round-trip metadata',
        () async {
      final irc = ReplySocket(tags);
      final controller =
          IrcSessionController(server: config, irc: irc, initialize: false);
      final parent = await add('original text', msgid: 'parent/1');
      expect((await controller.sendReply('#test', 'answer', parent)).isSent,
          isTrue);
      if (tags) {
        expect(irc.wire.single, '@+reply=parent/1 PRIVMSG #test :answer');
      } else {
        expect(irc.wire.single, contains('> <alice> original text'));
        expect(irc.wire.single, contains('answer'));
      }
      final parsed = IrcParser.parsePrivMsg(
          line:
              '@msgid=child;+draft/reply=parent/1 :bob!u@h PRIVMSG #test :answer',
          myNick: 'tester')!;
      expect(parsed.replyTo, 'parent/1');
      await storage.storeIncoming('test', '#test', parsed);
      expect(
          (await storage.findIdentity('test', '#test', msgid: 'child'))!
              .replyTo,
          'parent/1');
      expect(IrcReply.tags(parent, true), '@+reply=parent/1');
      controller.dispose();
      await irc.dispose();
    });
  }

  test(
      'bookmarks persist, inbox spans networks, and deletion cleans bookmark index',
      () async {
    final one =
        await add('mention', server: 'one', msgid: 'one', highlight: true);
    await add('direct', server: 'two', target: 'friend', msgid: 'two');
    await add('ordinary', server: 'one', msgid: 'three');
    await history.setBookmark(one.id!, true);
    expect(await history.bookmarked(one.id!), isTrue);
    expect((await history.inbox(InboxFilter.allUnread)).length, 3);
    expect((await history.inbox(InboxFilter.mentionsAndDMs)).length, 2);
    expect((await history.inbox(InboxFilter.bookmarked)).single.message.id,
        one.id);
    await history.markAllRead(['one', 'two']);
    expect(await history.inbox(InboxFilter.allUnread), isEmpty);
    expect((await history.inbox(InboxFilter.bookmarked)).length, 1);
    await storage.clearMessages(serverId: 'one', target: '#test');
    expect(await history.bookmarked(one.id!), isFalse);
  });

  test(
      'memory and disk preview caches evict least-recently-used entries within budget',
      () async {
    final memory = ByteLruCache(10);
    memory.put('a', Uint8List(4));
    memory.put('b', Uint8List(4));
    memory.get('a');
    memory.put('c', Uint8List(4));
    expect(memory.get('b'), isNull);
    expect(memory.bytes, 8);
    memory.resize(3);
    expect(memory.bytes, 0);
    final disk = DiskPreviewCache(Directory(p.join(temp.path, 'cache')),
        maxBytes: 10, maxEntries: 2);
    await disk.put('a', Uint8List(4));
    await Future<void>.delayed(const Duration(milliseconds: 3));
    await disk.put('b', Uint8List(4));
    await Future<void>.delayed(const Duration(milliseconds: 3));
    await disk.get('a');
    await Future<void>.delayed(const Duration(milliseconds: 3));
    await disk.put('c', Uint8List(4));
    expect(await disk.get('b'), isNull);
    expect(await disk.get('a'), isNotNull);
    disk.maxBytes = 3;
    await disk.prune();
    expect(await disk.get('a'), isNull);
    await disk.clear();
  });

  test(
      'preview download cap rejects large payloads and a manual larger budget succeeds',
      () async {
    var calls = 0;
    final loader = PreviewLoader(
        client: MockClient((_) async {
          calls++;
          return http.Response.bytes(List.filled(2048, 65), 200,
              headers: {'content-type': 'image/png'});
        }),
        disk: DiskPreviewCache(Directory(p.join(temp.path, 'previews'))));
    final blocked =
        await loader.load('https://example.test/large', maxBytes: 1024);
    expect(blocked.tooLarge, isTrue);
    expect(blocked.data, isNull);
    expect(blocked.length, 2048);
    final allowed =
        await loader.load('https://example.test/large', maxBytes: 4096);
    expect(allowed.data!.length, 2048);
    await loader.load('https://example.test/large', maxBytes: 4096);
    expect(calls, 2);
    await loader.clear();
    expect(loader.memory.bytes, 0);
  });

  testWidgets(
      'previews disabled means zero downloads until the message is tapped',
      (tester) async {
    var calls = 0;
    final loader = PreviewLoader(
        client: MockClient((_) async {
          calls++;
          return http.Response('<title>Loaded</title>', 200,
              headers: {'content-type': 'text/html'});
        }),
        disk: DiskPreviewCache(Directory(p.join(temp.path, 'tap'))));
    await tester.pumpWidget(app(MediaPreview(
        url: 'https://example.test/page', autoLoad: false, loader: loader)));
    await settle(tester);
    expect(calls, 0);
    expect(find.text('Load preview'), findsOneWidget);
    await tester.tap(find.text('Load preview'));
    await settle(tester);
    expect(calls, 1);
    expect(find.text('Loaded'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('reply preview resolves and opens the parent', (tester) async {
    late ChatMessage parent;
    await tester.runAsync(() async {
      parent = await add('parent snippet', msgid: 'parent');
    });
    ChatMessage? opened;
    await tester.pumpWidget(app(ReplyPreview(
        server: 'test',
        target: '#test',
        parentId: 'parent',
        onOpen: (m) => opened = m)));
    await settle(tester);
    expect(find.text('alice: parent snippet'), findsOneWidget);
    await tester.tap(find.text('alice: parent snippet'));
    expect(opened!.id, parent.id);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'jumping to an unloaded result renders and highlights the exact row',
      (tester) async {
    late ChatMessage anchor;
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    await tester.runAsync(() async {
      for (var i = 0; i < 120; i++) {
        final message = await add('history row $i',
            time: DateTime.utc(2026).add(Duration(seconds: i)), msgid: 'row$i');
        if (i == 5) anchor = message;
      }
      await controller.openTarget('#test');
    });
    await tester.pumpWidget(
        app(ChatScreen(controller: controller, channelName: '#test')));
    await settle(tester);
    await tester.runAsync(() => controller.openSearchResult(MessageSearchResult(
        serverId: 'test', target: '#test', message: anchor)));
    await settle(tester);
    final row = find.byWidgetPredicate(
        (widget) => widget is ChatBubble && widget.message.id == anchor.id);
    expect(row, findsOneWidget);
    expect(tester.widget<ChatBubble>(row).highlighted, isTrue);
    expect(tester.getRect(row).top, greaterThanOrEqualTo(0));
    expect(tester.getRect(row).top, lessThan(tester.view.physicalSize.height));
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    controller.dispose();
    await irc.dispose();
  });

  testWidgets(
      'metered networks defer automatic downloads until an explicit tap',
      (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('vittix_irc/network'), (_) async => true);
    var downloads = 0;
    final loader = PreviewLoader(
        client: MockClient((_) async {
          downloads++;
          return http.Response('<title>Metered preview</title>', 200);
        }),
        disk: DiskPreviewCache(Directory(p.join(temp.path, 'metered'))));
    await tester.pumpWidget(app(MediaPreview(
        url: 'https://example.test/metered', autoLoad: true, loader: loader)));
    await settle(tester);
    expect(downloads, 0);
    await tester.tap(find.text('Load preview'));
    await settle(tester);
    expect(downloads, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('per-buffer notification editor saves mute and timed snooze',
      (tester) async {
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => NotificationPreferencesScreen(
                                controller: controller, target: '#test'))),
                    child: const Text('Configure'))))));
    await tester.tap(find.text('Configure'));
    await settle(tester);
    await tester.tap(find.text('Mentions and keywords only'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Muted').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('15 minutes'));
    await tester.tap(find.text('Save notification rules'));
    await settle(tester);
    final rule = await tester
        .runAsync(() => controller.notificationRules.load('test', '#test'));
    expect(rule!.mode, NotificationMode.muted);
    expect(rule.snoozed(), isTrue);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    await irc.dispose();
  });

  testWidgets(
      'unified inbox filters networks and mark-all clears unread but keeps bookmarks',
      (tester) async {
    await tester.runAsync(() async {
      await ServerStorageService()
          .saveServers([config, config.copyWith(id: 'two', name: 'Second')]);
      final first = await add('highlight', highlight: true);
      await history.setBookmark(first.id!, true);
      await add('DM', server: 'two', target: 'friend');
    });
    await tester.pumpWidget(app(const MentionsHubScreen()));
    await settle(tester);
    expect(find.textContaining('Second · friend'), findsOneWidget);
    expect(find.text('All Unread'), findsOneWidget);
    await tester.tap(find.byTooltip('Mark all read'));
    await settle(tester);
    expect(find.text('You’re all caught up'), findsOneWidget);
    await tester.tap(find.text('Bookmarked'));
    await settle(tester);
    expect(find.textContaining('alice: highlight'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('search exposes scope and sender/date filters', (tester) async {
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    await tester.pumpWidget(app(
        GlobalMessageSearchScreen(controller: controller, target: '#test')));
    expect(find.text('Current buffer'), findsOneWidget);
    await tester.tap(find.text('Sender, target and dates'));
    await tester.pumpAndSettle();
    expect(find.text('Sender (exact nickname)'), findsOneWidget);
    expect(find.text('Choose date range'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    await irc.dispose();
  });

  testWidgets('guided setup keeps nickname primary and authentication advanced',
      (tester) async {
    await tester.pumpWidget(app(const AddServerScreen(existingServer: config)));
    await settle(tester);
    expect(find.text('Nickname'), findsOneWidget);
    expect(find.text('Advanced authentication & connection'), findsOneWidget);
    await tester
        .ensureVisible(find.text('Advanced authentication & connection'));
    await tester.tap(find.text('Advanced authentication & connection'));
    await tester.pumpAndSettle();
    expect(find.text('SASL mechanism'), findsOneWidget);
    expect(find.text('Server password (PASS)'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('global PM preference still gates the default all-message rule',
      () async {
    await AppSettingsService()
        .saveSettings(const AppSettings(privateMessageNotifications: false));
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    var notifications = 0;
    controller.notificationSink = (_, __) async {
      notifications++;
    };
    await controller.reloadSettings();
    await controller.handleLine(':alice!u@h PRIVMSG tester :hello tester');
    expect(notifications, 0);
    controller.dispose();
    await irc.dispose();
  });

  testWidgets('expanded history filters fit a narrow phone above the keyboard',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!),
        home: GlobalMessageSearchScreen(
            controller: controller, target: '#test')));
    await tester.tap(find.text('Sender, target and dates'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Choose date range'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    await irc.dispose();
  });
}
