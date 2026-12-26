import 'dart:async';
import '../../core/irc_parser.dart';
import '../../models/app_settings.dart';
import '../../models/chat_message.dart';
import '../../models/server_notice.dart';
import '../../models/whois_info.dart';
import '../../models/irc_channel_info.dart';
import '../../services/buffer_state_store.dart';
import '../../services/notification_rule_store.dart';
import 'session_context.dart';
import 'history_coordinator.dart';
import 'notification_coordinator.dart';
import 'session_line_dispatcher.dart';

/// Routes parsed server events into the relevant state domain.
class SessionProtocolCoordinator extends SessionDomain {
  final HistoryCoordinator playback;
  final NotificationCoordinator notifications;
  final Future<void> Function(String) _handleInviteLine;
  final void Function(ServerNotice) _addNotice;
  final Future<void> Function(String, String) addSystemMessage;
  final Future<void> Function(String, ChatMessage) _addMessage;
  final void Function(String, {bool isPrivate}) _ensureChannel;
  final Future<void> Function(String, {bool isPrivate}) openTarget;
  final Future<void> Function() saveChannels;
  final void Function(String, DateTime) _noteActivity;
  final bool Function(
      {required String rule,
      required String nick,
      String? hostmask}) _matchesBlockRule;
  SessionProtocolCoordinator(super.context,
      {required this.playback,
      required this.notifications,
      required Future<void> Function(String) invite,
      required void Function(ServerNotice) notice,
      required this.addSystemMessage,
      required Future<void> Function(String, ChatMessage) addMessage,
      required void Function(String, {bool isPrivate}) ensureChannel,
      required this.openTarget,
      required this.saveChannels,
      required void Function(String, DateTime) activity,
      required bool Function(
              {required String rule, required String nick, String? hostmask})
          blocked})
      : _handleInviteLine = invite,
        _addNotice = notice,
        _addMessage = addMessage,
        _ensureChannel = ensureChannel,
        _noteActivity = activity,
        _matchesBlockRule = blocked;
  AppSettings get _settings => context.settings();
  NotificationRuleStore get notificationRules =>
      notifications.notificationRules;
  BufferStateStore get buffers => playback.buffers;
  String? _hostmaskFromLine(String line) {
    final p = IrcParser.splitLine(line)?.$1;
    return p != null && p.contains('!') ? p : null;
  }

  Future<bool> acceptIncoming(String target, ChatMessage message,
          {bool backfill = false}) =>
      playback.acceptIncoming(target, message, backfill: backfill);
  Future<void> requestHistoryBackfill(String target) =>
      playback.requestHistoryBackfill(target);
  Future<void> markBufferRead(String target) =>
      notifications.markBufferRead(target);
  void _incrementUnread(String target, {bool mention = false}) =>
      notifications.incrementUnread(target, mention: mention);
  Future<void> _maybeNotify(
          {required String target,
          required ChatMessage msg,
          required bool isPrivate}) =>
      notifications.maybeNotify(target: target, msg: msg, isPrivate: isPrivate);
  String _normalizeTarget(String target) => target.trim();
  bool isFetchingChannels = false;
  List<IrcChannelInfo> networkChannels = [];
  Timer? _listUpdateTimer;
  void resetConnection() {
    _listUpdateTimer?.cancel();
    _listUpdateTimer = null;
    isFetchingChannels = false;
  }

  void dispose() {
    resetConnection();
    dispatcher.dispose();
  }

  late final dispatcher = SessionLineDispatcher(dispatch);

