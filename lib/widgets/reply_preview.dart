import 'package:flutter/material.dart';
import '../models/chat_message.dart';
import '../services/sqlite_message_storage_service.dart';

class ReplyPreview extends StatefulWidget {
  final String server, target, parentId;
  final ValueChanged<ChatMessage> onOpen;
  const ReplyPreview(
      {super.key,
      required this.server,
      required this.target,
      required this.parentId,
      required this.onOpen});
  @override
  State<ReplyPreview> createState() => _ReplyPreviewState();
}

class _ReplyPreviewState extends State<ReplyPreview> {
  late Future<ChatMessage?> _parent;
  void _load() {
    _parent = SqliteMessageStorageService()
        .findIdentity(widget.server, widget.target, msgid: widget.parentId);
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ReplyPreview old) {
    super.didUpdateWidget(old);
    if (old.parentId != widget.parentId || old.target != widget.target) _load();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<ChatMessage?>(
      future: _parent,
      builder: (context, snapshot) {
        final parent = snapshot.data;
        return ListTile(
            dense: true,
            leading: const Icon(Icons.reply),
            title: Text(
                parent == null
                    ? 'Reply to an earlier message'
                    : '${parent.sender}: ${parent.text}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis),
            onTap: parent == null ? null : () => widget.onOpen(parent));
      });
}
