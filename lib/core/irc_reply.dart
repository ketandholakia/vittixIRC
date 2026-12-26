import 'package:characters/characters.dart';
import '../models/chat_message.dart';

class IrcReply {
  static String escape(String value) => value
      .replaceAll(r'\', r'\\')
      .replaceAll(';', r'\:')
      .replaceAll(' ', r'\s')
      .replaceAll('\r', r'\r')
      .replaceAll('\n', r'\n');
  static String tags(ChatMessage parent, bool messageTags) =>
      !messageTags || parent.serverMsgId == null
          ? ''
          : '@+reply=${escape(parent.serverMsgId!)}';
  static String quote(ChatMessage parent, String text) {
    final snippet = parent.text
        .replaceAll(RegExp(r'[\r\n]'), ' ')
        .characters
        .take(180)
        .toString();
    return '> <${parent.sender}> $snippet\n$text';
  }
}
