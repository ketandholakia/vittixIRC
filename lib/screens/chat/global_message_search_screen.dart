import '../../services/server_storage_service.dart';
import '../../state/session_manager.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import '../../models/message_search_result.dart';
import '../../services/history_repository.dart';
import '../../services/message_navigation.dart';
import '../../state/irc_session_controller.dart';

class GlobalMessageSearchScreen extends StatefulWidget {
  final IrcSessionController controller;
  final String? target;
  const GlobalMessageSearchScreen(
      {super.key, required this.controller, this.target});
  @override
  State<GlobalMessageSearchScreen> createState() =>
      _GlobalMessageSearchScreenState();
}

class _GlobalMessageSearchScreenState extends State<GlobalMessageSearchScreen> {
  final _query = TextEditingController(),
      _sender = TextEditingController(),
      _target = TextEditingController();
  int _scope = 0, _request = 0, _limit = 200;
  final Map<String, String> _networkNames = {};
  Future<void> _loadNetworks() async {
    final servers = await ServerStorageService().getPublicServers();
    if (mounted) {
      setState(() => _networkNames.addAll({
            for (final server in servers) server.id: server.name,
            for (final controller in SessionManager.instance.controllers)
              controller.server.id: controller.server.name,
            widget.controller.server.id: widget.controller.server.name
          }));
    }
  }

  DateTimeRange? _dates;
  Timer? _debounce;
  bool _loading = false;
  String? _error;
  List<MessageSearchResult> _results = [];
  @override
  void initState() {
    super.initState();
    _loadNetworks();
    _target.text = '';
    _scope = widget.target == null ? 1 : 0;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    _sender.dispose();
    _target.dispose();
    super.dispose();
  }

  void _schedule(String _) {
    _limit = 200;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), _search);
  }

  Future<void> _search() async {
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await HistoryRepository().search(
          limit: _limit,
          query: _query.text,
          serverId: _scope == 2 ? null : widget.controller.server.id,
          target: _scope == 0
              ? (widget.target ?? widget.controller.state.activeTarget)
              : (_target.text.isEmpty ? null : _target.text),
          sender: _sender.text,
          from: _dates?.start,
          until: _dates == null
              ? null
              : DateTime(
                  _dates!.end.year, _dates!.end.month, _dates!.end.day + 1));
      if (mounted && request == _request) {
        setState(() {
          _results = results;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted && request == _request) {
        setState(() {
          _loading = false;
          _error = 'History search failed. Tap to retry.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Search stored history')),
      body: CustomScrollView(slivers: [
        SliverToBoxAdapter(
            child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(children: [
                  TextField(
                      controller: _query,
                      autofocus: true,
                      decoration: const InputDecoration(
                          labelText: 'Words in history',
                          prefixIcon: Icon(Icons.search)),
                      onChanged: _schedule),
                  DropdownButtonFormField<int>(
                      isExpanded: true,
                      initialValue: _scope,
                      decoration:
                          const InputDecoration(labelText: 'Search scope'),
                      items: const [
                        DropdownMenuItem(
                            value: 0, child: Text('Current buffer')),
                        DropdownMenuItem(
                            value: 1, child: Text('Current network')),
                        DropdownMenuItem(value: 2, child: Text('All networks'))
                      ],
                      onChanged: (value) {
                        setState(() => _scope = value!);
                        _search();
                      }),
                  ExpansionTile(
                      title: const Text('Sender, target and dates'),
                      children: [
                        TextField(
                            controller: _sender,
                            decoration: const InputDecoration(
                                labelText: 'Sender (exact nickname)'),
                            onChanged: _schedule),
                        TextField(
                            controller: _target,
                            enabled: _scope != 0,
                            decoration: const InputDecoration(
                                labelText: 'Channel / target'),
                            onChanged: _schedule),
                        Wrap(children: [
                          TextButton(
                              onPressed: () async {
                                final dates = await showDateRangePicker(
                                    context: context,
                                    firstDate: DateTime(2000),
                                    lastDate: DateTime.now());
                                if (mounted && dates != null) {
                                  setState(() => _dates = dates);
                                  _search();
                                }
                              },
                              child: Text(_dates == null
                                  ? 'Choose date range'
                                  : '${_dates!.start.toLocal().toString().split(' ').first} – ${_dates!.end.toLocal().toString().split(' ').first}')),
                          if (_dates != null)
                            TextButton(
                                onPressed: () {
                                  setState(() => _dates = null);
                                  _search();
                                },
                                child: const Text('Clear dates'))
                        ])
                      ]),
                ]))),
        if (_loading)
          const SliverToBoxAdapter(child: LinearProgressIndicator()),
        if (_error != null)
          SliverToBoxAdapter(
              child: TextButton(onPressed: _search, child: Text(_error!))),
        if (_results.isEmpty)
          const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                  child:
                      Text('Enter words or filters to search stored history')))
        else
          SliverList(
              delegate: SliverChildBuilderDelegate((context, index) {
            if (index == _results.length) {
              return TextButton(
                  onPressed: _loading
                      ? null
                      : () {
                          _limit += 200;
                          _search();
                        },
                  child: const Text('Load more'));
            }
            final result = _results[index];
            return ListTile(
                title: Text('${result.message.sender} · ${result.target}'),
                subtitle: Text(
                    '${_networkNames[result.serverId] ?? 'Stored network'} · ${result.message.text}',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis),
                onTap: () => MessageNavigation.open(context, result,
                    current: widget.controller));
          },
                  childCount:
                      _results.length + (_results.length >= _limit ? 1 : 0))),
      ]));
}
