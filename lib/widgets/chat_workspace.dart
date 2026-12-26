import 'scoped_builder.dart';
import '../screens/chat/widgets/conversation_header.dart';
import '../screens/chat/mentions_hub_screen.dart';
import '../screens/settings/notification_preferences_screen.dart';
import 'package:flutter/material.dart';
import '../models/app_settings.dart';
import '../models/server_config.dart';
import '../screens/chat/chat_screen.dart';
import '../screens/chat/global_message_search_screen.dart';
import '../screens/server/add_server_screen.dart';
import '../services/app_settings_service.dart';
import '../services/server_storage_service.dart';
import '../state/irc_session_controller.dart';
import 'buffer_sidebar.dart';
import 'connection_banner.dart';

class ChatWorkspace extends StatefulWidget {
  final IrcSessionController controller;
  final Widget Function() members;
  final VoidCallback onJoin;
  final VoidCallback onBrowse;
  final Future<void> Function() onSettings;
  final String? initialSharedText;
  const ChatWorkspace(
      {super.key,
      required this.controller,
      required this.members,
      required this.onJoin,
      required this.onBrowse,
      required this.onSettings,
      this.initialSharedText});
  @override
  State<ChatWorkspace> createState() => _ChatWorkspaceState();
}

class _ChatWorkspaceState extends State<ChatWorkspace> {
  AppSettings _settings = const AppSettings();
  bool _showMembers = false;
  bool _navigationModalOpen = false;
  final _navigationRevision = ValueNotifier<int>(0);
  @override
  void dispose() {
    _navigationRevision.dispose();
    super.dispose();
  }

