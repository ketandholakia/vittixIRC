import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vittix_irc/core/irc_socket_service.dart';
import 'package:vittix_irc/core/irc_message_splitter.dart';
import 'package:vittix_irc/models/chat_message.dart';
import 'package:vittix_irc/models/server_config.dart';
import 'package:vittix_irc/services/sqlite_message_storage_service.dart';
import 'package:vittix_irc/state/irc_session_controller.dart';
import 'package:vittix_irc/state/upload_controller.dart';
import 'package:vittix_irc/widgets/message_input.dart';

class TestSocket implements Socket {
  final List<String> wire = [];
  final List<DateTime> times = [];
  final Completer<void> finished = Completer<void>();
  bool failAdd = false;
  bool failFlush = false;
  @override
  Future<void> get done => finished.future;
  @override
  void add(List<int> bytes) {
    if (failAdd) throw const SocketException('closed');
    wire.add(utf8.decode(bytes));
    times.add(DateTime.now());
  }

  @override
  Future<void> flush() async {
    if (failFlush) throw const SocketException('flush failed');
  }

  @override
  void destroy() {
    if (!finished.isCompleted) finished.complete();
  }

  @override
  Future<void> close() async {
    destroy();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MemoryMessages extends SqliteMessageStorageService {
  final List<ChatMessage> saved = [];
  @override
  Future<void> addMessage(
      {required String serverId,
      required String target,
      required ChatMessage message}) async {
    saved.add(message);
  }

  @override
  Future<void> updateDelivery(String serverId, ChatMessage message) async {
    final i = saved.indexWhere((m) => m.localId == message.localId);
    saved[i] = message;
  }

  @override
  Future<DateTime?> getLastMessageTime(
          {required String serverId, required String target}) async =>
      DateTime.utc(2026, 1, 2);
}

const config = ServerConfig(
    id: 'test',
    name: 'Test',
    host: 'localhost',
    port: 6667,
    useTls: false,
    nickname: 'tester',
    username: 'user',
    realName: 'Tester',
    defaultChannel: '#test');

void main() {
  test('asynchronous sink.done errors are handled and block future sends',
      () async {
    final irc = IrcSocketService();
    final socket = TestSocket();
    irc.attachSocket(socket, registered: true);
    socket.finished.completeError(const SocketException('late failure'));
    await Future<void>.delayed(Duration.zero);
    expect((await irc.sendRaw('PRIVMSG #test :hello')).outcome,
        SendOutcome.notConnected);
    await irc.dispose();
  });

  test('controller retains only unsent remainder after a partial send',
      () async {
    final irc =
        IrcSocketService(sendInterval: const Duration(milliseconds: 100));
    final socket = TestSocket();
    irc.attachSocket(socket, registered: true);
    final storage = MemoryMessages();
    final controller = IrcSessionController(
        server: config, irc: irc, messageStorage: storage, initialize: false);
    final text = 'hello 😀 ' * 150;
    final send = controller.sendMessage('#test', text);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await irc.disconnect(sendQuit: false);
    final result = await send;
    expect(result.isSent, isFalse);
    final sent =
        socket.wire.single.substring(socket.wire.single.indexOf(' :') + 2);
    expect(sent.substring(0, sent.length - 2) + result.unsentText!, text);
    expect(
        storage.saved
            .where((m) => m.delivery == MessageDelivery.failed)
            .single
            .text,
        result.unsentText);
    controller.dispose();
    await irc.dispose();
  });

  test('CTCP actions and tagged messages split into valid complete frames',
      () async {
    final irc = IrcSocketService(sendInterval: Duration.zero);
    final socket = TestSocket();
    irc.attachSocket(socket, registered: true);
    final text = '👨‍👩‍👧‍👦 नमस्ते ' * 90;
    expect(
        (await irc.sendRaw(
                '@+example=yes PRIVMSG #test :\u0001ACTION $text\u0001'))
            .isSent,
        isTrue);
    final payloads = <String>[];
    for (final line in socket.wire) {
      expect(utf8.encode(line).length + 300, lessThanOrEqualTo(512));
      expect(line.startsWith('@+example=yes PRIVMSG #test :\u0001ACTION '),
          isTrue);
      expect(line.endsWith('\u0001\r\n'), isTrue);
      payloads.add(
          line.substring(line.indexOf('\u0001ACTION ') + 8, line.length - 3));
    }
    expect(payloads.join(), text);
    await irc.dispose();
  });

  testWidgets(
      'partial failure restores remainder; callback exceptions retain text',
      (tester) async {
    final uploads = UploadController();
    var throws = false;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MessageInput(
                hintText: 'Message',
                commandSuggestions: const [],
                nickSuggestions: const [],
                onSend: (_) async {
                  if (throws) throw const SocketException('unexpected');
                  return const SendResult(SendOutcome.notConnected,
                      unsentText: 'remainder', reason: 'Disconnected');
                },
                uploadController: uploads))));
    await tester.enterText(find.byType(TextField), 'prefix remainder');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'remainder');
    throws = true;
    await tester.tap(find.byIcon(Icons.send));
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'remainder');
    await tester.pumpWidget(const SizedBox());
    uploads.dispose();
  });
  test(
      'real connection becomes ready only after 001; auth failure stays blocked',
      () async {
    SharedPreferences.setMockInitialValues({});
    final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = listener.first;
    final irc = IrcSocketService(sendInterval: Duration.zero);
    final statuses = <IrcConnectionStatus>[];
    final sub = irc.status.listen(statuses.add);
    final connecting =
        irc.connect(config.copyWith(port: listener.port, host: '127.0.0.1'));
    final peer = await accepted;
    peer.listen((_) {});
    await connecting;
    expect(irc.currentStatus, IrcConnectionStatus.authenticating);
    expect((await irc.sendRaw('PRIVMSG #test :too early')).outcome,
        SendOutcome.notRegistered);
    final ready =
        irc.status.firstWhere((s) => s == IrcConnectionStatus.connected);
    peer.add(utf8.encode(':server 001 tester :Welcome\r\n'));
    await ready;
    expect(irc.isRegistered, isTrue);
    expect((await irc.sendRaw('PRIVMSG #test :ready')).isSent, isTrue);
    expect(
        statuses,
        containsAllInOrder([
          IrcConnectionStatus.connecting,
          IrcConnectionStatus.authenticating,
          IrcConnectionStatus.connected
        ]));
    await irc.dispose();
    await sub.cancel();
    peer.destroy();
    await listener.close();

    final failingListener =
        await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final failingAccepted = failingListener.first;
    final failing = IrcSocketService();
    final attempt = failing.connect(
        config.copyWith(host: '127.0.0.1', port: failingListener.port));
    final failingPeer = await failingAccepted;
    failingPeer.listen((_) {});
    await attempt;
    final authFailed =
        failing.status.firstWhere((s) => s == IrcConnectionStatus.authFailed);
    failingPeer.add(utf8.encode(
        ':server 464 tester :Bad password\r\n:server 001 tester :Welcome\r\n'));
    await authFailed;
    expect(failing.isRegistered, isFalse);
    expect((await failing.sendRaw('PRIVMSG #test :blocked')).outcome,
        SendOutcome.notRegistered);
    await failing.dispose();
    failingPeer.destroy();
    await failingListener.close();
  });

  test(
      'successful controller send persists sent status, including repeated text and slash messages',
      () async {
    final irc = IrcSocketService(sendInterval: Duration.zero);
    final socket = TestSocket();
    irc.attachSocket(socket, registered: true);
    final storage = MemoryMessages();
    final controller = IrcSessionController(
        server: config, irc: irc, messageStorage: storage, initialize: false);
    for (final text in ['same', 'same', '/msg friend hello', '/me waves']) {
      expect((await controller.sendMessage('#test', text)).isSent, isTrue);
    }
    expect(storage.saved.length, 4);
    expect(
        storage.saved.every((m) => m.delivery == MessageDelivery.sent), isTrue);
    expect(socket.wire, contains('PRIVMSG friend :hello\r\n'));
    expect(
        socket.wire, contains('PRIVMSG #test :\u0001ACTION waves\u0001\r\n'));
    controller.dispose();
    await irc.dispose();
  });

  testWidgets(
      'composer clears only successful text and keeps edits made during send',
      (tester) async {
    final uploads = UploadController();
    var pending = Completer<SendResult>();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MessageInput(
                hintText: 'Message',
                commandSuggestions: const [],
                nickSuggestions: const [],
                onSend: (_) => pending.future,
                uploadController: uploads))));
    await tester.enterText(find.byType(TextField), 'first');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'new draft');
    pending.complete(const SendResult(SendOutcome.sent));
    await tester.pump();
    expect(find.text('new draft'), findsOneWidget);
    pending = Completer<SendResult>();
    await tester.tap(find.byIcon(Icons.send));
    await tester.pump();
    pending.complete(const SendResult(SendOutcome.sent));
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    await tester.pumpWidget(const SizedBox());
    uploads.dispose();
  });
  test('disconnected and unregistered sends return explicit failures',
      () async {
    final irc = IrcSocketService();
    expect((await irc.sendRaw('PRIVMSG #test :hello')).outcome,
        SendOutcome.notConnected);
    final socket = TestSocket();
    irc.attachSocket(socket);
    expect((await irc.sendRaw('PRIVMSG #test :hello')).outcome,
        SendOutcome.notRegistered);
    expect(socket.wire, isEmpty);
    await irc.dispose();
  });

  for (final flush in [false, true]) {
    test('write failure is caught (${flush ? 'async flush' : 'sync add'})',
        () async {
      final irc = IrcSocketService();
      final socket = TestSocket()
        ..failAdd = !flush
        ..failFlush = flush;
      irc.attachSocket(socket, registered: true);
      expect((await irc.sendRaw('PRIVMSG #test :hello')).outcome,
          SendOutcome.socketError);
      expect(irc.isRegistered, isFalse);
      await irc.dispose();
    });
  }

  for (final command in ['PRIVMSG', 'NOTICE']) {
    test('$command splits Unicode, tags and prefix within 512 bytes', () {
      final text = ('नमस्ते 👨‍👩‍👧‍👦 café 😀 ' * 100);
      const hostmask = 'nick!user@example.org';
      const tags = '@+example=value';
      final chunks = IrcMessageSplitter.split(text,
          target: '#test', command: command, tags: tags, hostmask: hostmask);
      expect(chunks.join(), text);
      expect(chunks.length, greaterThan(1));
      for (final chunk in chunks) {
        expect(
            utf8.encode(':$hostmask $tags $command #test :$chunk\r\n').length,
            lessThanOrEqualTo(512));
        expect(chunk.contains('\uFFFD'), isFalse);
      }
    });
  }

  test('oversized grapheme and target fail without corrupting text', () {
    expect(
        () => IrcMessageSplitter.split('a${'\u0301' * 400}', target: '#test'),
        throwsFormatException);
    expect(() => IrcMessageSplitter.split('hello', target: '#${'x' * 500}'),
        throwsFormatException);
  });

  test('multipart and rapid sends share pacing; PONG bypasses queue', () async {
    final irc =
        IrcSocketService(sendInterval: const Duration(milliseconds: 25));
    final socket = TestSocket();
    irc.attachSocket(socket, registered: true);
    final first = irc.sendRaw('PRIVMSG #test :${'😀' * 250}');
    final second = irc.sendRaw('NOTICE #test :last');
    await irc.sendRaw('PONG :token');
    expect((await first).isSent, isTrue);
    expect((await second).isSent, isTrue);
    final dataTimes = <DateTime>[];
    for (var i = 0; i < socket.wire.length; i++) {
      expect(utf8.encode(socket.wire[i]).length, lessThanOrEqualTo(512));
      if (!socket.wire[i].startsWith('PONG')) dataTimes.add(socket.times[i]);
    }
    for (var i = 1; i < dataTimes.length; i++) {
      expect(dataTimes[i].difference(dataTimes[i - 1]).inMilliseconds,
          greaterThanOrEqualTo(20));
    }
    expect(socket.wire.last, 'NOTICE #test :last\r\n');
    await irc.dispose();
  });

  test('disconnect aborts queued chunks and returns remaining text', () async {
    final irc =
        IrcSocketService(sendInterval: const Duration(milliseconds: 100));
    final socket = TestSocket();
    irc.attachSocket(socket, registered: true);
    final send = irc.sendRaw('PRIVMSG #test :${'x' * 1000}');
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await irc.disconnect(sendQuit: false);
    final result = await send;
    expect(result.outcome, SendOutcome.notConnected);
    expect(socket.wire.length, 1);
    expect(socket.wire.first.split(' :').last.trimRight() + result.unsentText!,
        'x' * 1000);
    await irc.dispose();
  });

  for (final connected in [false, true]) {
    test(
        'controller records failed state and returns original unsent text ($connected)',
        () async {
      final irc = IrcSocketService();
      if (connected) irc.attachSocket(TestSocket());
      final storage = MemoryMessages();
      final controller = IrcSessionController(
          server: config, irc: irc, messageStorage: storage, initialize: false);
      final result = await controller.sendMessage('#test', 'keep this');
      expect(result.isSent, isFalse);
      expect(result.unsentText, 'keep this');
      expect(controller.messagesFor('#test').single.delivery,
          MessageDelivery.failed);
      expect(storage.saved.single.delivery, MessageDelivery.failed);
      controller.dispose();
      await irc.dispose();
    });
  }

  test('CHATHISTORY AFTER has exactly target, timestamp, limit', () async {
    final irc = IrcSocketService();
    final socket = TestSocket();
    irc.attachSocket(socket, registered: true);
    final controller = IrcSessionController(
        server: config,
        irc: irc,
        messageStorage: MemoryMessages(),
        initialize: false);
    await controller.requestHistoryBackfill('#test');
    // requestHistoryBackfill awaits storage, and sendRaw starts its queue asynchronously.
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(socket.wire.single,
        'CHATHISTORY AFTER #test timestamp=2026-01-02T00:00:00.000Z 100\r\n');
    controller.dispose();
    await irc.dispose();
  });

  testWidgets(
      'composer preserves text after failure and stays editable when paused',
      (tester) async {
    final uploads = UploadController();
    Future<SendResult> send(String text) async =>
        const SendResult(SendOutcome.socketError, reason: 'Connection lost');
    Widget app(String? reason) => MaterialApp(
        home: Scaffold(
            body: MessageInput(
                hintText: 'Message',
                commandSuggestions: const [],
                nickSuggestions: const [],
                onSend: send,
                pausedReason: reason,
                uploadController: uploads)));
    await tester.pumpWidget(app(null));
    await tester.enterText(find.byType(TextField), 'never lose this');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pump();
    expect(find.text('never lose this'), findsOneWidget);
    expect(find.text('Connection lost'), findsOneWidget);
    await tester.pumpWidget(app('Reconnecting — sending paused'));
    expect(find.text('never lose this'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'still editable');
    expect(find.text('still editable'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    uploads.dispose();
  });
}
