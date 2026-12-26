import 'package:flutter/material.dart';
import '../core/irc_socket_service.dart';

String connectionLabel(IrcConnectionStatus status) => switch (status) {
      IrcConnectionStatus.connected => 'Ready',
      IrcConnectionStatus.connecting => 'Connecting',
      IrcConnectionStatus.authenticating => 'Authenticating',
      IrcConnectionStatus.reconnecting => 'Reconnecting',
      IrcConnectionStatus.authFailed => 'Authentication failed',
      IrcConnectionStatus.disconnected => 'Disconnected',
      IrcConnectionStatus.error => 'Connection failed',
    };

class ConnectionBanner extends StatelessWidget {
  final IrcConnectionStatus status;
  final VoidCallback onRetry;
  final VoidCallback onEditCredentials;
  final VoidCallback? onToggleTls;
  final String? diagnostic;
  const ConnectionBanner(
      {super.key,
      required this.status,
      required this.onRetry,
      required this.onEditCredentials,
      this.onToggleTls,
      this.diagnostic});
  @override
  Widget build(BuildContext context) {
    if (status == IrcConnectionStatus.connected) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    final failed = status == IrcConnectionStatus.authFailed ||
        status == IrcConnectionStatus.error;
    final message = switch (status) {
      IrcConnectionStatus.authFailed =>
        'Authentication failed. Check your credentials.',
      IrcConnectionStatus.reconnecting => 'Reconnecting. Your draft is safe.',
      IrcConnectionStatus.authenticating =>
        'Authenticating. Sending is paused.',
      IrcConnectionStatus.connecting => 'Connecting to your network.',
      _ => 'Connection lost. Your draft is safe.',
    };
    return Semantics(
        liveRegion: true,
        label: 'Connection: ${connectionLabel(status)}',
        child: Material(
          color: failed ? colors.errorContainer : colors.secondaryContainer,
          child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                children: [
                  Text(diagnostic ?? message,
                      style: TextStyle(
                          color: failed
                              ? colors.onErrorContainer
                              : colors.onSecondaryContainer)),
                  if ((status == IrcConnectionStatus.error ||
                          status == IrcConnectionStatus.disconnected) &&
                      onToggleTls != null)
                    TextButton(
                        onPressed: onToggleTls,
                        child: const Text('TLS / port settings')),
                  if (status == IrcConnectionStatus.authFailed)
                    TextButton(
                        style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48)),
                        onPressed: onEditCredentials,
                        child: const Text('Edit credentials'))
                  else if (status == IrcConnectionStatus.disconnected ||
                      status == IrcConnectionStatus.error ||
                      status == IrcConnectionStatus.reconnecting)
                    TextButton(onPressed: onRetry, child: const Text('Retry')),
                ],
              )),
        ));
  }
}
