import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import '../../../models/chat_message.dart';
import '../../../models/app_settings.dart';
import '../../../models/buffer_state.dart';
import '../../../widgets/empty_state.dart';
import '../../../widgets/timeline_message.dart';

/// Timeline presentation has no session listener and no composer dependency.
class ChatTimeline extends StatelessWidget {
  final List<ChatMessage> messages;
  final ScrollController scrollController;
  final Key timelineKey;
  final double keyboardInset;
  final BufferState? openingBuffer;
  final AppSettings settings;
  final bool isPrivate, compact;
  final int? highlightedId;
  final DateTime? highlightedTime;
  final Set<String> selected;
  final String target;
  final String Function(ChatMessage) messageKey;
  final GlobalKey Function(ChatMessage) rowKey;
  final ValueChanged<ChatMessage> onMessageActions, onRetry;
  final ValueChanged<String> onSenderTap;
  final Widget? Function(ChatMessage) replyPreview;
  const ChatTimeline(
      {super.key,
      required this.messages,
      required this.scrollController,
      required this.timelineKey,
      required this.keyboardInset,
      required this.openingBuffer,
      required this.settings,
      required this.isPrivate,
      required this.compact,
      required this.highlightedId,
      required this.highlightedTime,
      required this.selected,
      required this.target,
      required this.messageKey,
      required this.rowKey,
      required this.onMessageActions,
      required this.onRetry,
      required this.onSenderTap,
      required this.replyPreview});
  @override
  Widget build(BuildContext context) => messages.isEmpty
      ? const EmptyState(
          icon: Icons.chat_bubble_outline,
          title: 'No messages yet',
          message: 'Start the conversation or wait for new messages.',
        )
      : ListView.builder(
          key: timelineKey,
          controller: scrollController,
          padding: EdgeInsets.fromLTRB(
            8,
            8,
            8,
            8 + keyboardInset,
          ),
          itemCount: messages.length,
          itemBuilder: (context, index) {
            final msg = messages[index];
            final unread = openingBuffer?.readTime != null &&
                !openingBuffer!.includes(msg) &&
                (index == 0 || openingBuffer!.includes(messages[index - 1]));
            final events = <ChatMessage>[];
            if (membershipEvent(msg)) {
              if (!settings.showJoinPartMessages) {
                return const SizedBox.shrink();
              }
              if (index > 0 &&
                  membershipEvent(messages[index - 1]) &&
                  sameDate(messages[index - 1].time, msg.time) &&
                  !unread) {
                return const SizedBox.shrink();
              }
              for (var end = index;
                  end < messages.length &&
                      membershipEvent(messages[end]) &&
                      sameDate(messages[end].time, msg.time);
                  end++) {
                if (end > index &&
                    openingBuffer?.readTime != null &&
                    openingBuffer!.includes(messages[end - 1]) &&
                    !openingBuffer!.includes(messages[end])) {
                  break;
                }
                events.add(messages[end]);
              }
            }
            if (isPrivate &&
                msg.isSystem &&
                !settings.showPrivateSystemMessages) {
              return const SizedBox.shrink();
            }
            final key = rowKey(msg);
            final highlighted = highlightedId != null
                ? msg.id == highlightedId
                : highlightedTime != null &&
                    msg.time.isAtSameMomentAs(highlightedTime!);

            return KeyedSubtree(
              key: key,
              child: GestureDetector(
                onLongPress: () {
                  onMessageActions(msg);
                },
                child: TimelineMessage(
                  message: msg,
                  quote: replyPreview(msg),
                  previous: index == 0 ? null : messages[index - 1],
                  compact: compact,
                  unread: unread,
                  showDate: index == 0 ||
                      !sameDate(messages[index - 1].time, msg.time),
                  events: events.length > 1 ? events : null,
                  highlighted:
                      highlighted || selected.contains(messageKey(msg)),
                  timestamps: settings.showTimestamps,
                  previews: settings.showMediaPreviews,
                  onSenderTap: onSenderTap,
                  onRetry: () => onRetry(msg),
                ),
              ),
            )
                .animate(
                  delay: Duration(
                    milliseconds: MediaQuery.disableAnimationsOf(context)
                        ? 0
                        : (index * 10).clamp(0, 150),
                  ),
                )
                .fadeIn(
                  duration: Duration(
                      milliseconds:
                          MediaQuery.disableAnimationsOf(context) ? 0 : 250),
                )
                .slideY(
                  begin: 0.05,
                  end: 0,
                  duration: Duration(
                      milliseconds:
                          MediaQuery.disableAnimationsOf(context) ? 0 : 250),
                  curve: Curves.easeOutQuad,
                );
          },
        );
}
