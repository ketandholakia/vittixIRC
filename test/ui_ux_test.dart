import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vittix_irc/core/irc_socket_service.dart';
import 'package:vittix_irc/models/app_settings.dart';
import 'package:vittix_irc/models/channel.dart';
import 'package:vittix_irc/models/chat_message.dart';
import 'package:vittix_irc/screens/chat/chat_shell_screen.dart';
import 'package:vittix_irc/screens/server/add_server_screen.dart';
import 'package:vittix_irc/services/app_database.dart';
import 'package:vittix_irc/services/app_settings_service.dart';
import 'package:vittix_irc/services/channel_storage_service.dart';
import 'package:vittix_irc/state/irc_session_controller.dart';
import 'package:vittix_irc/widgets/buffer_sidebar.dart';
import 'package:vittix_irc/widgets/chat_bubble.dart';
import 'package:vittix_irc/widgets/connection_banner.dart';
import 'package:vittix_irc/widgets/message_input.dart';
import 'package:vittix_irc/widgets/timeline_message.dart';
import 'messaging_reliability_test.dart' show config;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final temp = await Directory.systemTemp.createTemp('virc_ui_');
    await databaseFactory.setDatabasesPath(temp.path);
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
  });
  tearDown(() async {
    await AppDatabase.instance.close();
  });
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Widget app(Widget child, {double scale = 1}) => MaterialApp(
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale), disableAnimations: true),
          child: child!),
      home: Scaffold(body: child));
  ChatMessage message(String text,
          {String sender = 'alice',
          DateTime? time,
          bool mine = false,
          MessageDelivery delivery = MessageDelivery.sent}) =>
      ChatMessage(
          sender: sender,
          target: '#test',
          text: text,
          time: time ?? DateTime(2026, 5, 2, 12),
          isMe: mine,
          delivery: delivery);

  testWidgets(
      'connection banners expose contextual actions with accessible touch targets',
      (tester) async {
    var retry = false;
    var edit = false;
    await tester.pumpWidget(app(ConnectionBanner(
        status: IrcConnectionStatus.authFailed,
        onRetry: () => retry = true,
        onEditCredentials: () => edit = true)));
    expect(find.text('Edit credentials'), findsOneWidget);
    expect(
        tester
            .getSize(find.widgetWithText(TextButton, 'Edit credentials'))
            .height,
        greaterThanOrEqualTo(48));
    await tester.tap(find.text('Edit credentials'));
    expect(edit, isTrue);
    await tester.pumpWidget(app(ConnectionBanner(
        status: IrcConnectionStatus.disconnected,
        onRetry: () => retry = true,
        onEditCredentials: () {})));
    await tester.tap(find.text('Retry'));
    expect(retry, isTrue);
  });

  test('pinning persists for channels and PMs; density and ordering round-trip',
      () async {
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    controller.state = controller.state.copyWith(channels: const [
      Channel(name: '#room'),
      Channel(name: 'friend', isPrivate: true)
    ]);
    await controller.togglePinned('#room');
    await controller.togglePinned('friend');
    final restored = await ChannelStorageService().getChannels(config.id);
    expect(restored.length, 2);
    expect(restored.every((c) => c.pinned), isTrue);
    final preferences = const AppSettings()
        .copyWith(compactMessages: true, bufferOrder: BufferOrder.alphabetical);
    await AppSettingsService().saveSettings(preferences);
    final settings = await AppSettingsService().getSettings();
    expect(settings.compactMessages, isTrue);
    expect(settings.bufferOrder, BufferOrder.alphabetical);
    controller.dispose();
    await irc.dispose();
  });

  testWidgets(
      'sidebar separates buffers and distinguishes neutral unread from accented mentions',
      (tester) async {
    BufferOrder? selected;
    var pinned = false;
    await tester.pumpWidget(app(SizedBox(
        width: 300,
        child: BufferSidebar(
            serverName: 'Network',
            channels: const [
              Channel(name: '#room', unreadCount: 4, mentionCount: 2),
              Channel(name: 'friend', isPrivate: true)
            ],
            selected: '#room',
            order: BufferOrder.alphabetical,
            onOrderChanged: (o) => selected = o,
            onSelect: (_) {},
            onPin: (_) => pinned = true))));
    expect(find.text('Channels'), findsOneWidget);
    expect(find.text('Direct Messages'), findsOneWidget);
    expect(find.text('4 unread'), findsOneWidget);
    expect(find.text('2 mentions'), findsOneWidget);
    final unreadColor = tester.widget<Text>(find.text('4 unread')).style!.color;
    final mentionColor =
        tester.widget<Text>(find.text('2 mentions')).style!.color;
    expect(unreadColor, isNot(mentionColor));
    await tester.tap(find.byTooltip('Pin #room'));
    expect(pinned, isTrue);
    await tester.tap(find.text('Order: Alphabetical ▾'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Recent activity').last);
    await tester.pumpAndSettle();
    expect(selected, BufferOrder.recent);
  });

  for (final compact in [false, true]) {
    testWidgets(
        '${compact ? 'compact rows' : 'bubbles'} preserve grouping, dates, delivery and unread boundary',
        (tester) async {
      final first = message('first');
      final second =
          message('second', time: first.time.add(const Duration(seconds: 10)));
      var restored = false;
      await tester.pumpWidget(app(SingleChildScrollView(
          child: Column(children: [
        TimelineMessage(message: first, compact: compact, showDate: true),
        TimelineMessage(message: second, previous: first, compact: compact),
        TimelineMessage(
            message: message('failed',
                sender: 'me', mine: true, delivery: MessageDelivery.failed),
            previous: second,
            compact: compact,
            unread: true,
            onRetry: () => restored = true),
      ]))));
      expect(find.text('2026-05-02'), findsOneWidget);
      expect(find.text('New messages'), findsOneWidget);
      expect(find.text('alice'), findsOneWidget);
      expect(
          find.byType(ChatBubble), compact ? findsNothing : findsNWidgets(3));
      await tester.ensureVisible(find.text('Restore text to retry'));
      await tester.tap(find.text('Restore text to retry'));
      expect(restored, isTrue);
    });
  }

  testWidgets('membership clusters expand and collapse without motion',
      (tester) async {
    final events = List.generate(
        4,
        (i) => ChatMessage(
            sender: 'system',
            target: '#test',
            text: 'nick$i joined #test',
            time: DateTime(2026),
            isSystem: true));
    await tester.pumpWidget(app(MembershipCluster(messages: events)));
    expect(find.text('4 membership changes'), findsOneWidget);
    await tester.tap(find.text('4 membership changes'));
    await tester.pumpAndSettle();
    expect(find.text('nick0 joined #test'), findsOneWidget);
    await tester.tap(find.text('4 membership changes'));
    await tester.pumpAndSettle();
    expect(find.text('nick0 joined #test'), findsNothing);
  });

  test('manual ordering stays within each section', () async {
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    controller.state = controller.state.copyWith(channels: const [
      Channel(name: '#a'),
      Channel(name: 'friend', isPrivate: true),
      Channel(name: '#b')
    ]);
    await controller.moveChannel('#a', 1);
    expect(
        controller.state.channels.where((c) => !c.isPrivate).map((c) => c.name),
        ['#b', '#a']);
    controller.dispose();
    await irc.dispose();
  });

  test('mentions count separately and playback does not increment either badge',
      () async {
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    controller.notificationSink = (_, __) async {};
    await controller
        .handleLine('@msgid=one :alice!u@h PRIVMSG #test :hello tester');
    await controller
        .handleLine('@msgid=two :alice!u@h PRIVMSG #test :ordinary');
    await controller.handleLine(':s BATCH +history chathistory #test');
    await controller.handleLine(
        '@batch=history;msgid=old :alice!u@h PRIVMSG #test :old tester');
    final channel = controller.state.channels.single;
    expect(channel.unreadCount, 1);
    expect(channel.mentionCount, 1);
    controller.dispose();
    await irc.dispose();
  });

  testWidgets('density toggle persists and preserves the active draft',
      (tester) async {
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    controller.state = controller.state.copyWith(
        activeTarget: '#test', channels: const [Channel(name: '#test')]);
    await tester.pumpWidget(app(ChatShellScreen(controller: controller)));
    await settle(tester);
    await tester.enterText(
        find.descendant(
            of: find.byType(MessageInput), matching: find.byType(TextField)),
        'keep this draft');
    await tester.tap(find.byTooltip('More conversation actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use compact IRC rows'));
    await settle(tester);
    expect(
        (await tester.runAsync(() => AppSettingsService().getSettings()))!
            .compactMessages,
        isTrue);
    expect(find.text('keep this draft'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    controller.dispose();
    await irc.dispose();
  });

  test('date labels use local calendar days', () {
    final now = DateTime(2026, 5, 2, 10);
    expect(dateLabel(now, now: now), 'Today');
    expect(dateLabel(DateTime(2026, 5, 1), now: now), 'Yesterday');
  });

  for (final width in [360.0, 1024.0]) {
    testWidgets(
        'workspace at ${width.toInt()}dp preserves composer and adaptive navigation at 1.5x',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final irc = IrcSocketService();
      final controller =
          IrcSessionController(server: config, irc: irc, initialize: false);
      controller.state = controller.state.copyWith(
          activeTarget: '#test',
          status: IrcConnectionStatus.reconnecting,
          messagesByTarget: {
            '#test': [
              message('A longer message that wraps naturally on narrow phones.',
                  sender: 'a_very_long_nickname_without_spaces'),
              message('Delivery failed while offline',
                  mine: true, delivery: MessageDelivery.failed)
            ]
          },
          usersByChannel: const {
            '#test': ['@alice', 'bob', '+charlie']
          },
          channels: const [
            Channel(name: '#test'),
            Channel(name: 'friend', isPrivate: true)
          ]);
      await tester
          .pumpWidget(app(ChatShellScreen(controller: controller), scale: 1.5));
      await settle(tester);
      expect(find.byType(MessageInput), findsOneWidget);
      expect(find.byKey(const ValueKey('persistent-sidebar')),
          width >= 840 ? findsOneWidget : findsNothing);
      if (width >= 840) {
        await tester.tap(find.byTooltip('Toggle member list'));
        await settle(tester);
        expect(
            find.byKey(const ValueKey('persistent-members')), findsOneWidget);
      } else {
        await tester.tap(find.byTooltip('Conversations'));
        await settle(tester);
        expect(find.text('Direct Messages'), findsOneWidget);
        await tester.tap(find.byTooltip('Pin #test'));
        await settle(tester);
        expect(find.byTooltip('Unpin #test'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      controller.dispose();
      await irc.dispose();
    });
  }

  testWidgets('private chat tabs fit narrow screens with large text',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    controller.state =
        controller.state.copyWith(activeTarget: 'friend', channels: const [
      Channel(name: 'friend', isPrivate: true),
      Channel(name: 'another_friend', isPrivate: true)
    ]);
    await tester
        .pumpWidget(app(ChatShellScreen(controller: controller), scale: 1.5));
    await settle(tester);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    controller.dispose();
    await irc.dispose();
  });

  testWidgets('authentication failure opens the credential editor',
      (tester) async {
    final irc = IrcSocketService();
    final controller =
        IrcSessionController(server: config, irc: irc, initialize: false);
    controller.state = controller.state.copyWith(
        activeTarget: '#test',
        status: IrcConnectionStatus.authFailed,
        channels: const [Channel(name: '#test')]);
    await tester.pumpWidget(app(ChatShellScreen(controller: controller)));
    await settle(tester);
    await tester.tap(find.text('Edit credentials'));
    await settle(tester);
    expect(find.byType(AddServerScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    controller.dispose();
    await irc.dispose();
  });
}
