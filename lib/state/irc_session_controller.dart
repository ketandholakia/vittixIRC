import 'coordinators/session_protocol_coordinator.dart';
import 'coordinators/notification_coordinator.dart';
import 'coordinators/session_context.dart';
import 'coordinators/history_coordinator.dart';
import 'coordinators/outbound_coordinator.dart';
import 'coordinators/message_window_policy.dart';
import '../services/history_repository.dart';
import '../services/notification_rule_store.dart';
import '../models/notification_rule.dart';
import '../core/batch_registry.dart';
import '../services/buffer_state_store.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:vittix_irc/core/irc_parser.dart';
import 'package:vittix_irc/core/irc_socket_service.dart';
import 'package:vittix_irc/models/app_settings.dart';
import 'package:vittix_irc/models/channel.dart';
import 'package:vittix_irc/models/chat_message.dart';
import 'package:vittix_irc/models/message_search_result.dart';
import 'package:vittix_irc/models/server_config.dart';
import 'package:vittix_irc/models/server_notice.dart';
import 'package:vittix_irc/models/whois_info.dart';
import 'package:vittix_irc/models/irc_channel_info.dart';
import 'package:vittix_irc/services/app_settings_service.dart';
import 'package:vittix_irc/services/channel_storage_service.dart';
import 'package:vittix_irc/services/sqlite_message_storage_service.dart';
import 'package:vittix_irc/state/irc_session_state.dart';

class IrcSessionController extends ChangeNotifier {
  HistoryRepository get history => playback.history;
  NotificationRuleStore get notificationRules =>
      notifications.notificationRules;
  Map<String, NotificationRule> get rulesByTarget =>
      notifications.rulesByTarget;
  Future<void> reloadRules() => notifications.reloadRules();
  Future<void> saveNotificationRule(String target, NotificationRule rule) =>
      notifications.saveNotificationRule(target, rule);
  Future<void> markReadExplicit(String target) =>
      notifications.markReadExplicit(target);

  bool _disposed = false;
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  static int compareMessages(ChatMessage a, ChatMessage b) =>
      HistoryCoordinator.compareMessages(a, b);
  Future<bool> acceptIncoming(String target, ChatMessage message,
          {bool backfill = false}) =>
      playback.acceptIncoming(target, message, backfill: backfill);

  ServerConfig server;
  Future<void> reconnect({ServerConfig? updated}) async {
    if (updated != null) {
      server = updated;
      state = state.copyWith(server: updated);
      notifyListeners();
    }
    await irc.connect(server);
  }

  final IrcSocketService irc;
  Future<void> Function(String, ChatMessage)? get notificationSink =>
      notifications.notificationSink;
  set notificationSink(Future<void> Function(String, ChatMessage)? value) =>
      notifications.notificationSink = value;
  Future<void> handleLine(String line) => protocol.dispatcher.enqueue(line);

  ValueChanged<ServerNotice>? onServerNotice;
  void Function(String inviter, String channel)? onInviteReceived;

  final _channelStorage = ChannelStorageService();
  final SqliteMessageStorageService _messageStorage;

  final _settingsService = AppSettingsService();
  AppSettings _settings = const AppSettings();

  StreamSubscription<String>? _lineSub;
  StreamSubscription<IrcConnectionStatus>? _statusSub;

  // All nested and concurrent playback batches share this registry.
  BatchRegistry get batches => playback.batches;
  BufferStateStore get buffers => playback.buffers;

  void setViewport(String target,
          {required bool visible,
          required bool atLatest,
          bool foreground = true}) =>
      notifications.setViewport(target,
          visible: visible, atLatest: atLatest, foreground: foreground);
  Future<void> markBufferRead(String target) =>
      notifications.markBufferRead(target);

  late IrcSessionState _state;
  IrcSessionState get state => _state;
  set state(IrcSessionState value) {
    if (!_disposed) _state = windows.bound(value);
  }

