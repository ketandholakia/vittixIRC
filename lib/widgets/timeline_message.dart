import 'package:flutter/material.dart';
import '../models/chat_message.dart';
import 'chat_bubble.dart';

bool sameDate(DateTime a, DateTime b) =>
    a.toLocal().year == b.toLocal().year &&
    a.toLocal().month == b.toLocal().month &&
    a.toLocal().day == b.toLocal().day;
bool membershipEvent(ChatMessage message) =>
    message.isSystem &&
    RegExp(r' (joined [#&]\S+|left [#&]\S+|quit|is now known as \S+|changed nick)$',
            caseSensitive: false)
        .hasMatch(message.text);
String dateLabel(DateTime time, {DateTime? now}) {
  final today = (now ?? DateTime.now()).toLocal();
  if (sameDate(time, today)) return 'Today';
  if (sameDate(time, DateTime(today.year, today.month, today.day - 1))) {
    return 'Yesterday';
  }
  final date = time.toLocal();
  return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
}

String deliveryLabel(ChatMessage message) => switch (message.delivery) {
      MessageDelivery.sending => 'Sending',
      MessageDelivery.sent => 'Sent to connection',
      MessageDelivery.confirmed => 'Server confirmed',
      MessageDelivery.failed =>
        'Not sent: ${message.failureReason ?? 'try again'}',
    };

class TimelineMessage extends StatelessWidget {
  final ChatMessage message;
  final Widget? quote;
  final ChatMessage? previous;
  final List<ChatMessage>? events;
  final bool compact;
  final bool unread;
  final bool showDate;
  final bool timestamps;
  final bool previews;
  final bool highlighted;
  final VoidCallback? onRetry;
  final ValueChanged<String>? onSenderTap;
  const TimelineMessage(
      {super.key,
      required this.message,
      this.quote,
      this.previous,
      this.events,
      this.compact = false,
      this.unread = false,
      this.showDate = false,
      this.timestamps = true,
      this.previews = true,
      this.highlighted = false,
      this.onRetry,
      this.onSenderTap});
  @override
  Widget build(BuildContext context) {
    final prior = previous;
    final grouped = prior != null &&
        !unread &&
        !showDate &&
        !message.isSystem &&
        !prior.isSystem &&
        prior.sender == message.sender &&
        message.time.difference(prior.time).inSeconds >= 0 &&
        message.time.difference(prior.time) < const Duration(minutes: 5);
    final color = Theme.of(context).colorScheme;
    final time =
        '${message.time.toLocal().hour.toString().padLeft(2, '0')}:${message.time.toLocal().minute.toString().padLeft(2, '0')}';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (showDate)
        Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Semantics(
                header: true,
                child: Center(
                    child: Text(dateLabel(message.time),
                        style: TextStyle(color: color.onSurfaceVariant))))),
      if (unread)
        Padding(
            padding: const EdgeInsets.all(8),
            child: Semantics(
                header: true,
                child: const Center(child: Text('New messages')))),
      if (quote != null) quote!,
      if (events != null)
        MembershipCluster(messages: events!)
      else if (!compact)
        Semantics(
            label:
                'Message from ${message.sender}${message.isMe ? ', ${deliveryLabel(message)}' : ''}',
            child: ChatBubble(
                message: message,
                showSender: !grouped,
                showTimestamp: timestamps,
                showMediaPreviews: previews,
                highlighted: highlighted,
                onRestoreFailed: onRetry,
                onSenderTap: onSenderTap))
      else
        Semantics(
            label:
                '${message.sender}${message.isMe ? ', ${deliveryLabel(message)}' : ''}',
            child: Container(
              key: const ValueKey('compact-irc-row'),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              color: highlighted ? color.tertiaryContainer : null,
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!grouped)
                      Wrap(
                          spacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            InkWell(
                                onTap: onSenderTap == null
                                    ? null
                                    : () => onSenderTap!(message.sender),
                                child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                        minHeight: 48, minWidth: 48),
                                    child: Align(
                                        alignment: Alignment.centerLeft,
                                        widthFactor: 1,
                                        child: Text(message.sender,
                                            style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                color: color.primary))))),
                            if (timestamps)
                              Text(time,
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: color.onSurfaceVariant)),
                          ]),
                    SelectableText(message.type == ChatMessageType.action
                        ? '* ${message.sender} ${message.text}'
                        : message.text),
                    if (grouped && timestamps)
                      Text(time,
                          style: TextStyle(
                              fontSize: 12, color: color.onSurfaceVariant)),
                    if (message.isMe)
                      Text(deliveryLabel(message),
                          style: TextStyle(
                              fontSize: 12,
                              color: message.delivery == MessageDelivery.failed
                                  ? color.error
                                  : color.onSurfaceVariant)),
                    if (message.delivery == MessageDelivery.failed &&
                        onRetry != null)
                      TextButton(
                          style: TextButton.styleFrom(
                              minimumSize: const Size(48, 48)),
                          onPressed: onRetry,
                          child: const Text('Restore text to retry')),
                  ]),
            )),
    ]);
  }
}

class MembershipCluster extends StatelessWidget {
  final List<ChatMessage> messages;
  const MembershipCluster({super.key, required this.messages});
  @override
  Widget build(BuildContext context) => ExpansionTile(
        expansionAnimationStyle: MediaQuery.disableAnimationsOf(context)
            ? AnimationStyle.noAnimation
            : null,
        title: Semantics(
            label: '${messages.length} membership changes. Expand for details',
            child: Text('${messages.length} membership changes')),
        children: [
          for (final message in messages)
            Padding(padding: const EdgeInsets.all(8), child: Text(message.text))
        ],
      );
}