  Future<void> _openNavigation(Widget Function() child,
      {required bool members, required bool reduced}) async {
    if (!reduced) {
      if (members) {
        _scaffold.currentState?.openEndDrawer();
      } else {
        _scaffold.currentState?.openDrawer();
      }
      return;
    }
    _navigationModalOpen = true;
    await showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Close navigation',
        transitionDuration: Duration.zero,
        pageBuilder: (context, _, __) => Align(
            alignment: members ? Alignment.centerRight : Alignment.centerLeft,
            child: SizedBox(
                width: (MediaQuery.sizeOf(context).width * 0.88)
                    .clamp(240.0, 360.0),
                height: double.infinity,
                child: Material(
                    child: SafeArea(
                        child: AnimatedBuilder(
                            animation: Listenable.merge(
                                [widget.controller, _navigationRevision]),
                            builder: (_, __) => child()))))));
    _navigationModalOpen = false;
  }

  final _scaffold = GlobalKey<ScaffoldState>();
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final settings = await AppSettingsService().getSettings();
    if (mounted) setState(() => _settings = settings);
  }

  Future<void> _retry() async {
    try {
      await widget.controller.reconnect();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content:
                Text('Connection failed. Check the network and try again.')));
      }
    }
  }

  Future<void> _credentials() async {
    final updated = await Navigator.push<ServerConfig>(
        context,
        MaterialPageRoute(
            builder: (_) =>
                AddServerScreen(existingServer: widget.controller.server)));
    if (updated == null || !mounted) return;
    try {
      await ServerStorageService().updateServer(updated);
      await widget.controller.reconnect(updated: updated);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not reconnect with these credentials.')));
      }
    }
  }

  Future<void> _channelDetails(String target) async {
    await showDialog<void>(
        context: context,
        builder: (context) => ScopedBuilder(
              source: widget.controller,
              select: () => (
                widget.controller.topicFor(target),
                widget.controller.modesFor(target)
              ),
              builder: (context, _) => AlertDialog(
                title: Text(target),
                scrollable: true,
                content: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Topic',
                          style: TextStyle(fontWeight: FontWeight.bold)),
                      SelectableText(widget.controller.topicFor(target) ??
                          'No topic available'),
                      const SizedBox(height: 16),
                      const Text('Channel modes',
                          style: TextStyle(fontWeight: FontWeight.bold)),
                      Text(widget.controller.modesFor(target).isEmpty
                          ? 'No modes available'
                          : widget.controller.modesFor(target)),
                    ]),
                actions: [
                  TextButton(
                      onPressed: () {
                        widget.controller.requestChannelInfo(target);
                      },
                      child: const Text('Refresh')),
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Close'))
                ],
              ),
            ));
  }

  @override
  Widget build(BuildContext context) => ScopedBuilder(
      source: widget.controller,
      select: () => (
            widget.controller.state.activeTarget,
            widget.controller.state.status,
            widget.controller.server,
            widget.controller.irc.lastDiagnostic,
            widget
                    .controller
                    .rulesByTarget[
                        widget.controller.state.activeTarget?.toLowerCase()]
                    ?.silenced() ??
                false
          ),
      configuration: (_settings, _showMembers),
      builder: (context, _) {
        final controller = widget.controller;
        final expanded = MediaQuery.sizeOf(context).width >= 840;
        final reduced = MediaQuery.disableAnimationsOf(context);
        final target = controller.state.activeTarget;
        Widget sidebar() => ScopedBuilder(
            source: controller,
            select: () => (
                  controller.state.channels,
                  Object.hashAllUnordered(controller.rulesByTarget.entries
                      .where((e) => e.value.silenced())
                      .map((e) => e.key))
                ),
            configuration: (target, _settings.bufferOrder),
            builder: (context, _) => BufferSidebar(
                channels: controller.state.channels,
                silenced: controller.rulesByTarget.entries
                    .where((e) => e.value.silenced())
                    .map((e) => e.key)
                    .toSet(),
                selected: target,
                serverName: controller.server.name,
                order: _settings.bufferOrder,
                onServers: () =>
                    Navigator.popUntil(context, (route) => route.isFirst),
                onSelect: (channel) {
                  controller.selectTarget(channel.name);
                  if (!expanded) {
                    if (_navigationModalOpen) {
                      Navigator.pop(context);
                    } else {
                      _scaffold.currentState?.closeDrawer();
                    }
                  }
                },
                onPin: (channel) => controller.togglePinned(channel.name),
                onMove: (channel, delta) =>
                    controller.moveChannel(channel.name, delta),
                onOrderChanged: (order) async {
                  final latest = await AppSettingsService().getSettings();
                  final next = latest.copyWith(
                      bufferOrder: order,
                      hotBuffersMoveToTop: order == BufferOrder.recent);
                  await AppSettingsService().saveSettings(next);
                  await widget.controller.reloadSettings();
                  if (mounted) setState(() => _settings = next);
                  if (mounted) _navigationRevision.value++;
                }));
        return Scaffold(
          key: _scaffold,
          drawer: expanded ? null : Drawer(child: SafeArea(child: sidebar())),
          drawerEnableOpenDragGesture: !reduced,
          endDrawer: expanded ? null : Drawer(child: widget.members()),
          appBar: AppBar(
            toolbarHeight: 80,
            leading: expanded
                ? null
                : IconButton(
                    tooltip: 'Conversations',
                    icon: const Icon(Icons.menu),
                    onPressed: () => _openNavigation(sidebar,
                        members: false, reduced: reduced)),
            automaticallyImplyLeading: false,
            title: ConversationHeader(
                name: target ?? controller.server.name,
                status: controller.state.status,
                paused: target != null &&
                    (controller.rulesByTarget[target.toLowerCase()]
                            ?.silenced() ??
                        false)),
            actions: [
              IconButton(
                  tooltip: 'Search this conversation',
                  onPressed: target == null
                      ? null
                      : () => Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => GlobalMessageSearchScreen(
                                  controller: controller, target: target))),
                  icon: const Icon(Icons.search)),
              IconButton(
                  tooltip: 'Toggle member list',
                  isSelected: _showMembers,
                  onPressed: () {
                    if (expanded) {
                      setState(() => _showMembers = !_showMembers);
                    } else {
                      _openNavigation(widget.members,
                          members: true, reduced: reduced);
                    }
                  },
                  icon: const Icon(Icons.people_outline)),
              PopupMenuButton<String>(
                  tooltip: 'More conversation actions',
                  onSelected: (action) async {
                    switch (action) {
                      case 'inbox':
                        await Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (_) =>
                                    MentionsHubScreen(current: controller)));
                      case 'notifications':
                        if (target != null) {
                          await Navigator.push(
                              context,
                              MaterialPageRoute(
                                  builder: (_) => NotificationPreferencesScreen(
                                      controller: controller, target: target)));
                        }
                      case 'join':
                        widget.onJoin();
                      case 'browse':
                        widget.onBrowse();
                      case 'settings':
                        await widget.onSettings();
                        await _load();
                      case 'servers':
                        Navigator.maybePop(context);
                      case 'details':
                        if (target != null) await _channelDetails(target);
                      case 'density':
                        final current =
                            await AppSettingsService().getSettings();
                        final next = current.copyWith(
                            compactMessages: !current.compactMessages);
                        await AppSettingsService().saveSettings(next);
                        await widget.controller.reloadSettings();
                        if (mounted) setState(() => _settings = next);
                    }
                  },
                  itemBuilder: (_) => [
                        const PopupMenuItem(
                            value: 'inbox',
                            child: Text('Unread & Mentions inbox')),
                        if (target != null)
                          const PopupMenuItem(
                              value: 'notifications',
                              child: Text('Notification rules')),
                        if (target != null && target.startsWith('#'))
                          const PopupMenuItem(
                              value: 'details', child: Text('Channel details')),
                        PopupMenuItem(
                            value: 'density',
                            child: Text(_settings.compactMessages
                                ? 'Use chat bubbles'
                                : 'Use compact IRC rows')),
                        const PopupMenuItem(
                            value: 'join', child: Text('Join channel')),
                        const PopupMenuItem(
                            value: 'browse', child: Text('Browse channels')),
                        const PopupMenuItem(
                            value: 'settings', child: Text('App settings')),
                        const PopupMenuItem(
                            value: 'servers', child: Text('Server list')),
                      ]),
            ],
          ),
          body: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (expanded)
              SizedBox(
                  key: const ValueKey('persistent-sidebar'),
                  width: 240,
                  child: sidebar()),
            if (expanded) const VerticalDivider(width: 1),
            Expanded(
                child: Column(children: [
              ConnectionBanner(
                  status: controller.state.status,
                  onRetry: _retry,
                  onEditCredentials: _credentials,
                  diagnostic: controller.irc.lastDiagnostic,
                  onToggleTls: _credentials),
              Expanded(
                  child: target == null
                      ? const Center(child: Text('Choose a conversation'))
                      : ChatScreen(
                          key: ValueKey('${controller.server.id}/$target'),
                          controller: controller,
                          channelName: target,
                          compactMessages: _settings.compactMessages,
                          initialSharedText: widget.initialSharedText)),
            ])),
            if (expanded && _showMembers)
              SizedBox(
                  key: const ValueKey('persistent-members'),
                  width: 240,
                  child: widget.members()),
          ]),
        );
      });
}
