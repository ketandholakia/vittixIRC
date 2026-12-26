import 'chat_message.dart';

class MessageSearchResult {
  final String target;
  final String serverId;
  final ChatMessage message;

  const MessageSearchResult({
    required this.target,
    this.serverId = '',
    required this.message,
  });
}