  void _handleWhoisLine(String line) {
    final nick = IrcParser.whoisNickFromLine(line);
    if (nick == null || nick.isEmpty) return;

    final key = nick.toLowerCase();
    final existing = state.whoisByNick[key] ??
        WhoisInfo(
          nick: nick,
          updatedAt: DateTime.now(),
        );

    var updated = existing.copyWith(
      updatedAt: DateTime.now(),
      rawLines: [...existing.rawLines, line],
    );

    // Params after the command, so indexes survive IRCv3 message-tags.
    final params = IrcParser.splitLine(line)?.$3 ?? const <String>[];

    if (IrcParser.numericFromLine(line) == '311') {
      if (params.length >= 4) {
        final user = params[2];
        final host = params[3];
        final realNameIndex = line.indexOf(' :');
        final realName =
            realNameIndex == -1 ? null : line.substring(realNameIndex + 2);

        updated = updated.copyWith(
          userHost: '$user@$host',
          realName: realName,
        );
      }
    } else if (IrcParser.numericFromLine(line) == '312') {
      if (params.length >= 3) {
        final server = params[2];
        final infoIndex = line.indexOf(' :');
        final info = infoIndex == -1 ? null : line.substring(infoIndex + 2);

        updated = updated.copyWith(
          server: server,
          serverInfo: info,
        );
      }
    } else if (IrcParser.numericFromLine(line) == '319') {
      final channelIndex = line.indexOf(' :');
      if (channelIndex != -1) {
        final channels = line
            .substring(channelIndex + 2)
            .split(' ')
            .where((c) => c.trim().isNotEmpty)
            .toList();

        updated = updated.copyWith(channels: channels);
      }
    } else if (IrcParser.numericFromLine(line) == '317') {
      if (params.length >= 3) {
        final idleSeconds = int.tryParse(params[2]);
        if (idleSeconds != null) {
          updated = updated.copyWith(
            idle: '${idleSeconds ~/ 60} minutes idle',
          );
        }
      }
    } else if (IrcParser.numericFromLine(line) == '330') {
      if (params.length >= 3) {
        updated = updated.copyWith(account: params[2]);
      }
    }

    final map = Map<String, WhoisInfo>.from(state.whoisByNick);
    map[key] = updated;
    state = state.copyWith(whoisByNick: map);
    notifyListeners();
  }