  late final SessionContext _context;
  late final HistoryCoordinator playback;
  late final NotificationCoordinator notifications;
  late final SessionProtocolCoordinator protocol;
  late final OutboundCoordinator outbound;
  late final MessageWindowPolicy windows;

  bool get isFetchingChannels => protocol.isFetchingChannels;
  set isFetchingChannels(bool value) => protocol.isFetchingChannels = value;
  List<IrcChannelInfo> get networkChannels => protocol.networkChannels;
  Timer? _friendPresenceTimer;

  int get totalUnreadCount {
    return state.channels.fold<int>(
      0,
      (total, channel) => total + channel.unreadCount,
    );
  }

  bool get hasUnread => totalUnreadCount > 0;

  String get currentNick => irc.currentNick ?? server.nickname;

  String _normalizeTarget(String target) => target.trim();

  bool isBlockedNick(String nick) {
    final clean = nick.trim().toLowerCase();
    if (clean.isEmpty) return false;
    return _settings.blockedNicks.any((blocked) => _matchesBlockRule(
          rule: blocked,
          nick: clean,
        ));
  }

  List<String> get blockedNicks => List.unmodifiable(_settings.blockedNicks);

  Future<void> blockNick(String nick) async {
    final clean = nick.trim();
    if (clean.isEmpty || isBlockedNick(clean)) return;

    _settings = _settings.copyWith(
      blockedNicks: [..._settings.blockedNicks, clean],
    );
    await _settingsService.saveSettings(_settings);
    notifyListeners();
  }

  Future<void> unblockNick(String nick) async {
    final clean = nick.trim().toLowerCase();
    if (clean.isEmpty) return;

    _settings = _settings.copyWith(
      blockedNicks: _settings.blockedNicks
          .where((blocked) => blocked.toLowerCase() != clean)
          .toList(),
    );
    await _settingsService.saveSettings(_settings);
    notifyListeners();
  }

  bool _matchesBlockRule({
    required String rule,
    required String nick,
    String? hostmask,
  }) {
    final pattern = rule.trim().toLowerCase();
    if (pattern.isEmpty) return false;

    final inputs = <String>[
      nick,
      if (hostmask != null && hostmask.trim().isNotEmpty)
        hostmask.trim().toLowerCase(),
    ];

    for (final input in inputs) {
      if (_wildcardMatch(pattern, input)) return true;
    }

    return false;
  }

  bool _wildcardMatch(String pattern, String value) {
    if (pattern == '*') return true;
    if (!pattern.contains('*') && !pattern.contains('?')) {
      return pattern == value;
    }

    var regex = RegExp.escape(pattern);
    regex = regex.replaceAll(r'\*', '.*').replaceAll(r'\?', '.');
    return RegExp('^$regex\$').hasMatch(value);
  }

  String get statusText {
    switch (state.status) {
      case IrcConnectionStatus.authenticating:
        return 'Authenticating';
      case IrcConnectionStatus.reconnecting:
        return 'Reconnecting';
      case IrcConnectionStatus.authFailed:
        return 'Authentication failed';
      case IrcConnectionStatus.connecting:
        return 'Connecting';
      case IrcConnectionStatus.connected:
        return 'Connected';
      case IrcConnectionStatus.disconnected:
        return 'Disconnected';
      case IrcConnectionStatus.error:
        return 'Connection error';
    }
  }

