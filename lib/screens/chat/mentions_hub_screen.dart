import 'dart:async';
import 'package:flutter/material.dart';
import '../../models/message_search_result.dart';
import '../../services/history_repository.dart';
import '../../services/server_storage_service.dart';
import '../../services/message_navigation.dart';
import '../../state/session_manager.dart';
import '../../state/irc_session_controller.dart';

class MentionsHubScreen extends StatefulWidget {
  final IrcSessionController? current;
  const MentionsHubScreen({super.key, this.current});
  @override
  State<MentionsHubScreen> createState() => _MentionsHubScreenState();
}

class _MentionsHubScreenState extends State<MentionsHubScreen> {
  final _history = HistoryRepository();
  final Map<String, String> _networks = {};
  InboxFilter _filter = InboxFilter.allUnread;
  List<MessageSearchResult> _items = [];
  bool _loading = true;
  int _limit = 500;
  StreamSubscription<void>? _changes;
  Timer? _debounce;
  @override
  void initState() {
    super.initState();
    _load();
    _changes = SessionManager.instance.changes.listen((_) => _refresh());
    widget.current?.addListener(_refresh);
  }

  void _refresh() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), _load);
  }

  @override
  void dispose() {
    _changes?.cancel();
    _debounce?.cancel();
    widget.current?.removeListener(_refresh);
    super.dispose();
  }

  Future<void> _load() async {
    final networks = await ServerStorageService().getPublicServers();
    final names = {
      for (final s in networks) s.id: s.name,
      for (final c in SessionManager.instance.controllers)
        c.server.id: c.server.name,
      if (widget.current != null)
        widget.current!.server.id: widget.current!.server.name
    };
    final filter = _filter;
    final items = await _history.inbox(filter,
        servers: names.keys.toList(), limit: _limit);
    if (mounted && filter == _filter) {
      setState(() {
        _networks
          ..clear()
          ..addAll(names);
        _items = items;
        _loading = false;
      });
    }
  }

  Future<void> _mark(MessageSearchResult? result) async {
    if (result == null) {
      await _history.markAllRead(_networks.keys.toList());
    } else {
      await _history.markRead(result.serverId, result.target);
    }
    final controllers = {
      ...SessionManager.instance.controllers,
      if (widget.current != null) widget.current!
    };
    for (final controller in controllers) {
      if (result != null && controller.server.id == result.serverId) {
        await controller.markReadExplicit(result.target);
      }
      if (result == null) {
        for (final channel in controller.state.channels) {
          await controller.markReadExplicit(channel.name);
        }
      }
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Unread & Mentions'), actions: [
          IconButton(
              tooltip: 'Mark all read',
              onPressed: () => _mark(null),
              icon: const Icon(Icons.done_all))
        ]),
        body: Column(children: [
          Padding(
              padding: const EdgeInsets.all(8),
              child: Wrap(spacing: 8, children: [
                for (final filter in InboxFilter.values)
                  ChoiceChip(
                      label: Text(switch (filter) {
                        InboxFilter.allUnread => 'All Unread',
                        InboxFilter.mentionsAndDMs => 'Mentions & DMs',
                        InboxFilter.bookmarked => 'Bookmarked'
                      }),
                      selected: _filter == filter,
                      onSelected: (_) {
                        setState(() {
                          _filter = filter;
                          _limit = 500;
                        });
                        _load();
                      })
              ])),
          if (_loading) const LinearProgressIndicator(),
          Expanded(
              child: _items.isEmpty
                  ? const Center(child: Text('You’re all caught up'))
                  : ListView.builder(
                      itemCount:
                          _items.length + (_items.length >= _limit ? 1 : 0),
                      itemBuilder: (context, index) {
                        if (index == _items.length) {
                          return TextButton(
                              onPressed: () {
                                _limit += 500;
                                _load();
                              },
                              child: const Text('Load more'));
                        }
                        final item = _items[index];
                        return ListTile(
                          leading: Icon(_filter == InboxFilter.bookmarked
                              ? Icons.bookmark
                              : item.message.isHighlight
                                  ? Icons.alternate_email
                                  : Icons.chat_bubble_outline),
                          title: Text(
                              '${_networks[item.serverId] ?? item.serverId} · ${item.target}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                              '${item.message.sender}: ${item.message.text}',
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis),
                          trailing: IconButton(
                              tooltip: 'Mark buffer read',
                              icon: const Icon(Icons.done),
                              onPressed: () => _mark(item)),
                          onTap: () => MessageNavigation.open(context, item,
                              current: widget.current),
                        );
                      })),
        ]),
      );
}
