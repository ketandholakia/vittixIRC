import 'package:flutter/material.dart';
import '../../models/notification_rule.dart';
import '../../state/irc_session_controller.dart';

class NotificationPreferencesScreen extends StatefulWidget {
  final IrcSessionController controller;
  final String target;
  const NotificationPreferencesScreen(
      {super.key, required this.controller, required this.target});
  @override
  State<NotificationPreferencesScreen> createState() =>
      _NotificationPreferencesScreenState();
}

class _NotificationPreferencesScreenState
    extends State<NotificationPreferencesScreen> {
  NotificationMode _mode = NotificationMode.mentionsOnly;
  final _keywords = TextEditingController();
  DateTime? _until;
  bool _loaded = false;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rule = await widget.controller.notificationRules
        .load(widget.controller.server.id, widget.target);
    if (mounted) {
      setState(() {
        _mode = rule.mode;
        _keywords.text = rule.keywords.join(', ');
        _until = rule.snoozedUntil;
        _loaded = true;
      });
    }
  }

  @override
  void dispose() {
    _keywords.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await widget.controller.saveNotificationRule(
        widget.target,
        NotificationRule(
            mode: _mode,
            keywords: _keywords.text
                .split(',')
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty)
                .toList(),
            snoozedUntil: _until));
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: Text('Notifications · ${widget.target}')),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(16), children: [
              DropdownButtonFormField<NotificationMode>(
                  initialValue: _mode,
                  decoration:
                      const InputDecoration(labelText: 'Notification mode'),
                  items: const [
                    DropdownMenuItem(
                        value: NotificationMode.allMessages,
                        child: Text('All messages')),
                    DropdownMenuItem(
                        value: NotificationMode.mentionsOnly,
                        child: Text('Mentions and keywords only')),
                    DropdownMenuItem(
                        value: NotificationMode.muted, child: Text('Muted'))
                  ],
                  onChanged: (mode) => setState(() => _mode = mode!)),
              TextField(
                  controller: _keywords,
                  decoration: const InputDecoration(
                      labelText: 'Highlight keywords (comma separated)',
                      helperText:
                          'Literal, case-insensitive words; regex symbols are treated as text.')),
              const SizedBox(height: 16),
              Text(_until != null && _until!.isAfter(DateTime.now())
                  ? 'Snoozed until ${_until!.toLocal()}'
                  : 'Not snoozed'),
              Wrap(spacing: 8, children: [
                for (final minutes in [15, 60, 480])
                  ActionChip(
                      label: Text(minutes < 60
                          ? '15 minutes'
                          : '${minutes ~/ 60} hours'),
                      onPressed: () => setState(() => _until =
                          DateTime.now().add(Duration(minutes: minutes)))),
                ActionChip(
                    label: const Text('Resume'),
                    onPressed: () => setState(() => _until = null))
              ]),
              FilledButton(
                  onPressed: _save,
                  child: const Text('Save notification rules')),
            ]));
}