  IrcSessionController({
    required this.server,
    required this.irc,
    SqliteMessageStorageService? messageStorage,
    bool initialize = true,
    int activeMessageLimit = 300,
    int inactiveMessageLimit = 100,
  }) : _messageStorage = messageStorage ?? SqliteMessageStorageService() {
    windows = MessageWindowPolicy(
        activeLimit: activeMessageLimit, inactiveLimit: inactiveMessageLimit);
    state = IrcSessionState(
      server: server,
      status: irc.currentStatus,
      channels: const [],
      activeTarget: null,
      messagesByTarget: const {},
      topicsByTarget: const {},
      usersByChannel: const {},
      friendOnlineStatus: const {},
      notices: const [],
      whoisByNick: const {},
      highlightedMessageTime: null,
      hasMoreHistoryByTarget: const {},
      loadingHistoryByTarget: const {},
    );

    _context = SessionContext(
        read: () => state,
        write: (value) => state = value,
        notify: notifyListeners,
        disposed: () => _disposed,
        settings: () => _settings,
        irc: irc,
        storage: _messageStorage);
    outbound = OutboundCoordinator(_context,
        addMessage: _addMessage, handleCommand: handleCommand);
    playback = HistoryCoordinator(_context,
        openTarget: openTarget,
        matchEcho: outbound.matchEcho,
        windows: windows);
    notifications = NotificationCoordinator(_context,
        playback: playback, isBlockedNick: isBlockedNick);
    protocol = SessionProtocolCoordinator(_context,
        playback: playback,
        notifications: notifications,
        invite: _handleInviteLine,
        notice: _addNotice,
        addSystemMessage: addSystemMessage,
        addMessage: _addMessage,
        ensureChannel: _ensureChannel,
        openTarget: openTarget,
        saveChannels: saveChannels,
        activity: _noteActivity,
        blocked: _matchesBlockRule);
    _lineSub = irc.lines.listen((line) {
      unawaited(handleLine(line).catchError((Object error) {}));
    });
    _statusSub = irc.status.listen((status) {
      if (status != IrcConnectionStatus.connected) {
        protocol.dispatcher.reset();
        protocol.resetConnection();
        playback.resetConnection();
      }
      if (status == IrcConnectionStatus.connected) {
        _startPresencePolling();
      } else {
        _friendPresenceTimer?.cancel();
      }
      state = state.copyWith(status: status);
      notifyListeners();
    });

    initialized = initialize ? _init() : Future.value();
  }

  late final Future<void> initialized;
  Future<void> _init() async {
    _settings = await _settingsService.getSettings();
    if (_disposed) return;
    await _loadChannels();
    if (_disposed) return;
    await reloadRules();
    _refreshFriendPresence();
    _friendPresenceTimer?.cancel();
    _startPresencePolling();
  }

  void _startPresencePolling() {
    _friendPresenceTimer?.cancel();
    if (_disposed || !irc.isRegistered) return;
    _friendPresenceTimer = Timer.periodic(
        const Duration(seconds: 60), (_) => _refreshFriendPresence());
  }

  Future<void> reloadSettings() async {
    _settings = await _settingsService.getSettings();
    _refreshFriendPresence();
    notifyListeners();
  }

  Future<void> _loadChannels() async {
    final saved = await _channelStorage.getChannels(server.id);
    if (_disposed) return;

    final channels =
        saved.isEmpty ? [Channel(name: server.defaultChannel)] : saved;

    state = state.copyWith(
      channels: channels,
      activeTarget: channels.isEmpty ? null : channels.first.name,
    );

    irc.setAutoJoinChannels(
      channels.where((c) => !c.isPrivate).map((c) => c.name).toList(),
    );

    notifyListeners();
  }

  List<String> get friendNicks => List.unmodifiable(_settings.friendNicks);

  bool isFriendOnline(String nick) {
    return state.friendOnlineStatus[nick.toLowerCase()] ?? false;
  }

  Future<void> addFriendNick(String nick) async {
    final clean = nick.trim();
    if (clean.isEmpty) return;
    if (_settings.friendNicks
        .any((item) => item.toLowerCase() == clean.toLowerCase())) {
      return;
    }

    _settings = _settings.copyWith(
      friendNicks: [..._settings.friendNicks, clean],
    );
    await _settingsService.saveSettings(_settings);
    _refreshFriendPresence();
    notifyListeners();
  }

