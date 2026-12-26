import 'dart:async';
import 'package:flutter/foundation.dart';
import '../../core/irc_socket_service.dart';
import '../../models/chat_message.dart';
import 'session_context.dart';
import '../../core/irc_reply.dart';
import '../../core/irc_message_splitter.dart';

class OutboundCoordinator extends SessionDomain {
  final Future<void> Function(String, ChatMessage) _addMessage;
  final Future<void> Function(String, String) handleCommand;
  int _outgoingSequence = 0;
  final Map<String, ChatMessage> _echoWindow = {};
  Timer? _echoTimer;
  int get pendingEchoCount => _echoWindow.length;
  bool get hasEchoTimer => _echoTimer?.isActive ?? false;
  void _remember(ChatMessage message) {
    if (disposed || !irc.hasCapability('echo-message')) return;
    _echoWindow[message.localId!] = message;
    while (_echoWindow.length > 512) {
      _echoWindow.remove(_echoWindow.keys.first);
    }
    _echoTimer?.cancel();
    final now = DateTime.now();
    _echoWindow.removeWhere(
        (_, m) => now.difference(m.time).abs() >= const Duration(minutes: 2));
    if (_echoWindow.isNotEmpty) {
      final deadline = _echoWindow.values
          .map((m) => m.time.add(const Duration(minutes: 2)))
          .reduce((a, b) => a.isBefore(b) ? a : b);
      _echoTimer = Timer(
          deadline.difference(now).isNegative
              ? Duration.zero
              : deadline.difference(now), () {
        if (!disposed && _echoWindow.isNotEmpty) {
          _remember(_echoWindow.values.first);
        }
      });
    }
  }

  void dispose() {
    _echoTimer?.cancel();
    _echoTimer = null;
    _echoWindow.clear();
  }

  OutboundCoordinator(super.context,
      {required Future<void> Function(String, ChatMessage) addMessage,
      required this.handleCommand})
      : _addMessage = addMessage;
  ChatMessage? matchEcho(String target, ChatMessage message) {
    ChatMessage? echo;
    if (message.isMe && irc.hasCapability('echo-message')) {
      final candidates = {
        ..._echoWindow,
        for (final m in messagesFor(target))
          if (m.localId != null) m.localId!: m
      }.values.where((m) =>
          m.target.toLowerCase() == target.toLowerCase() &&
          m.isMe &&
          m.localId != null &&
          (m.delivery == MessageDelivery.sending ||
              m.delivery == MessageDelivery.sent) &&
          m.sender.toLowerCase() == message.sender.toLowerCase() &&
          m.text == message.text &&
          m.type == message.type &&
          DateTime.now().difference(m.time).abs() < const Duration(minutes: 2));
      if (candidates.isNotEmpty) echo = candidates.first;
    }
    if (echo != null) {
      _remember(echo.withDelivery(MessageDelivery.confirmed,
          serverMsgId: message.serverMsgId, account: message.account));
    }
    return echo;
  }

  Future<SendResult> sendReply(
      String target, String text, ChatMessage parent) async {
    final tags = IrcReply.tags(parent, irc.hasCapability('message-tags'));
    return sendOutgoing(
        target, tags.isEmpty ? IrcReply.quote(parent, text) : text,
        replyTo: tags.isEmpty ? null : parent.serverMsgId);
  }

  Future<SendResult> sendMessage(String target, String text) async {
    if (disposed) return SendResult(SendOutcome.notConnected, unsentText: text);
    final normalizedTarget = target.trim();
    if (text.trim().isEmpty) {
      return const SendResult(SendOutcome.invalidMessage);
    }

    if (text.startsWith('/')) {
      final msg = RegExp(r'^/msg\s+(\S+)\s+([\s\S]+)$', caseSensitive: false)
          .firstMatch(text);
      if (msg != null) return sendOutgoing(msg[1]!, msg[2]!);
      final action =
          RegExp(r'^/me\s+([\s\S]+)$', caseSensitive: false).firstMatch(text);
      if (action != null) {
        return sendOutgoing(target, action[1]!, type: ChatMessageType.action);
      }
      if (!irc.isRegistered) {
        return const SendResult(SendOutcome.notRegistered,
            reason: 'Sending paused until IRC registration completes');
      }
      await handleCommand(target, text);
      return const SendResult(SendOutcome.sent);
    }
    return sendOutgoing(normalizedTarget, text);
  }

