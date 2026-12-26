import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vittix_irc/core/batch_registry.dart';
import 'package:vittix_irc/core/irc_parser.dart';
import 'package:vittix_irc/core/irc_socket_service.dart';
import 'package:vittix_irc/models/buffer_state.dart';
import 'package:vittix_irc/models/chat_message.dart';
import 'package:vittix_irc/services/app_database.dart';
import 'package:vittix_irc/services/buffer_state_store.dart';
import 'package:vittix_irc/services/sqlite_message_storage_service.dart';
import 'package:vittix_irc/state/irc_session_controller.dart';
import 'package:vittix_irc/state/upload_controller.dart';
import 'package:vittix_irc/widgets/message_input.dart';
import 'package:vittix_irc/screens/chat/chat_screen.dart';
import 'messaging_reliability_test.dart' show config;

class EchoSocket extends IrcSocketService {
  final List<String> sent = [];
  @override
  bool get isRegistered => true;
  @override
  bool hasCapability(String name) => name == 'echo-message';
  @override
  Future<SendResult> sendRaw(String line) async {
    sent.add(line);
    return const SendResult(SendOutcome.sent);
  }
}

void main() {
  test('conditional draft completion preserves a newer edit', () async {
    final store = BufferStateStore();
    await store.saveDraft(
        's', '#a', 'sending', const TextSelection.collapsed(offset: 3));
    await store.saveDraft(
        's', '#a', 'new edit', const TextSelection.collapsed(offset: 4));
    await store.replaceDraftIfMatches('s', '#a', 'sending', '');
    expect((await store.load('s', '#a')).draft, 'new edit');
  });
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  final storage = SqliteMessageStorageService();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('virc_continuity_');
    await databaseFactory.setDatabasesPath(temp.path);
  });
  tearDown(() async {
    await AppDatabase.instance.close();
  });

  test('advertised continuity capabilities are requested and ACK tracked',
      () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = server.first;
    final irc = IrcSocketService(sendInterval: Duration.zero);
    final connecting =
        irc.connect(config.copyWith(host: '127.0.0.1', port: server.port));
    final peer = await accepted;
    final requests = <String>[];
    final negotiated = Completer<void>();
    peer
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      if (line.startsWith('CAP REQ :')) {
        final name = line.substring(9);
        requests.add(name);
        peer.write(':server CAP tester ACK :$name\r\n');
      }
      if (line == 'CAP END' && !negotiated.isCompleted) negotiated.complete();
    });
    await connecting;
    peer.write(
        ':server CAP tester LS :server-time batch message-tags echo-message\r\n');
    await negotiated.future.timeout(const Duration(seconds: 5));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(requests, containsAll(['message-tags', 'echo-message']));
    expect(irc.hasCapability('echo-message'), isTrue);
    await irc.dispose();
    peer.destroy();
    await server.close();
  });

  test('multipart echo confirms every wire chunk without duplicate rows',
      () async {
    final irc = EchoSocket();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    await controller.sendMessage('#test', '😀 नमस्ते ' * 150);
    final lines = [...irc.sent];
    expect(lines.length, greaterThan(1));
    for (var i = 0; i < lines.length; i++) {
      await controller.handleLine('@msgid=part$i :tester!u@h ${lines[i]}');
    }
    expect(controller.messagesFor('#test').length, lines.length);
    expect(
        controller
            .messagesFor('#test')
            .every((m) => m.delivery == MessageDelivery.confirmed),
        isTrue);
    controller.dispose();
    await irc.dispose();
  });

  test('concurrent read-marker updates cannot move backward', () async {
    final store = BufferStateStore();
    final newer = ChatMessage(
        sender: 'n',
        target: '#test',
        text: 'new',
        time: DateTime.utc(2026, 2),
        id: 2);
    final older = ChatMessage(
        sender: 'n',
        target: '#test',
        text: 'old',
        time: DateTime.utc(2026),
        id: 1);
    await Future.wait([
      store.markRead('s', '#test', newer),
      store.markRead('s', '#test', older)
    ]);
    expect((await store.load('s', '#test')).readId, 2);
  });

  testWidgets(
      'chat restores a saved anchor and shows the unread boundary without marking history read',
      (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final channel in [
      'vittix_irc/volume_keys',
      'vittix_irc/volume_keys/events',
      'receive_sharing_intent/events-media'
    ]) {
      messenger.setMockMethodCallHandler(
          MethodChannel(channel), (_) async => null);
    }
    final saved = <ChatMessage>[];
    await tester.runAsync(() async {
      for (var i = 0; i < 60; i++) {
        saved.add((await storage.storeIncoming(
                config.id,
                '#test',
                ChatMessage(
                    sender: 'friend',
                    target: '#test',
                    text: 'message $i',
                    time: DateTime.utc(2026).add(Duration(seconds: i)),
                    serverMsgId: '$i')))
            .$1);
      }
      final buffers = BufferStateStore();
      await buffers.markRead(config.id, '#test', saved[29]);
      await buffers.saveScroll(config.id, '#test', saved[30].id, 0,
          baseId: saved.first.id, anchorOffset: 0);
    });
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ChatScreen(controller: controller, channelName: '#test'))));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('New messages'), findsOneWidget);
    expect(
        (await tester
                .runAsync(() => controller.buffers.load(config.id, '#test')))!
            .readId,
        saved[29].id);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    await irc.dispose();
  });

  test('v2 to v3 preserves outgoing fields and rows', () async {
    final db = await openDatabase(p.join(temp.path, 'vittix_chat_history.db'),
        version: 2, onCreate: (db, _) async {
      await db.execute(
          "CREATE TABLE messages (id INTEGER PRIMARY KEY AUTOINCREMENT, server_id TEXT NOT NULL, target TEXT NOT NULL, sender TEXT NOT NULL, text TEXT NOT NULL, time TEXT NOT NULL, is_me INTEGER DEFAULT 0, is_system INTEGER DEFAULT 0, type TEXT DEFAULT 'normal', local_id TEXT, delivery TEXT DEFAULT 'sent', failure_reason TEXT)");
    });
    await db.insert('messages', {
      'server_id': 's',
      'target': '#test',
      'sender': 'me',
      'text': 'draft',
      'time': '2026-01-01T00:00:00.000',
      'local_id': 'local',
      'delivery': 'failed',
      'failure_reason': 'offline'
    });
    await db.close();
    final upgraded = await AppDatabase.instance.database;
    expect(await upgraded.getVersion(), 4);
    final row = (await upgraded.query('messages')).single;
    expect(row['local_id'], 'local');
    expect(row['delivery'], 'failed');
    expect(row['failure_reason'], 'offline');
    expect(row['server_msg_id'], isNull);
    final indexes = await upgraded.rawQuery('PRAGMA index_list(messages)');
    expect(indexes.map((r) => r['name']),
        containsAll(['idx_server_message', 'idx_message_cursor']));
  });

  test(
      'msgid dedup persists metadata and prevents repeat notifications after reload',
      () async {
    var notices = 0;
    final irc = IrcSocketService();
    var controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    controller.notificationSink = (_, __) async {
      notices++;
    };
    const line =
        '@msgid=stable;account=friend;time=2026-01-01T00:00:00.000Z :friend!u@h PRIVMSG tester :hello';
    await controller.handleLine(line);
    await controller.handleLine(line);
    expect(notices, 1);
    expect(controller.totalUnreadCount, 1);
    controller.dispose();
    controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    controller.notificationSink = (_, __) async {
      notices++;
    };
    await controller.handleLine(':s BATCH +history chathistory friend');
    await controller.handleLine(line.replaceFirst('@', '@batch=history;'));
    await controller.handleLine(':s BATCH -history');
    expect(notices, 1);
    expect(controller.totalUnreadCount, 0);
    final saved =
        await storage.getMessages(serverId: config.id, target: 'friend');
    expect(saved.length, 1);
    expect(saved.single.account, 'friend');
    controller.dispose();
    await irc.dispose();
  });

  test('echo confirms the original row and never increments unread', () async {
    final irc = EchoSocket();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    await controller.sendMessage('#test', 'hello');
    await controller
        .handleLine('@msgid=echo;account=me :tester!u@h PRIVMSG #test :hello');
    final messages = controller.messagesFor('#test');
    expect(messages.length, 1);
    expect(messages.single.delivery, MessageDelivery.confirmed);
    expect(messages.single.serverMsgId, 'echo');
    expect(messages.single.account, 'me');
    expect(
        (await storage.getMessages(serverId: config.id, target: '#test'))
            .length,
        1);
    await controller.handleLine('@msgid=echo :tester!u@h PRIVMSG #test :hello');
    expect(controller.messagesFor('#test').length, 1);
    controller.dispose();
    await irc.dispose();
  });

  test(
      'concurrent nested history batches suppress unread and clean on disconnect',
      () async {
    final registry = BatchRegistry();
    registry.track(':s BATCH +a chathistory #a');
    registry.track(':s BATCH +b chathistory #b');
    registry.track('@batch=a :s BATCH +child netjoin');
    expect(registry.isHistory('child'), isTrue);
    expect(registry.isHistory('b'), isTrue);
    registry.track(':s BATCH -a');
    expect(registry.isHistory('b'), isTrue);
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    await controller.handleLine(':s BATCH +a chathistory friend');
    await controller.handleLine('@batch=a :s BATCH +child netsplit');
    await controller
        .handleLine('@batch=child;msgid=back :friend!u@h PRIVMSG tester :past');
    expect(controller.totalUnreadCount, 0);
    await irc.disconnect();
    await Future<void>.delayed(Duration.zero);
    expect(controller.batches.contexts, isEmpty);
    controller.dispose();
    await irc.dispose();
  });

  test('timestamp/id cursor is stable for ties and live inserts between pages',
      () async {
    final time = DateTime.utc(2026);
    for (var i = 0; i < 80; i++) {
      await storage.storeIncoming(
          's',
          '#test',
          ChatMessage(
              sender: 'friend',
              target: '#test',
              text: '$i',
              time: time,
              serverMsgId: '$i'));
    }
    final first = await storage.getMessagesPage(
        serverId: 's', target: '#test', limit: 30);
    await storage.storeIncoming(
        's',
        '#test',
        ChatMessage(
            sender: 'friend',
            target: '#test',
            text: 'live',
            time: time,
            serverMsgId: 'live'));
    final second = await storage.getMessagesPage(
        serverId: 's',
        target: '#test',
        limit: 30,
        before: MessageCursor.from(first.first));
    final third = await storage.getMessagesPage(
        serverId: 's',
        target: '#test',
        limit: 30,
        before: MessageCursor.from(second.first));
    final all = [...third, ...second, ...first];
    expect(all.map((m) => m.id).toSet().length, 80);
    expect(
        all.map((m) => m.text), orderedEquals(List.generate(80, (i) => '$i')));
  });

  test(
      'draft selection, scroll and read markers survive store/controller reload',
      () async {
    final store = BufferStateStore();
    await store.saveDraft('s', '#Test', 'नमस्ते hello',
        const TextSelection(baseOffset: 3, extentOffset: 8));
    await store.saveScroll('s', '#test', 12, 481.5);
    final message = (await storage.storeIncoming(
            's',
            '#test',
            ChatMessage(
                sender: 'f',
                target: '#test',
                text: 'read',
                time: DateTime.utc(2026),
                serverMsgId: 'read')))
        .$1;
    await store.markRead('s', '#test', message);
    final restored = await BufferStateStore().load('s', '#test');
    expect(restored.draft, 'नमस्ते hello');
    expect(restored.selection.baseOffset, 3);
    expect(restored.selection.extentOffset, 8);
    expect(restored.scrollId, 12);
    expect(restored.scrollOffset, 481.5);
    expect(restored.includes(message), isTrue);
    final untouched = await store.load('other', '#test');
    expect(untouched.draft, isEmpty);
  });

  test(
      'read markers suppress older live playback and only advance at visible latest',
      () async {
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    var notices = 0;
    controller.notificationSink = (_, __) async {
      notices++;
    };
    final old = (await storage.storeIncoming(
            config.id,
            'friend',
            ChatMessage(
                sender: 'friend',
                target: 'friend',
                text: 'read',
                time: DateTime.utc(2026, 2),
                serverMsgId: 'read')))
        .$1;
    await controller.buffers.markRead(config.id, 'friend', old);
    await controller.handleLine(
        '@msgid=older;time=2026-01-01T00:00:00.000Z :friend!u@h PRIVMSG tester :old playback');
    expect(notices, 0);
    expect(controller.totalUnreadCount, 0);
    controller.setViewport('friend', visible: true, atLatest: false);
    await controller.handleLine(
        '@msgid=new;time=2026-03-01T00:00:00.000Z :friend!u@h PRIVMSG tester :new');
    expect(
        (await controller.buffers.load(config.id, 'friend')).readMsgId, 'read');
    controller.setViewport('friend',
        visible: true, atLatest: true, foreground: false);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(
        (await controller.buffers.load(config.id, 'friend')).readMsgId, 'read');
    controller.setViewport('friend', visible: true, atLatest: true);
    await controller.markBufferRead('friend');
    expect(
        (await controller.buffers.load(config.id, 'friend')).readMsgId, 'new');
    controller.dispose();
    await irc.dispose();
  });

  testWidgets(
      'composer restores per-target drafts and selection after buffer switch',
      (tester) async {
    final store = BufferStateStore();
    final uploads = UploadController();
    await tester.runAsync(() => store.saveDraft('s', '#a', 'saved draft',
        const TextSelection(baseOffset: 2, extentOffset: 6)));
    Widget app(String target) => MaterialApp(
        home: Scaffold(
            body: MessageInput(
                key: ValueKey(target),
                hintText: 'Message',
                commandSuggestions: const [],
                nickSuggestions: const [],
                onSend: (_) async => const SendResult(SendOutcome.sent),
                draftStore: store,
                serverId: 's',
                target: target,
                uploadController: uploads)));
    await tester.pumpWidget(app('#a'));
    for (var tick = 0; tick < 4; tick++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
    }
    var field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, 'saved draft');
    expect(field.controller!.selection.baseOffset, 2);
    await tester.enterText(find.byType(TextField), 'changed');
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    });
    await tester.pumpWidget(app('#b'));
    await tester.pumpWidget(app('#a'));
    for (var tick = 0; tick < 4; tick++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
    }
    field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, 'changed');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    });
    expect(
        (await tester.runAsync(() => store.load('s', '#a')))!.draft, isEmpty);
    await tester.pumpWidget(const SizedBox());
    uploads.dispose();
  });

  test('IRCv3 message metadata parses and round-trips', () {
    final message = IrcParser.parsePrivMsg(
        line: '@msgid=AbC;account=account :n!u@h PRIVMSG #test :hello',
        myNick: 'me')!;
    expect(message.serverMsgId, 'AbC');
    expect(ChatMessage.fromJson(message.toJson()).account, 'account');
  });
}