  Future<void> removeFriendNick(String nick) async {
    final clean = nick.trim().toLowerCase();
    if (clean.isEmpty) return;

    _settings = _settings.copyWith(
      friendNicks: _settings.friendNicks
          .where((item) => item.toLowerCase() != clean)
          .toList(),
    );
    await _settingsService.saveSettings(_settings);
    _refreshFriendPresence();
    notifyListeners();
  }

  void _refreshFriendPresence() {
    if (_disposed) return;
    final friends = _settings.friendNicks
        .map((n) => n.trim())
        .where((n) => n.isNotEmpty)
        .toList();

    final map = <String, bool>{};
    for (final friend in friends) {
      map[friend.toLowerCase()] = false;
    }

    state = state.copyWith(friendOnlineStatus: map);
    notifyListeners();

    if (friends.isNotEmpty && irc.isConnected) {
      irc.sendRaw('ISON ${friends.join(' ')}');
    }
  }

  Future<void> saveChannels() async {
    await _channelStorage.saveChannels(
      serverId: server.id,
      channels: state.channels,
    );
  }

  Future<void> selectTarget(String target) async {
    final normalizedTarget = _normalizeTarget(target);
    final channels = state.channels.map((c) {
      return c;
    }).toList();

    state = state.copyWith(
      activeTarget: normalizedTarget,
      channels: channels,
    );

    await loadMessages(normalizedTarget);
    requestChannelInfo(normalizedTarget);
    requestChannelModes(normalizedTarget);
    notifyListeners();
  }

  Future<void> openTarget(String target, {bool isPrivate = false}) async {
    final normalizedTarget = _normalizeTarget(target);
    _ensureChannel(normalizedTarget, isPrivate: isPrivate);
    await selectTarget(normalizedTarget);

    if (isPrivate) {
      requestHistoryBackfill(normalizedTarget);
    }
  }

  /// Asks a CHATHISTORY-capable server (bouncer or modern ircd) for messages
  /// missed since the newest locally stored one. No-op on servers without
  /// the capability (they reply 421, which is ignored).
  Future<void> requestHistoryBackfill(String target) =>
      playback.requestHistoryBackfill(target);
  Future<void> loadMessages(String target) => playback.loadMessages(target);
  Future<void> loadOlderMessages(String target) =>
      playback.loadOlderMessages(target);
  Future<void> clearMessages(String target) => playback.clearMessages(target);
  bool isLoadingHistory(String target) => playback.isLoadingHistory(target);
  bool hasMoreHistory(String target) => playback.hasMoreHistory(target);

  String? topicFor(String target) {
    return state.topicsByTarget[target.toLowerCase()];
  }

  List<String> usersFor(String channel) {
    return state.usersByChannel[channel.toLowerCase()] ?? const [];
  }

  String modesFor(String target) {
    final channel = state.channels.firstWhere(
      (c) => c.name.toLowerCase() == target.toLowerCase(),
      orElse: () => Channel(name: target),
    );
    return channel.modes;
  }

  void requestChannelInfo(String channel) {
    if (!channel.startsWith('#')) return;

    final key = channel.toLowerCase();
    final usersMap = Map<String, List<String>>.from(state.usersByChannel);
    usersMap[key] = const [];
    state = state.copyWith(usersByChannel: usersMap);
    notifyListeners();

    irc.sendRaw('NAMES $channel');
    irc.sendRaw('TOPIC $channel');
    irc.sendRaw('MODE $channel');
  }

  void requestChannelModes(String channel) {
    if (!channel.startsWith('#')) return;

    irc.sendRaw('MODE $channel');
  }

  void requestChannelList() {
    isFetchingChannels = true;
    networkChannels.clear();
    notifyListeners();
    irc.sendRaw('LIST');
  }

  List<ChatMessage> messagesFor(String target) {
    return state.messagesByTarget[_normalizeTarget(target).toLowerCase()] ??
        const [];
  }

  WhoisInfo? whoisFor(String nick) {
    return state.whoisByNick[nick.toLowerCase()];
  }