  Future<SendResult> sendOutgoing(String target, String text,
      {ChatMessageType type = ChatMessageType.normal,
      bool splitEcho = true,
      String? replyTo}) async {
    if (disposed) return SendResult(SendOutcome.notConnected, unsentText: text);
    if (splitEcho && irc.hasCapability('echo-message')) {
      List<String> parts;
      try {
        parts = IrcMessageSplitter.split(
            text.replaceAll(RegExp(r'[\r\n]'), ' '),
            target: target,
            nick: currentNick,
            action: type == ChatMessageType.action,
            tags: replyTo == null ? '' : '@+reply=${IrcReply.escape(replyTo)}');
      } on FormatException catch (error) {
        return SendResult(SendOutcome.invalidMessage,
            reason: error.message, unsentText: text);
      }
      if (parts.length > 1) {
        for (var i = 0; i < parts.length; i++) {
          final result = await sendOutgoing(target, parts[i],
              type: type, splitEcho: false, replyTo: replyTo);
          if (!result.isSent) {
            return SendResult(result.outcome,
                reason: result.reason,
                unsentText:
                    '${result.unsentText ?? parts[i]}${parts.skip(i + 1).join()}');
          }
        }
        return const SendResult(SendOutcome.sent);
      }
    }
    final id =
        '${DateTime.now().microsecondsSinceEpoch}-${_outgoingSequence++}';
    final time = DateTime.now();
    ChatMessage message(MessageDelivery delivery, String body,
            [String? reason]) =>
        ChatMessage(
            sender: currentNick,
            target: target,
            text: body,
            time: time,
            isMe: true,
            type: type,
            localId: id,
            replyTo: replyTo,
            delivery: delivery,
            failureReason: reason);
    _remember(message(MessageDelivery.sending, text));
    try {
      await _addMessage(target, message(MessageDelivery.sending, text));
    } catch (_) {
      final map = Map<String, List<ChatMessage>>.from(state.messagesByTarget);
      map[target.toLowerCase()] = (map[target.toLowerCase()] ?? [])
          .map((m) => m.localId == id
              ? message(MessageDelivery.failed, text,
                  'Unable to save message; not sent')
              : m)
          .toList();
      state = state.copyWith(messagesByTarget: map);
      notifyListeners();
      return SendResult(SendOutcome.storageError,
          reason: 'Unable to save message; not sent', unsentText: text);
    }
    final result = !irc.isRegistered
        ? SendResult(
            irc.isConnected
                ? SendOutcome.notRegistered
                : SendOutcome.notConnected,
            reason: 'Sending paused: ${irc.currentStatus.name}')
        : await irc.sendRaw(
            '${replyTo == null ? '' : '@+reply=${IrcReply.escape(replyTo)} '}PRIVMSG $target :${type == ChatMessageType.action ? '\u0001ACTION $text\u0001' : text}');
    final remaining = result.unsentText ?? text;
    final echoed = messagesFor(target).where(
        (m) => m.localId == id && m.delivery == MessageDelivery.confirmed);
    final confirmed = _echoWindow[id];
    final finalMessage = echoed.isNotEmpty
        ? echoed.first
        : confirmed?.delivery == MessageDelivery.confirmed
            ? confirmed!
            : message(
                result.isSent ? MessageDelivery.sent : MessageDelivery.failed,
                result.isSent ? text : remaining,
                result.reason);
    _remember(finalMessage);
    final key = target.toLowerCase();
    final map = Map<String, List<ChatMessage>>.from(state.messagesByTarget);
    map[key] = (map[key] ?? [])
        .map((m) => m.localId == id ? finalMessage : m)
        .toList();
    state = state.copyWith(messagesByTarget: map);
    notifyListeners();
    try {
      await storage.updateDelivery(server.id, finalMessage);
    } catch (_) {
      // The socket result remains authoritative. Retrying a successful write
      // because its history update failed would duplicate the message.
      debugPrint('Unable to persist outgoing delivery status');
    }
    if (!result.isSent && remaining != text && text.endsWith(remaining)) {
      await _addMessage(
          target,
          ChatMessage(
              sender: currentNick,
              target: target,
              text: text.substring(0, text.length - remaining.length),
              time: time.subtract(const Duration(microseconds: 1)),
              isMe: true,
              localId: '$id-prefix',
              type: type));
      final updated =
          Map<String, List<ChatMessage>>.from(state.messagesByTarget);
      final messages = [...updated[key]!];
      final prefixIndex = messages.indexWhere((m) => m.localId == '$id-prefix');
      final prefix = messages.removeAt(prefixIndex);
      messages.insert(messages.indexWhere((m) => m.localId == id), prefix);
      updated[key] = messages;
      state = state.copyWith(messagesByTarget: updated);
      notifyListeners();
    }
    return SendResult(result.outcome,
        reason: result.reason, unsentText: result.isSent ? null : remaining);
  }
}
