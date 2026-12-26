import 'package:flutter/material.dart';
import '../../../core/irc_socket_service.dart';
import '../../../widgets/connection_banner.dart';

class ConversationHeader extends StatelessWidget {
  final String name;
  final IrcConnectionStatus status;
  final bool paused;
  const ConversationHeader(
      {super.key,
      required this.name,
      required this.status,
      required this.paused});
  @override
  Widget build(BuildContext context) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            Semantics(
                label: 'Connection: ${connectionLabel(status)}',
                child: Text(
                    '${connectionLabel(status)}${paused ? " - Notifications paused" : ""}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12,
                        color:
                            Theme.of(context).colorScheme.onSurfaceVariant))),
          ]);
}