  Future<void> dispatch(String line) async {
    if (disposed) return;
    await _handleInviteLine(line);

    if (IrcParser.numericFromLine(line) == '303') {
      final idx = line.indexOf(' :');
      if (idx != -1) {
        final onlineNicks = line
            .substring(idx + 2)
            .split(' ')
            .map((n) => n.trim().toLowerCase())
            .where((n) => n.isNotEmpty)
            .toSet();

        final map = <String, bool>{};
        for (final friend in _settings.friendNicks) {
          map[friend.toLowerCase()] =
              onlineNicks.contains(friend.toLowerCase());
        }

        state = state.copyWith(friendOnlineStatus: map);
        notifyListeners();
      }
      return;
    }

    // Handle LIST command numeric replies (321: Start, 322: Item, 323: End)
    final listNumeric = IrcParser.numericFromLine(line);
    if (listNumeric == '321') {
      isFetchingChannels = true;
      networkChannels.clear();
      notifyListeners();
    } else if (listNumeric == '322') {
      final split = IrcParser.splitLine(line);
      if (split != null && split.$3.length >= 3) {
        final channel = split.$3[1];
        final users = int.tryParse(split.$3[2]) ?? 0;
        final topicIndex = line.indexOf(' :');
        final topic = topicIndex != -1 ? line.substring(topicIndex + 2) : '';

        networkChannels.add(IrcChannelInfo(
          name: channel,
          users: users,
          topic: topic,
        ));

        // Debounce UI rebuilds when receiving thousands of items
        if (!(_listUpdateTimer?.isActive ?? false)) {
          _listUpdateTimer = Timer(const Duration(milliseconds: 500), () {
            notifyListeners();
          });
        }
      }
      return; // Skip standard processing for 322 lines to prevent log flooding
    } else if (listNumeric == '323') {
      isFetchingChannels = false;
      _listUpdateTimer?.cancel();
      notifyListeners();
    }

    final kickedChannel = IrcParser.parseKickedChannelForMe(
      line: line,
      myNick: currentNick,
    );

    if (kickedChannel != null) {
      final channels = state.channels
          .where((c) => c.name.toLowerCase() != kickedChannel.toLowerCase())
          .toList();

      final newActive =
          state.activeTarget?.toLowerCase() == kickedChannel.toLowerCase()
              ? channels.isEmpty
                  ? null
                  : channels.first.name
              : state.activeTarget;

      state = state.copyWith(
        channels: channels,
        activeTarget: newActive,
      );

      await addSystemMessage(
        newActive ?? kickedChannel,
        'You were kicked from $kickedChannel',
      );

      await saveChannels();
      notifyListeners();
      return;
    }

    // Keep channel user lists in sync for events from other users; must run
    // before the early returns below so events for non-active channels are
    // still reflected.
    _maintainChannelUserLists(line);
    _trackHistoryBatch(line);

    final typing = IrcParser.parseTyping(line);
    if (typing != null) {
      _handleTypingEvent(typing);
      return;
    }

    if (IrcParser.isWhoisLine(line)) {
      _handleWhoisLine(line);
    }

    final notice = IrcParser.parseServerNotice(line);
    if (notice != null) {
      _addNotice(notice);

      if (notice.type == ServerNoticeType.error) {
        final active = state.activeTarget;
        if (active != null) {
          addSystemMessage(active, notice.text);
        }
      }
    }

    final joined = IrcParser.parseJoinedChannel(
      line: line,
      myNick: currentNick,
    );

    if (joined != null) {
      _ensureChannel(joined);
      await openTarget(
        joined,
        isPrivate: false,
      );
      saveChannels();
      requestHistoryBackfill(joined);
      return;
    }

    final parted = IrcParser.parsePartedChannel(
      line: line,
      myNick: currentNick,
    );

    if (parted != null) {
      final channels = state.channels
          .where((c) => c.name.toLowerCase() != parted.toLowerCase())
          .toList();

      final newActive =
          state.activeTarget?.toLowerCase() == parted.toLowerCase()
              ? channels.isEmpty
                  ? null
                  : channels.first.name
              : state.activeTarget;

      state = state.copyWith(
        channels: channels,
        activeTarget: newActive,
      );

      saveChannels();
      notifyListeners();
      return;
    }

    final parsed = IrcParser.parsePrivMsg(
      line: line,
      myNick: currentNick,
    );

    if (parsed != null) {
      final rule = await notificationRules.load(
          server.id,
          parsed.target.toLowerCase() == currentNick.toLowerCase()
              ? parsed.sender
              : parsed.target);
      final decision = rule.evaluate(parsed.text, currentNick,
          globalKeywords: _settings.globalHighlightKeywords);
      final msg =
          parsed.withDelivery(parsed.delivery, isHighlight: decision.highlight);
      final hostmask = _hostmaskFromLine(line);
      if (_settings.blockedNicks.any((rule) => _matchesBlockRule(
            rule: rule,
            nick: msg.sender.toLowerCase(),
            hostmask: hostmask,
          ))) {
        return;
      }

      final myNick = currentNick.toLowerCase();

      final target =
          msg.target.toLowerCase() == myNick ? msg.sender : msg.target;

      final isPrivate = msg.target.toLowerCase() == myNick;

      final accepted =
          await acceptIncoming(target, msg, backfill: _isHistoryBackfill(line));
      if (!accepted) return;
      final isActive = notifications.visibleTarget == target.toLowerCase() &&
          notifications.foreground &&
          notifications.atLatest;
      final persisted = messagesFor(target).lastWhere(
          (m) => m.serverMsgId == msg.serverMsgId && m.text == msg.text,
          orElse: () => msg);
      final read = notifications.readStates[target.toLowerCase()] ??
          await buffers.load(server.id, target);
      notifications.readStates[target.toLowerCase()] = read;

      // History backfill replays past messages: store them, but do not
      // count unread or raise notifications for them.
      final isBackfill = _isHistoryBackfill(line);

      _ensureChannel(target, isPrivate: isPrivate);
      if (!isBackfill) _noteActivity(target, msg.time);

      if (!isBackfill &&
          !read.includes(persisted) &&
          !isActive &&
          !msg.isMe &&
          decision.notify) {
        _incrementUnread(target, mention: decision.highlight);
      }

      if (!isBackfill && !read.includes(persisted) && decision.notify) {
        await _maybeNotify(
          target: target,
          msg: msg,
          isPrivate: isPrivate,
        );
      }

      _clearTyping(msg.sender, target);
      if (isActive && !isBackfill) await markBufferRead(target);
      return;
    }

    final active = state.activeTarget;
    if (active == null) return;

    final namesParts = IrcParser.splitLine(line);
    final namesTarget = IrcParser.numericFromLine(line) == '353' &&
            namesParts != null &&
            namesParts.$3.length >= 3
        ? namesParts.$3[2]
        : active;
    final names = IrcParser.parseNamesReply(
      line: line,
      channelName: namesTarget,
    );

    if (names != null) {
      final map = Map<String, List<String>>.from(state.usersByChannel);
      final key = namesTarget.toLowerCase();
      final existing = map[key] ?? const [];
      final merged = <String>{
        ...existing,
        ...names,
      }.toList();
      map[key] = merged;

      state = state.copyWith(usersByChannel: map);
      notifyListeners();
      return;
    }

    final topicReply = IrcParser.parseTopicReply(
      line: line,
      channelName: active,
    );

    final topicChanged = IrcParser.parseTopicChanged(
      line: line,
      channelName: active,
    );

    final newTopic = topicReply ?? topicChanged;

    if (newTopic != null) {
      final map = Map<String, String>.from(state.topicsByTarget);
      map[active.toLowerCase()] = newTopic;

      state = state.copyWith(topicsByTarget: map);
      notifyListeners();
      return;
    }

    final systemMsg = IrcParser.parseSystemEvent(
      line: line,
      myNick: currentNick,
      currentTarget: active,
    );

    if (systemMsg != null) {
      _addMessage(active, systemMsg);
      return;
    }

    final modeMsg = IrcParser.parseModeEvent(
      line: line,
      currentTarget: active,
    );

    if (modeMsg != null) {
      _addMessage(active, modeMsg);
      return;
    }

    final kickMsg = IrcParser.parseKickEvent(
      line: line,
      currentTarget: active,
    );

    if (kickMsg != null) {
      _addMessage(active, kickMsg);
    }
  }

