import 'package:flutter/material.dart';
import '../models/app_settings.dart';
import '../models/channel.dart';

class BufferSidebar extends StatefulWidget {
  final Set<String> silenced;
  final String serverName;
  final List<Channel> channels;
  final String? selected;
  final BufferOrder order;
  final ValueChanged<BufferOrder> onOrderChanged;
  final ValueChanged<Channel> onSelect;
  final ValueChanged<Channel> onPin;
  final void Function(Channel, int)? onMove;
  final VoidCallback? onServers;
  const BufferSidebar(
      {super.key,
      required this.serverName,
      this.silenced = const {},
      required this.channels,
      required this.selected,
      required this.order,
      required this.onOrderChanged,
      required this.onSelect,
      required this.onPin,
      this.onMove,
      this.onServers});
  @override
  State<BufferSidebar> createState() => _BufferSidebarState();
}

class _BufferSidebarState extends State<BufferSidebar> {
  String query = '';
  final _tiles = <String, (Object, Widget)>{};
  Widget _tile(Channel channel) {
    final colors = Theme.of(context).colorScheme;
    final snapshot = (
      channel.name,
      channel.unreadCount,
      channel.mentionCount,
      channel.pinned,
      widget.selected?.toLowerCase() == channel.name.toLowerCase(),
      widget.silenced.contains(channel.name.toLowerCase()),
      widget.order,
      widget.onMove != null,
      colors
    );
    final cached = _tiles[channel.name];
    if (cached != null && cached.$1 == snapshot) return cached.$2;
    final child = ListTile(
      selected: widget.selected?.toLowerCase() == channel.name.toLowerCase(),
      contentPadding: const EdgeInsets.only(left: 12, right: 4),
      minTileHeight: 56,
      leading: widget.silenced.contains(channel.name.toLowerCase())
          ? const Tooltip(
              message: 'Notifications paused',
              child: Icon(Icons.notifications_off_outlined))
          : null,
      title: Text(channel.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: channel.unreadCount == 0 && channel.mentionCount == 0
          ? null
          : Wrap(spacing: 4, children: [
              if (channel.unreadCount > 0)
                _badge('${channel.unreadCount} unread',
                    colors.surfaceContainerHighest, colors.onSurface),
              if (channel.mentionCount > 0)
                _badge('${channel.mentionCount} mentions',
                    colors.tertiaryContainer, colors.onTertiaryContainer),
            ]),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
            tooltip: '${channel.pinned ? 'Unpin' : 'Pin'} ${channel.name}',
            onPressed: () => widget.onPin(channel),
            icon: Icon(
                channel.pinned ? Icons.push_pin : Icons.push_pin_outlined)),
        if (widget.order == BufferOrder.manual && widget.onMove != null)
          PopupMenuButton<int>(
              tooltip: 'Move ${channel.name}',
              onSelected: (delta) => widget.onMove!(channel, delta),
              itemBuilder: (_) => const [
                    PopupMenuItem(value: -1, child: Text('Move up')),
                    PopupMenuItem(value: 1, child: Text('Move down'))
                  ]),
      ]),
      onTap: () => widget.onSelect(channel),
    );
    _tiles[channel.name] = (snapshot, child);
    return child;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final names = widget.channels.map((c) => c.name).toSet();
    _tiles.removeWhere((name, _) => !names.contains(name));
    return Material(
        color: colors.surfaceContainerLow,
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Row(children: [
                Expanded(
                    child: Text(widget.serverName,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium)),
                if (widget.onServers != null)
                  IconButton(
                      tooltip: 'Switch network',
                      onPressed: widget.onServers,
                      icon: const Icon(Icons.dns_outlined))
              ])),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: TextField(
                decoration: const InputDecoration(
                    labelText: 'Find a conversation',
                    prefixIcon: Icon(Icons.search)),
                onChanged: (value) =>
                    setState(() => query = value.toLowerCase()),
              )),
          PopupMenuButton<BufferOrder>(
              tooltip: 'Buffer ordering',
              onSelected: widget.onOrderChanged,
              itemBuilder: (_) => const [
                    PopupMenuItem(
                        value: BufferOrder.alphabetical,
                        child: Text('Alphabetical')),
                    PopupMenuItem(
                        value: BufferOrder.manual, child: Text('Manual')),
                    PopupMenuItem(
                        value: BufferOrder.recent,
                        child: Text('Recent activity'))
                  ],
              child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text('Order: ${switch (widget.order) {
                        BufferOrder.alphabetical => 'Alphabetical',
                        BufferOrder.manual => 'Manual',
                        BufferOrder.recent => 'Recent activity'
                      }} ▾')))),
          Expanded(
              child: ListView(children: [
            for (final private in [false, true]) ...[
              Padding(
                  padding: const EdgeInsets.fromLTRB(12, 16, 12, 8),
                  child: Semantics(
                      header: true,
                      child: Text(private ? 'Direct Messages' : 'Channels',
                          style: Theme.of(context).textTheme.titleSmall))),
              for (final channel in _section(private)) _tile(channel),
            ]
          ])),
        ]));
  }

  Widget _badge(String label, Color background, Color foreground) => Semantics(
      label: label,
      child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
              color: background, borderRadius: BorderRadius.circular(8)),
          child:
              Text(label, style: TextStyle(fontSize: 12, color: foreground))));
  List<Channel> _section(bool private) {
    final channels = widget.channels
        .where((c) =>
            c.isPrivate == private && c.name.toLowerCase().contains(query))
        .toList();
    channels.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      if (widget.order == BufferOrder.manual) {
        return widget.channels.indexOf(a).compareTo(widget.channels.indexOf(b));
      }
      if (widget.order == BufferOrder.recent) {
        final recent = (b.lastActivity ?? DateTime(1970))
            .compareTo(a.lastActivity ?? DateTime(1970));
        if (recent != 0) return recent;
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return channels;
  }
}
