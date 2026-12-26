import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vittix_irc/core/irc_socket_service.dart';
import 'package:vittix_irc/models/chat_message.dart';
import 'package:vittix_irc/models/server_config.dart';
import 'package:vittix_irc/services/app_database.dart';
import 'package:vittix_irc/services/history_repository.dart';
import 'package:vittix_irc/services/sqlite_message_storage_service.dart';
import 'package:vittix_irc/state/irc_session_controller.dart';
import 'package:vittix_irc/state/upload_controller.dart';
import 'package:vittix_irc/widgets/message_input.dart';

/// Real TCP, real SQLite and the production protocol/controller stack; no ircd,
/// device, Gradle or external network is needed to run these integration tests.
class LoopbackIrc {
  final ServerSocket listener;
  final List<Socket> peers = [];
  final List<StreamSubscription<String>> subscriptions = [];
  final List<String> wire = [];
  late final StreamSubscription<Socket> _connections;
  bool dropNextMessage = false;
  int _messageId = 0;
  LoopbackIrc._(this.listener) {
    _connections = listener.listen((socket) {
      peers.add(socket);
      var welcomed = false;
      subscriptions.add(socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        wire.add(line);
        void send(String value) => socket.write('$value\r\n');
        if (line == 'CAP LS 302') {
          send(
              ':s CAP tester LS :server-time batch message-tags echo-message labeled-response sasl=PLAIN');
        } else if (line.startsWith('CAP REQ :')) {
          send(':s CAP tester ACK :${line.substring(9)}');
        } else if (line == 'AUTHENTICATE PLAIN') {
          send('AUTHENTICATE +');
        } else if (line.startsWith('AUTHENTICATE ') &&
            line != 'AUTHENTICATE *') {
          send(':s 903 tester :SASL authentication successful');
        } else if (line == 'CAP END' && !welcomed) {
          welcomed = true;
          send(':s 001 tester :Welcome');
          send(':s 005 tester CHANTYPES=#& :supported');
        } else if (line.startsWith('JOIN ')) {
          send(':tester!u@h JOIN ${line.substring(5)}');
        } else if (line.startsWith('NAMES ')) {
          send(':s 353 tester = ${line.substring(6)} :@tester alice');
          send(':s 366 tester ${line.substring(6)} :End of names');
        } else if (line.contains('PRIVMSG ')) {
          if (dropNextMessage) {
            dropNextMessage = false;
            socket.destroy();
            return;
          }
          final command = line.substring(line.indexOf('PRIVMSG '));
          final tag = line.startsWith('@')
              ? '${line.split(' ').first.substring(1)};'
              : '';
          send('@${tag}msgid=echo-${_messageId++} :tester!u@h $command');
        }
      }, onError: (Object _) {}));
    });
  }
  static Future<LoopbackIrc> start() async =>
      LoopbackIrc._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));
  void send(String line) => peers.last.write('$line\r\n');
  Future<void> close() async {
    for (final peer in peers) {
      peer.destroy();
    }
    for (final sub in subscriptions) {
      await sub.cancel();
    }
    await _connections.cancel();
    await listener.close();
  }
}

