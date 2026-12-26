import '../../widgets/scoped_builder.dart';
import 'widgets/conversation_members.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../widgets/chat_workspace.dart';

import 'package:vittix_irc/core/irc_parser.dart';
import 'package:vittix_irc/models/server_notice.dart';
import 'package:vittix_irc/screens/server/channel_list_screen.dart'
    as server_channel_list;
import 'package:vittix_irc/screens/server/whois_screen.dart';
import 'package:vittix_irc/screens/settings_screen.dart';
import 'package:vittix_irc/state/active_session_registry.dart';
import 'package:vittix_irc/state/irc_session_controller.dart';

class ChatShellScreen extends StatefulWidget {
  final IrcSessionController controller;
  final String? initialTarget;
  final String? initialSharedText;

  const ChatShellScreen({
    super.key,
    required this.controller,
    this.initialTarget,
    this.initialSharedText,
  });

  @override
  State<ChatShellScreen> createState() => _ChatShellScreenState();
}

class _ChatShellScreenState extends State<ChatShellScreen> {
  late final IrcSessionController _controller;
  final Set<String> _pendingKeyDialogs = {};

  @override
  void initState() {
    super.initState();
    _controller = widget.controller;
    _controller.onServerNotice = _handleServerNotice;
    _controller.onInviteReceived = _handleInviteReceived;

    ActiveSessionRegistry.setActive(_controller);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = widget.initialTarget;
      if (target != null) {
        _controller.openTarget(
          target,
          isPrivate: !target.startsWith('#'),
        );
      }
    });
  }

  Widget _buildUsersDrawer() => ScopedBuilder(
      source: _controller,
      select: () {
        final target = _controller.state.activeTarget;
        return (
          target,
          target == null ? null : _controller.usersFor(target),
          target == null ? null : _controller.whoisFor(target),
          _controller.state.friendOnlineStatus,
          Object.hashAll(_controller.friendNicks)
        );
      },
      builder: (context, value) => ConversationMembers(
          target: value.$1,
          users: value.$2 ?? const [],
          whois: value.$3,
          online: value.$4,
          friends: _controller.friendNicks,
          openTarget: _controller.openTarget,
          onAddFriend: _controller.addFriendNick,
          onClear: _confirmClearChatHistory,
          onWhois: _openWhois,
          onUserActions: _showUserActions));

  Future<void> _confirmClearChatHistory(String target) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Clear chat history?'),
          content: Text(
            'This will delete local message history for $target. This cannot be undone.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton.tonal(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Clear'),
            ),
          ],
        );
      },
    );

    if (confirmed != true) return;

    await _controller.clearMessages(target);
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Cleared chat history for $target')),
    );
  }

  Future<void> _openWhois(String nick) async {
    if (nick.isEmpty) return;
    Navigator.pop(context);
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => WhoisScreen(
          controller: _controller,
          nick: nick,
        ),
      ),
    );
  }

  void _showUserActions(String nick) {
    if (nick.isEmpty) return;

    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    nick,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text('User actions'),
                ),
                const SizedBox(height: 8),
                ListTile(
                  leading: const Icon(Icons.chat_bubble_outline),
                  title: const Text('Open PM'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    Navigator.pop(context);
                    _controller.openTarget(
                      nick,
                      isPrivate: true,
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.info_outline),
                  title: const Text('View WHOIS'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _openWhois(nick);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.copy),
                  title: const Text('Copy nick'),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: nick));
                    Navigator.pop(sheetContext);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Copied $nick')),
                    );
                  },
                ),
                ListTile(
                  leading: Icon(
                    Icons.alternate_email,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  title: const Text('Copy mention'),
                  onTap: () {
                    final mention = '$nick: ';
                    Clipboard.setData(ClipboardData(text: mention));
                    Navigator.pop(sheetContext);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Mention copied: $mention')),
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.person_add_alt_1),
                  title: const Text('Add to friends'),
                  onTap: () async {
                    Navigator.pop(sheetContext);
                    await _controller.addFriendNick(nick);
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Added $nick to friends')),
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    ActiveSessionRegistry.clear(_controller);
    if (_controller.onServerNotice == _handleServerNotice) {
      _controller.onServerNotice = null;
    }
    if (_controller.onInviteReceived == _handleInviteReceived) {
      _controller.onInviteReceived = null;
    }
    super.dispose();
  }

  Future<void> _joinChannelDialog() async {
    final channelCtrl = TextEditingController();
    final keyCtrl = TextEditingController();

    final result = await showDialog<({String channel, String? key})>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Join Channel'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: channelCtrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Channel',
                hintText: '#channel',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: keyCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Key / Password',
                hintText: 'Optional',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              var channel = channelCtrl.text.trim();
              final key = keyCtrl.text.trim();

              if (channel.isEmpty) return;
              if (!channel.startsWith('#')) channel = '#$channel';

              Navigator.pop(
                dialogContext,
                (
                  channel: channel,
                  key: key.isEmpty ? null : key,
                ),
              );
            },
            child: const Text('Join'),
          ),
        ],
      ),
    );

    channelCtrl.dispose();
    keyCtrl.dispose();

    if (result == null) return;

    await _controller.joinChannel(
      result.channel,
      key: result.key,
    );
  }

  Future<String?> _askChannelKey(String channel) async {
    final controller = TextEditingController();

    final key = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Channel key required'),
        content: TextField(
          controller: controller,
          autofocus: true,
          obscureText: true,
          decoration: InputDecoration(
            labelText: 'Key for $channel',
            hintText: 'Enter channel password',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final text = controller.text.trim();
              if (text.isEmpty) return;
              Navigator.pop(dialogContext, text);
            },
            child: const Text('Join'),
          ),
        ],
      ),
    );

    controller.dispose();
    return key;
  }

  Future<void> _handleServerNotice(ServerNotice notice) async {
    if (notice.type != ServerNoticeType.error) return;
    if (IrcParser.numericFromLine(notice.rawLine) != '475') return;

    final channel = notice.channel;
    if (channel == null || channel.isEmpty) return;

    final keyId = channel.toLowerCase();
    if (_pendingKeyDialogs.contains(keyId)) return;
    _pendingKeyDialogs.add(keyId);

    final key = await _askChannelKey(channel);

    if (!mounted) return;

    _pendingKeyDialogs.remove(keyId);

    if (key == null || key.isEmpty) return;

    await _controller.joinChannel(
      channel,
      key: key,
    );
  }

  Future<void> _handleInviteReceived(String inviter, String channel) async {
    if (!mounted) return;

    final join = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Channel Invite'),
        content: Text('$inviter invited you to join $channel.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Ignore'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Join'),
          ),
        ],
      ),
    );

    if (join == true) {
      if (!mounted) return;
      await _controller.joinChannel(channel);
    }
  }

  @override
  Widget build(BuildContext context) => ChatWorkspace(
        controller: _controller,
        members: _buildUsersDrawer,
        initialSharedText: widget.initialSharedText,
        onJoin: _joinChannelDialog,
        onBrowse: () => Navigator.push(
            context,
            MaterialPageRoute(
                builder: (_) => server_channel_list.ChannelListScreen(
                    controller: _controller))),
        onSettings: () async => Navigator.push(
            context, MaterialPageRoute(builder: (_) => const SettingsScreen())),
      );
}
