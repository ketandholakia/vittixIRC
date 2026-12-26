import 'irc_parser.dart';

class BatchContext {
  final String type;
  final String? parent;
  final DateTime started;
  BatchContext(this.type, this.parent) : started = DateTime.now();
}

class BatchRegistry {
  final Map<String, BatchContext> contexts = {};
  void clear() => contexts.clear();
  bool isHistory(String? id) {
    final visited = <String>{};
    while (id != null && visited.add(id)) {
      final context = contexts[id];
      if (context == null) return false;
      if (context.type == 'chathistory' || context.type == 'draft/history') {
        return true;
      }
      id = context.parent;
    }
    return false;
  }

  void track(String line) {
    contexts.removeWhere((_, context) =>
        DateTime.now().difference(context.started) >
        const Duration(minutes: 5));
    final split = IrcParser.splitLine(line);
    if (split == null || split.$2 != 'BATCH' || split.$3.isEmpty) return;
    final ref = split.$3.first;
    if (ref.length < 2) return;
    final id = ref.substring(1);
    if (ref.startsWith('+') && split.$3.length > 1) {
      contexts[id] =
          BatchContext(split.$3[1], IrcParser.tagValueFromLine(line, 'batch'));
    } else if (ref.startsWith('-')) {
      final removed = <String>{id};
      var changed = true;
      while (changed) {
        changed = false;
        for (final entry in contexts.entries) {
          if (removed.contains(entry.value.parent) && removed.add(entry.key)) {
            changed = true;
          }
        }
      }
      contexts.removeWhere((key, _) => removed.contains(key));
    }
  }
}