Future<void> waitFor(bool Function() ready) async {
  final deadline = DateTime.now().add(const Duration(seconds: 8));
  while (!ready()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('Lifecycle step timed out');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LoopbackIrc server;
  late IrcSocketService socket;
  late IrcSessionController session;
  late ServerConfig config;
  final history = HistoryRepository();
  final storage = SqliteMessageStorageService();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final directory = await Directory.systemTemp.createTemp('virc_lifecycle_');
    await databaseFactory.setDatabasesPath(directory.path);
    for (final name in [
      'vittix_irc/volume_keys',
      'vittix_irc/volume_keys/events',
      'receive_sharing_intent/events-media'
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), (_) async => null);
    }
    server = await LoopbackIrc.start();
    config = ServerConfig(
        id: 'integration',
        name: 'Loopback',
        host: '127.0.0.1',
        port: server.listener.port,
        useTls: false,
        nickname: 'tester',
        username: 'tester',
        realName: 'Test',
        defaultChannel: '#test',
        useSasl: true,
        password: 'secret',
        saslMechanism: 'PLAIN');
    socket = IrcSocketService(sendInterval: const Duration(milliseconds: 35));
    session = IrcSessionController(
        server: config,
        irc: socket,
        activeMessageLimit: 64,
        inactiveMessageLimit: 16);
    session.notificationSink = (_, __) async {};
    await session.initialized;
  });
  tearDown(() async {
    session.dispose();
    await socket.dispose();
    await server.close();
    await session.protocol.dispatcher.drained;
    await AppDatabase.instance.close();
  });
  Future<void> connect() async {
    await session.reconnect();
    await waitFor(() =>
        socket.isRegistered && session.usersFor('#test').contains('alice'));
    await session.protocol.dispatcher.drained;
    await waitFor(() =>
        server.wire.any((line) => line.startsWith('CHATHISTORY AFTER #test ')));
  }

  test(
      'TCP SASL -> welcome -> playback/dedup -> reply/bookmark -> cross-network jump',
      () async {
    await connect();
    expect(socket.hasCapability('labeled-response'), isTrue);
    expect(server.wire, contains('AUTHENTICATE PLAIN'));
    expect(
        server.wire.any((line) => line.startsWith('CHATHISTORY AFTER #test ')),
        isTrue);
    server.send(':s BATCH +history chathistory #test');
    server.send(
        '@batch=history;msgid=parent;time=2026-01-01T00:00:00.000Z :alice!u@h PRIVMSG #test :historical parent');
    server.send(':s BATCH -history');
    server.send(
        '@msgid=parent;time=2026-01-01T00:00:00.000Z :alice!u@h PRIVMSG #test :historical parent');
    await waitFor(() =>
        session.messagesFor('#test').any((m) => m.serverMsgId == 'parent'));
    await session.protocol.dispatcher.drained;
    expect(
        (await history.search(query: 'historical', serverId: config.id)).length,
        1);
    expect(session.totalUnreadCount, 0);
    final parent = (await history.search(query: 'historical')).single.message;
    expect(
        (await session.sendReply('#test', 'reply from tester', parent)).isSent,
        isTrue);
    await waitFor(() => session.messagesFor('#test').any((m) =>
        m.replyTo == 'parent' && m.delivery == MessageDelivery.confirmed));
    await history.setBookmark(parent.id!, true);
    expect(await history.bookmarked(parent.id!), isTrue);
    await storage.storeIncoming(
        'other',
        '#elsewhere',
        ChatMessage(
            sender: 'bob',
            target: '#elsewhere',
            text: 'cross-network needle',
            time: DateTime.utc(2025),
            serverMsgId: 'remote'));
    final other = IrcSessionController(
        server: config.copyWith(id: 'other'),
        irc: IrcSocketService(),
        initialize: false);
    try {
      final result = (await history.search(query: 'needle')).single;
      expect(result.serverId, 'other');
      await other.openSearchResult(result);
      expect(other.highlightedMessageId, result.message.id);
      expect(other.messagesFor('#elsewhere').single.serverMsgId, 'remote');
    } finally {
      other.dispose();
      await other.irc.dispose();
    }
  });

  testWidgets(
      'mid-send loss preserves draft; reconnect/retry confirms and clears it',
      (tester) async {
    await tester.runAsync(connect);
    final upload = UploadController();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MessageInput(
                hintText: 'Message #test',
                commandSuggestions: const [],
                nickSuggestions: const [],
                onSend: (text) => session.sendMessage('#test', text),
                draftStore: session.buffers,
                serverId: config.id,
                target: '#test',
                uploadController: upload))));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pump();
    final text = List.filled(120, 'unicode 😀 ').join();
    await tester.enterText(find.byType(TextField), text);
    server.dropNextMessage = true;
    await tester.runAsync(() async {
      await tester.tap(find.byIcon(Icons.send));
    });
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      await tester.pump(const Duration(milliseconds: 100));
    }
    final remaining =
        tester.widget<TextField>(find.byType(TextField)).controller!.text;
    expect(remaining, isNotEmpty);
    expect(
        session
            .messagesFor('#test')
            .any((m) => m.delivery == MessageDelivery.failed),
        isTrue);
    expect(
        (await tester.runAsync(() => session.buffers.load(config.id, '#test')))!
            .draft,
        remaining);
    await tester.runAsync(connect);
    await tester.runAsync(() async {
      await tester.tap(find.byIcon(Icons.send));
    });
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    expect(
        session
            .messagesFor('#test')
            .any((m) => m.delivery == MessageDelivery.confirmed),
        isTrue);
    expect(
        (await tester.runAsync(() => session.buffers.load(config.id, '#test')))!
            .draft,
        isEmpty);
    await tester.pumpWidget(const SizedBox());
    upload.dispose();
  });

  test(
      'burst ingestion evicts both buffers; cursor reload has no missing or duplicate rows',
      () async {
    await connect();
    for (var i = 0; i < 400; i++) {
      await session.handleLine(
          '@msgid=burst-$i;time=2026-04-01T00:00:00.000Z :alice!u@h PRIVMSG ${i.isEven ? '#test' : '#background'} :burst $i');
    }
    expect(session.messagesFor('#test').length, 64);
    expect(session.messagesFor('#background').length, 16);
    expect(
        (await storage.getMessagesPage(
                serverId: config.id, target: '#test', limit: 500))
            .length,
        200);
    final seen = <int>{};
    seen.addAll(session.messagesFor('#test').map((m) => m.id!));
    while (session.hasMoreHistory('#test')) {
      await session.loadOlderMessages('#test');
      expect(session.messagesFor('#test').length, lessThanOrEqualTo(64));
      seen.addAll(session.messagesFor('#test').map((m) => m.id!));
    }
    expect(seen.length, 200);
    expect(session.isLatestWindow('#test'), isFalse);
    await session.returnToLatest('#test');
    expect(session.messagesFor('#test').last.serverMsgId, 'burst-398');
    expect(session.isLatestWindow('#test'), isTrue);
  });
}
