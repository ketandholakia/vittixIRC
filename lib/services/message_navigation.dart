import 'package:flutter/material.dart';
import '../models/message_search_result.dart';
import '../screens/chat/chat_shell_screen.dart';
import '../state/irc_session_controller.dart';
import '../state/session_manager.dart';
import 'server_storage_service.dart';

class MessageNavigation {
  static Future<void> open(BuildContext context, MessageSearchResult result,
      {IrcSessionController? current}) async {
    try {
      var controller = SessionManager.instance.controllerFor(result.serverId);
      if (current != null &&
          (result.serverId.isEmpty || result.serverId == current.server.id)) {
        controller = current;
      }
      if (controller == null) {
        final servers = await ServerStorageService().getServers();
        final matches = servers.where((s) => s.id == result.serverId);
        if (matches.isEmpty) {
          throw StateError('Network is no longer configured');
        }
        controller = SessionManager.instance.historySession(matches.first);
      }
      await controller.initialized;
      await controller.openSearchResult(result);
      if (!context.mounted) return;
      if (identical(controller, current)) {
        Navigator.pop(context);
      } else {
        await Navigator.push(
            context,
            MaterialPageRoute(
                builder: (_) => ChatShellScreen(controller: controller!)));
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                'Could not open this message. Check its network configuration.')));
      }
    }
  }
}