  Future<void> requestWhois(String nick) async {
    final cleanNick = nick.trim();
    if (cleanNick.isEmpty) return;

    irc.sendRaw('WHOIS $cleanNick');

    final active = state.activeTarget;
    if (active != null) {
      await addSystemMessage(active, 'Requested WHOIS for $cleanNick');
    }
  }

  Future<List<MessageSearchResult>> searchAllMessages(String query) async {
    return history.search(serverId: server.id, query: query);
  }

  Future<List<MessageSearchResult>> searchMessagesInTarget({
    required String target,
    required String query,
    bool useRegex = false,
    bool caseSensitive = false,
  }) async {
    return history.search(query: query, serverId: server.id, target: target);
  }

  Future<void> openSearchResult(MessageSearchResult result) =>
      playback.openSearchResult(result);
  int? get highlightedMessageId => playback.highlightedMessageId;
  bool isLatestWindow(String target) => playback.isLatestWindow(target);
  Future<void> returnToLatest(String target) => playback.returnToLatest(target);
  void clearHighlightedMessage() => playback.clearHighlightedMessage();

  void _addNotice(ServerNotice notice) {
    final notices = [
      ...state.notices,
      notice,
    ];

    final limited =
        notices.length > 200 ? notices.sublist(notices.length - 200) : notices;

    state = state.copyWith(notices: limited);
    onServerNotice?.call(notice);
    notifyListeners();
  }

  Future<void> _handleInviteLine(String line) async {
    final invite = IrcParser.parseInvite(
      line: line,
      myNick: currentNick,
    );

    if (invite == null) return;

    final active = state.activeTarget;
    if (active != null) {
      await addSystemMessage(
        active,
        '${invite.inviter} invited you to ${invite.channel}',
      );
    }

    onInviteReceived?.call(
      invite.inviter,
      invite.channel,
    );
  }

  Future<SendResult> sendReply(
          String target, String text, ChatMessage parent) =>
      outbound.sendReply(target, text, parent);
  Future<SendResult> sendMessage(String target, String text) =>
      outbound.sendMessage(target, text);
  Future<SendResult> _sendOutgoing(String target, String text,
          {ChatMessageType type = ChatMessageType.normal}) =>
      outbound.sendOutgoing(target, text, type: type);