  void _maintainChannelUserLists(String line) {
    final join = IrcParser.parseUserJoined(line);
    if (join != null) {
      _addChannelUser(join.channel, join.nick);
      return;
    }

    final part = IrcParser.parseUserPart(line);
    if (part != null) {
      _removeChannelUser(part.channel, part.nick);
      return;
    }

    final quitNick = IrcParser.parseQuitNick(line);
    if (quitNick != null) {
      _removeUserFromAllChannels(quitNick);
      return;
    }

    final nickChange = IrcParser.parseAnyNickChange(line);
    if (nickChange != null) {
      _renameUserInAllChannels(nickChange.oldNick, nickChange.newNick);
      return;
    }

    final kick = IrcParser.parseKickTarget(line);
    if (kick != null) {
      _removeChannelUser(kick.channel, kick.nick);
    }
  }

  void _updateChannelUsers(String key, List<String> users) {
    final usersMap = Map<String, List<String>>.from(state.usersByChannel);
    usersMap[key] = users;

    state = state.copyWith(usersByChannel: usersMap);
    notifyListeners();
  }

  void _addChannelUser(String channel, String nick) {
    final key = channel.toLowerCase();
    final existing = state.usersByChannel[key];
    if (existing == null) return;

    final cleanNick = IrcParser.stripModePrefix(nick).toLowerCase();
    final alreadyPresent = existing.any(
      (u) => IrcParser.stripModePrefix(u).toLowerCase() == cleanNick,
    );
    if (alreadyPresent) return;

    _updateChannelUsers(key, [...existing, nick]);
  }

