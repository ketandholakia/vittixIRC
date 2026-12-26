import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vittix_irc/core/irc_socket_service.dart';
import 'package:vittix_irc/core/outbound_send_queue.dart';
import 'package:vittix_irc/models/chat_message.dart';
import 'package:vittix_irc/screens/chat/widgets/chat_timeline.dart';
import 'package:vittix_irc/screens/chat/widgets/conversation_header.dart';
import 'package:vittix_irc/services/app_database.dart';
import 'package:vittix_irc/services/sqlite_message_storage_service.dart';
import 'package:vittix_irc/state/coordinators/session_line_dispatcher.dart';
import 'package:vittix_irc/state/irc_session_controller.dart';
import 'package:vittix_irc/widgets/chat_workspace.dart';
import 'package:vittix_irc/widgets/scoped_builder.dart';
import 'messaging_reliability_test.dart' show config;

class DelayedEchoSocket extends IrcSocketService {
  @override
  bool get isRegistered => true;
  @override
  bool hasCapability(String name) => name == 'echo-message';
  @override
  Future<SendResult> sendRaw(String line) async =>
      const SendResult(SendOutcome.sent);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final temp = await Directory.systemTemp.createTemp('virc_maintainability_');
    await databaseFactory.setDatabasesPath(temp.path);
    for (final name in [
      'vittix_irc/volume_keys',
      'vittix_irc/volume_keys/events',
      'receive_sharing_intent/events-media'
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), (_) async => null);
    }
  });
  tearDown(() async {
    await AppDatabase.instance.close();
  });

  test('dispatcher invalidates queued work and recovers after a handler error',
      () async {
    final held = Completer<void>();
    final seen = <String>[];
    final dispatcher = SessionLineDispatcher((line) async {
      seen.add(line);
      if (line == 'held') await held.future;
      if (line == 'bad') throw StateError('invalid event');
    });
    final first = dispatcher.enqueue('held');
    await Future<void>.delayed(Duration.zero);
    final stale = dispatcher.enqueue('stale');
    dispatcher.reset();
    held.complete();
    await Future.wait([first, stale]);
    await expectLater(dispatcher.enqueue('bad'), throwsStateError);
    await dispatcher.enqueue('next');
    dispatcher.dispose();
    await dispatcher.enqueue('disposed');
    expect(seen, ['held', 'bad', 'next']);
  });

  test('queue abort cancels the pacing timer and urgent traffic bypasses it',
      () async {
    final queue = OutboundSendQueue(const Duration(minutes: 1));
    final wire = <String>[];
    Future<SendResult> send(String value, {bool urgent = false}) =>
        queue.send([value],
            urgent: urgent,
            valid: () => true,
            write: (line) async {
              wire.add(line);
            },
            onError: () {});
    await send('first');
    final pending = send('second');
    await Future<void>.delayed(Duration.zero);
    expect(queue.hasPendingTimer, isTrue);
    await send('PONG', urgent: true);
    queue.abort();
    expect((await pending).outcome, SendOutcome.notConnected);
    expect(queue.hasPendingTimer, isFalse);
    expect(wire, ['first', 'PONG']);
  });

  test(
      'echo confirmation survives window eviction and disposal clears its timer',
      () async {
    final socket = DelayedEchoSocket();
    final session = IrcSessionController(
        server: config,
        irc: socket,
        initialize: false,
        activeMessageLimit: 2,
        inactiveMessageLimit: 1);
    await session.openTarget('#test');
    await session.sendMessage('#test', 'outgoing');
    final sent = session.messagesFor('#test').single;
    for (var i = 0; i < 8; i++) {
      await session.acceptIncoming(
          '#test',
          ChatMessage(
              sender: 'alice',
              target: '#test',
              text: 'new $i',
              time: DateTime.now(),
              serverMsgId: 'new-$i'));
    }
    expect(session.messagesFor('#test').any((m) => m.localId == sent.localId),
        isFalse);
    await session.acceptIncoming(
        '#test',
        ChatMessage(
            sender: 'tester',
            target: '#test',
            text: 'outgoing',
            time: DateTime.now(),
            isMe: true,
            serverMsgId: 'confirmed'));
    final persisted = await SqliteMessageStorageService()
        .findIdentity(config.id, '#test', localId: sent.localId);
    expect(persisted!.delivery, MessageDelivery.confirmed);
    expect(persisted.serverMsgId, 'confirmed');
    expect(session.outbound.hasEchoTimer, isTrue);
    session.dispose();
    expect(session.outbound.pendingEchoCount, 0);
    expect(session.outbound.hasEchoTimer, isFalse);
    await socket.dispose();
  });

  testWidgets('scoped builder ignores noise and unrelated parent rebuilds',
      (tester) async {
    final source = ValueNotifier<int>(0);
    var builds = 0;
    Widget tree() => MaterialApp(
        home: ScopedBuilder(
            source: source,
            select: () => source.value.isEven,
            builder: (_, value) {
              builds++;
              return Text('$value');
            }));
    await tester.pumpWidget(tree());
    source.value = 2;
    await tester.pump();
    expect(builds, 1);
    await tester.pumpWidget(tree());
    expect(builds, 1);
    source.value = 3;
    await tester.pump();
    expect(builds, 2);
    await tester.pumpWidget(const SizedBox());
    source.dispose();
  });

  testWidgets(
      'background, typing and read changes preserve active timeline/header/other tiles',
      (tester) async {
    tester.view.physicalSize = const Size(1024, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final socket = IrcSocketService();
    final session =
        IrcSessionController(server: config, irc: socket, initialize: false);
    session.notificationSink = (_, __) async {};
    await tester.runAsync(() async {
      await session.openTarget('#background');
      await session.openTarget('#test');
    });
    await tester.pumpWidget(MaterialApp(
        home: ChatWorkspace(
            controller: session,
            members: () => const SizedBox(),
            onJoin: () {},
            onBrowse: () {},
            onSettings: () async {})));
    for (var i = 0; i < 15; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
      await tester.pump(const Duration(milliseconds: 100));
    }
    final timeline = tester.widget<ChatTimeline>(find.byType(ChatTimeline));
    final header =
        tester.widget<ConversationHeader>(find.byType(ConversationHeader));
    final activeTile =
        tester.widget<ListTile>(find.widgetWithText(ListTile, '#test'));
    await tester.enterText(find.byType(TextField).last, 'draft');
    await tester.pump();
    expect(
        identical(timeline, tester.widget(find.byType(ChatTimeline))), isTrue);
    await tester.runAsync(() async {
      await session.handleLine(
          '@msgid=bg :alice!u@h PRIVMSG #background :tester highlighted');
      await session.handleLine(':s 353 tester = #background :@alice bob');
      await session.handleLine('@+typing=active :alice!u@h TAGMSG #test');
      await session.markReadExplicit('#background');
    });
    await tester.pump();
    expect(
        identical(timeline, tester.widget(find.byType(ChatTimeline))), isTrue);
    expect(identical(header, tester.widget(find.byType(ConversationHeader))),
        isTrue);
    expect(
        identical(
            activeTile, tester.widget(find.widgetWithText(ListTile, '#test'))),
        isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    session.dispose();
    await socket.dispose();
  });

  testWidgets('disposing during initialization cannot resurrect session timers',
      (tester) async {
    final socket = IrcSocketService();
    final session = IrcSessionController(server: config, irc: socket);
    session.dispose();
    await tester.runAsync(() => session.initialized);
    await tester.pump(const Duration(minutes: 5));
    expect(session.outbound.hasEchoTimer, isFalse);
    expect(tester.takeException(), isNull);
    await socket.dispose();
  });
}