  Future<void> handleCommand(String currentTarget, String input) async {
    final parts = input.trim().split(' ');
    final command = parts.first.toLowerCase();

    switch (command) {
      case '/join':
        if (parts.length < 2) {
          await addSystemMessage(currentTarget, 'Usage: /join #channel [key]');
          return;
        }

        final channel = parts[1].startsWith('#') ? parts[1] : '#${parts[1]}';
        final key = parts.length >= 3 ? parts[2] : null;

        if (key == null || key.isEmpty) {
          irc.sendRaw('JOIN $channel');
        } else {
          irc.sendRaw('JOIN $channel $key');
        }

        await addSystemMessage(
          currentTarget,
          key == null ? 'Joining $channel...' : 'Joining $channel with key...',
        );
        break;

      case '/part':
        final target = parts.length >= 2 ? parts[1] : currentTarget;
        irc.sendRaw('PART $target');
        await addSystemMessage(currentTarget, 'Leaving $target...');
        break;

      case '/msg':
        if (parts.length < 3) {
          await addSystemMessage(currentTarget, 'Usage: /msg nickname message');
          return;
        }

        final nick = parts[1];
        final message = parts.sublist(2).join(' ');
        _ensureChannel(nick, isPrivate: true);
        await _sendOutgoing(nick, message);
        await selectTarget(nick);
        break;

      case '/query':
        if (parts.length < 2) {
          await addSystemMessage(currentTarget, 'Usage: /query nickname');
          return;
        }

        await openTarget(
          parts[1],
          isPrivate: true,
        );
        break;

      case '/invite':
        if (parts.length < 2) {
          await addSystemMessage(
            currentTarget,
            'Usage: /invite nickname [#channel]',
          );
          return;
        }

        if (!currentTarget.startsWith('#') && parts.length < 3) {
          await addSystemMessage(
            currentTarget,
            'Invite needs a channel when used from private chat',
          );
          return;
        }

        {
          final nick = parts[1];
          final channel = parts.length >= 3 ? parts[2] : currentTarget;

          irc.sendRaw('INVITE $nick $channel');

          await addSystemMessage(
            currentTarget,
            'Invite sent to $nick for $channel',
          );
        }
        break;

      case '/nick':
        if (parts.length < 2) {
          await addSystemMessage(currentTarget, 'Usage: /nick newNickname');
          return;
        }

        irc.sendRaw('NICK ${parts[1]}');
        await addSystemMessage(
            currentTarget, 'Changing nickname to ${parts[1]}...');
        break;

      case '/me':
        if (parts.length < 2) {
          await addSystemMessage(currentTarget, 'Usage: /me action');
          return;
        }

        final action = parts.sublist(1).join(' ');
        await _sendOutgoing(currentTarget, action,
            type: ChatMessageType.action);
        break;

      case '/topic':
        if (parts.length < 2) {
          irc.sendRaw('TOPIC $currentTarget');
          await addSystemMessage(currentTarget, 'Requested topic');
          return;
        }

        final topic = parts.sublist(1).join(' ');
        irc.sendRaw('TOPIC $currentTarget :$topic');
        await addSystemMessage(currentTarget, 'Changing topic...');
        break;

      case '/key':
        if (!currentTarget.startsWith('#')) {
          await addSystemMessage(
              currentTarget, 'Channel key works only in channels');
          return;
        }

        if (parts.length < 2) {
          await addSystemMessage(currentTarget, 'Usage: /key secret');
          return;
        }

        irc.sendRaw('MODE $currentTarget +k ${parts[1]}');
        await addSystemMessage(
          currentTarget,
          'Changing channel key...',
        );
        break;

      case '/removekey':
        if (!currentTarget.startsWith('#')) {
          await addSystemMessage(
              currentTarget, 'Channel key works only in channels');
          return;
        }

        irc.sendRaw('MODE $currentTarget -k');
        await addSystemMessage(
          currentTarget,
          'Removing channel key...',
        );
        break;

      case '/list':
        requestChannelList();
        await addSystemMessage(
            currentTarget, 'Requested channel list from server...');
        break;

      case '/identify':
        if (parts.length < 2) {
          await addSystemMessage(currentTarget, 'Usage: /identify password');
          return;
        }

        irc.sendRaw('PRIVMSG NickServ :IDENTIFY ${parts[1]}');
        await addSystemMessage(currentTarget, 'Identifying with NickServ...');
        break;

      case '/clear':
        await _messageStorage.clearMessages(
          serverId: server.id,
          target: currentTarget,
        );

        final map = Map<String, List<ChatMessage>>.from(state.messagesByTarget);
        map[currentTarget.toLowerCase()] = [];

        state = state.copyWith(messagesByTarget: map);
        notifyListeners();
        break;

      case '/whois':
        if (parts.length < 2) {
          await addSystemMessage(currentTarget, 'Usage: /whois nickname');
          return;
        }

        await requestWhois(parts[1]);
        break;

      case '/kick':
        if (parts.length < 2) {
          await addSystemMessage(currentTarget, 'Usage: /kick nickname reason');
          return;
        }

        if (!currentTarget.startsWith('#')) {
          await addSystemMessage(currentTarget, 'Kick works only in channels');
          return;
        }

        {
          final nick = parts[1];
          final reason =
              parts.length >= 3 ? parts.sublist(2).join(' ') : 'Kicked';
          irc.sendRaw('KICK $currentTarget $nick :$reason');
          await addSystemMessage(currentTarget, 'Kick requested for $nick');
        }
        break;

      case '/ban':
        if (parts.length < 2) {
          await addSystemMessage(currentTarget, 'Usage: /ban nickname-or-mask');
          return;
        }

        if (!currentTarget.startsWith('#')) {
          await addSystemMessage(currentTarget, 'Ban works only in channels');
          return;
        }

        {
          final mask = parts[1];
          irc.sendRaw('MODE $currentTarget +b $mask');
          await addSystemMessage(currentTarget, 'Ban requested: $mask');
        }
        break;

      case '/unban':
        if (parts.length < 2) {
          await addSystemMessage(currentTarget, 'Usage: /unban mask');
          return;
        }

        if (!currentTarget.startsWith('#')) {
          await addSystemMessage(currentTarget, 'Unban works only in channels');
          return;
        }

        {
          final mask = parts[1];
          irc.sendRaw('MODE $currentTarget -b $mask');
          await addSystemMessage(currentTarget, 'Unban requested: $mask');
        }
        break;

      case '/op':
        if (parts.length < 2) {
          await addSystemMessage(currentTarget, 'Usage: /op nickname');
          return;
        }

        irc.sendRaw('MODE $currentTarget +o ${parts[1]}');
        await addSystemMessage(currentTarget, 'Giving op to ${parts[1]}...');
        break;

      case '/deop':
        if (parts.length < 2) {
          await addSystemMessage(currentTarget, 'Usage: /deop nickname');
          return;
        }

        irc.sendRaw('MODE $currentTarget -o ${parts[1]}');
        await addSystemMessage(
            currentTarget, 'Removing op from ${parts[1]}...');
        break;

      case '/voice':
        if (parts.length < 2) {
          await addSystemMessage(currentTarget, 'Usage: /voice nickname');
          return;
        }

        irc.sendRaw('MODE $currentTarget +v ${parts[1]}');
        await addSystemMessage(currentTarget, 'Giving voice to ${parts[1]}...');
        break;

      case '/devoice':
        if (parts.length < 2) {
          await addSystemMessage(currentTarget, 'Usage: /devoice nickname');
          return;
        }

        irc.sendRaw('MODE $currentTarget -v ${parts[1]}');
        await addSystemMessage(
            currentTarget, 'Removing voice from ${parts[1]}...');
        break;

      case '/mode':
        if (parts.length < 2) {
          await addSystemMessage(
              currentTarget, 'Usage: /mode #channel +/-mode');
          return;
        }

        final rawMode = parts.sublist(1).join(' ');
        irc.sendRaw('MODE $rawMode');
        await addSystemMessage(
          currentTarget,
          'Mode command sent: MODE $rawMode',
        );
        break;

      default:
        await addSystemMessage(currentTarget, 'Unknown command: $command');
    }
  }