  void _removeChannelUser(String channel, String nick) {
    final key = channel.toLowerCase();
    final existing = state.usersByChannel[key];
    if (existing == null) return;

    final cleanNick = IrcParser.stripModePrefix(nick).toLowerCase();
    final updated = existing
        .where((u) => IrcParser.stripModePrefix(u).toLowerCase() != cleanNick)
        .toList();

    if (updated.length == existing.length) return;

    _updateChannelUsers(key, updated);
  }

  void _removeUserFromAllChannels(String nick) {
    final cleanNick = nick.toLowerCase();
    final usersMap = Map<String, List<String>>.from(state.usersByChannel);
    var changed = false;

    for (final entry in usersMap.entries) {
      final updated = entry.value
          .where((u) => IrcParser.stripModePrefix(u).toLowerCase() != cleanNick)
          .toList();

      if (updated.length != entry.value.length) {
        usersMap[entry.key] = updated;
        changed = true;
      }
    }

    if (changed) {
      state = state.copyWith(usersByChannel: usersMap);
      notifyListeners();
    }
  }

  void _renameUserInAllChannels(String oldNick, String newNick) {
    final old = oldNick.toLowerCase();
    final usersMap = Map<String, List<String>>.from(state.usersByChannel);
    var changed = false;

    for (final entry in usersMap.entries) {
      var updated = entry.value;
      var entryChanged = false;

      for (var i = 0; i < updated.length; i++) {
        final token = updated[i];
        final bareToken = IrcParser.stripModePrefix(token);

        if (bareToken.toLowerCase() == old) {
          final prefix = token.substring(0, token.length - bareToken.length);

          if (!entryChanged) updated = [...updated];
          updated[i] = '$prefix$newNick';
          entryChanged = true;
        }
      }

      if (entryChanged) {
        usersMap[entry.key] = updated;
        changed = true;
      }
    }

    if (changed) {
      state = state.copyWith(usersByChannel: usersMap);
      notifyListeners();
    }
  }

  bool _isHistoryBackfill(String line) => playback.isBackfill(line);
  void _trackHistoryBatch(String line) => playback.trackBatch(line);

  List<String> typingUsersFor(String target) {
    final users = state.typingByTarget[_normalizeTarget(target).toLowerCase()];
    if (users == null || users.isEmpty) return const [];

    final cutoff = DateTime.now().subtract(const Duration(seconds: 6));
    final active = users.entries
        .where((e) => e.value.isAfter(cutoff))
        .map((e) => e.key)
        .toList()
      ..sort();
    return active;
  }

  void _handleTypingEvent(({String nick, String target, String mode}) event) {
    if (event.nick.toLowerCase() == currentNick.toLowerCase()) return;

    final key = event.target.toLowerCase();
    final targetMap = Map<String, Map<String, DateTime>>.from(
      state.typingByTarget,
    );
    final users = Map<String, DateTime>.from(targetMap[key] ?? const {});

    if (event.mode == 'done') {
      if (!users.containsKey(event.nick.toLowerCase())) return;
      users.remove(event.nick.toLowerCase());
    } else {
      users[event.nick.toLowerCase()] = DateTime.now();
    }

    if (users.isEmpty) {
      targetMap.remove(key);
    } else {
      targetMap[key] = users;
    }

    state = state.copyWith(typingByTarget: targetMap);
    notifyListeners();
  }

  void _clearTyping(String nick, String target) {
    final key = _normalizeTarget(target).toLowerCase();
    final users = state.typingByTarget[key];
    if (users == null || !users.containsKey(nick.toLowerCase())) return;

    final updatedUsers = Map<String, DateTime>.from(users)
      ..remove(nick.toLowerCase());

    final targetMap = Map<String, Map<String, DateTime>>.from(
      state.typingByTarget,
    );
    if (updatedUsers.isEmpty) {
      targetMap.remove(key);
    } else {
      targetMap[key] = updatedUsers;
    }

    state = state.copyWith(typingByTarget: targetMap);
    notifyListeners();
  }
}
