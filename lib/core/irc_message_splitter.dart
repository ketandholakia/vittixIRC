import 'dart:convert';
import 'package:characters/characters.dart';

class IrcMessageSplitter {
  static List<String> split(
    String text, {
    required String target,
    String command = 'PRIVMSG',
    String tags = '',
    String? hostmask,
    String nick = '',
    bool action = false,
  }) {
    if (!RegExp(r'^[^\s:,\x00]+$').hasMatch(target)) {
      throw const FormatException('Invalid message target');
    }
    // Reserve a conservative 255-byte host, 10-byte user and 30-byte nick
    // until a server-provided self hostmask is available.
    final prefix =
        hostmask ?? '${nick.padRight(30, '_')}!${'u' * 10}@${'h' * 255}';
    final overhead = utf8
        .encode(':$prefix ${tags.isEmpty ? '' : '$tags '}$command $target :')
        .length;
    final budget = 512 - 2 - overhead - (action ? 9 : 0);
    if (budget < 1) {
      throw const FormatException('Target or tags exceed line budget');
    }
    final result = <String>[];
    var rest = text;
    while (rest.isNotEmpty) {
      var bytes = 0;
      var end = 0;
      var whitespace = 0;
      for (final grapheme in rest.characters) {
        final size = utf8.encode(grapheme).length;
        if (bytes + size > budget) break;
        bytes += size;
        end += grapheme.length;
        if (grapheme.trim().isEmpty) whitespace = end;
      }
      if (end == 0) {
        throw const FormatException('A grapheme exceeds the line budget');
      }
      if (end < rest.length && whitespace > 0) end = whitespace;
      result.add(rest.substring(0, end));
      rest = rest.substring(end);
    }
    return result;
  }
}