  Future<void> addSystemMessage(String target, String text) async {
    final normalizedTarget = _normalizeTarget(target);
    final msg = ChatMessage(
      sender: 'system',
      target: normalizedTarget,
      text: text,
      time: DateTime.now(),
      isSystem: true,
      type: ChatMessageType.system,
    );

    await _addMessage(normalizedTarget, msg);
  }

  Future<void> _addMessage(String target, ChatMessage msg) async {
    final normalizedTarget = _normalizeTarget(target);
    final key = normalizedTarget.toLowerCase();

    final map = Map<String, List<ChatMessage>>.from(state.messagesByTarget);
    final existing = List<ChatMessage>.from(map[key] ?? const []);

    if (msg.serverMsgId == null &&
        msg.localId == null &&
        _isDuplicateRecent(existing, msg)) {
      return;
    }

    if (msg.isMe && !msg.isSystem) _noteActivity(target, msg.time);
    existing.add(msg);
    existing.sort(compareMessages);
    map[key] = existing;

    state = state.copyWith(messagesByTarget: map);
    notifyListeners();

    await _messageStorage.addMessage(
      serverId: server.id,
      target: normalizedTarget,
      message: msg,
    );
  }

  bool _isDuplicateRecent(List<ChatMessage> messages, ChatMessage msg) {
    if (messages.isEmpty) return false;

    final last = messages.last;

    final sameSender = last.sender == msg.sender;
    final sameTarget = last.target == msg.target;
    final sameText = last.text == msg.text;
    final timeDiff = msg.time.difference(last.time).inSeconds.abs();

    return sameSender && sameTarget && sameText && timeDiff <= 3;
  }

  void _ensureChannel(String name, {bool isPrivate = false}) {
    final exists = state.channels.any(
      (c) => c.name.toLowerCase() == name.toLowerCase(),
    );

    if (exists) return;

    final channels = [
      ...state.channels,
      Channel(name: name, isPrivate: isPrivate),
    ];

    state = state.copyWith(
      channels: channels,
      activeTarget: state.activeTarget ?? name,
    );

    notifyListeners();
  }

  void _noteActivity(String target, DateTime time) {
    state = state.copyWith(
        channels: state.channels
            .map((c) => c.name.toLowerCase() == target.toLowerCase() &&
                    (c.lastActivity == null || time.isAfter(c.lastActivity!))
                ? c.copyWith(lastActivity: time)
                : c)
            .toList());
    unawaited(saveChannels().catchError((Object error) {
      debugPrint('Unable to save buffer activity');
    }));
  }

  List<String> typingUsersFor(String target) => protocol.typingUsersFor(target);

  Future<void> joinChannel(
    String channel, {
    String? key,
  }) async {
    final clean = channel.startsWith('#') ? channel : '#$channel';

    if (key == null || key.trim().isEmpty) {
      irc.sendRaw('JOIN $clean');
    } else {
      irc.sendRaw('JOIN $clean ${key.trim()}');
    }
  }

  Future<void> closePrivateTarget(String target) async {
    final normalized = target.toLowerCase();
    final channels = state.channels
        .where((channel) => channel.name.toLowerCase() != normalized)
        .toList();

    final nextActive = state.activeTarget?.toLowerCase() == normalized
        ? (channels.isEmpty ? null : channels.first.name)
        : state.activeTarget;

    state = state.copyWith(
      channels: channels,
      activeTarget: nextActive,
    );

    notifyListeners();
    await saveChannels();
  }

  Future<void> togglePinned(String target) async {
    final channels = state.channels.map((channel) {
      if (channel.name.toLowerCase() == target.toLowerCase()) {
        return channel.copyWith(pinned: !channel.pinned);
      }
      return channel;
    }).toList();

    state = state.copyWith(channels: channels);
    notifyListeners();
    await saveChannels();
  }

  Future<void> moveChannel(String target, int delta) async {
    if (delta != -1 && delta != 1) return;
    final index = state.channels.indexWhere(
      (c) => c.name.toLowerCase() == target.toLowerCase(),
    );
    if (index == -1) return;

    var nextIndex = index + delta;
    final current = state.channels[index];
    while (nextIndex >= 0 &&
        nextIndex < state.channels.length &&
        (state.channels[nextIndex].isPrivate != current.isPrivate ||
            state.channels[nextIndex].pinned != current.pinned)) {
      nextIndex += delta;
    }
    if (nextIndex < 0 || nextIndex >= state.channels.length) return;

    final channels = [...state.channels];
    final channel = channels.removeAt(index);
    channels.insert(nextIndex, channel);

    state = state.copyWith(channels: channels);
    notifyListeners();
    await saveChannels();
  }

  Future<void> disconnect() async {
    await irc.disconnect();
  }

  @override
  void dispose() {
    _disposed = true;
    notifications.dispose();
    outbound.dispose();
    irc.sendQueue.abort();
    protocol.dispose();
    playback.resetConnection();
    _lineSub?.cancel();
    _statusSub?.cancel();

    _friendPresenceTimer?.cancel();
    super.dispose();
  }
}
