import 'package:flutter/material.dart';
import '../../models/app_settings.dart';
import '../../services/app_settings_service.dart';
import '../../services/preview_loader.dart';

class PreviewSettingsScreen extends StatefulWidget {
  const PreviewSettingsScreen({super.key});
  @override
  State<PreviewSettingsScreen> createState() => _PreviewSettingsScreenState();
}

class _PreviewSettingsScreenState extends State<PreviewSettingsScreen> {
  AppSettings _settings = const AppSettings();
  final _keywords = TextEditingController();
  bool _loaded = false;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final settings = await AppSettingsService().getSettings();
    if (mounted) {
      setState(() {
        _settings = settings;
        _keywords.text = settings.globalHighlightKeywords.join(', ');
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
    final latest = await AppSettingsService().getSettings();
    await AppSettingsService().saveSettings(latest.copyWith(
        showMediaPreviews: _settings.showMediaPreviews,
        previewMaxBytes: _settings.previewMaxBytes,
        previewCacheBytes: _settings.previewCacheBytes,
        previewsOnMetered: _settings.previewsOnMetered,
        globalHighlightKeywords: _keywords.text
            .split(',')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList()));
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Previews & highlights')),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(children: [
              SwitchListTile(
                  title: const Text('Automatic previews'),
                  subtitle: const Text('Turn off to load each preview on tap'),
                  value: _settings.showMediaPreviews,
                  onChanged: (v) => setState(() =>
                      _settings = _settings.copyWith(showMediaPreviews: v))),
              SwitchListTile(
                  title: const Text('Auto-load on metered networks'),
                  value: _settings.previewsOnMetered,
                  onChanged: (v) => setState(() =>
                      _settings = _settings.copyWith(previewsOnMetered: v))),
              ListTile(
                  title: const Text('Maximum preview download'),
                  trailing: DropdownButton<int>(
                      value: _settings.previewMaxBytes,
                      items: [
                        for (final mb in [1, 2, 5, 10])
                          DropdownMenuItem(
                              value: mb * 1024 * 1024, child: Text('$mb MB'))
                      ],
                      onChanged: (v) => setState(() =>
                          _settings = _settings.copyWith(previewMaxBytes: v)))),
              ListTile(
                  title: const Text('Preview cache budget'),
                  trailing: DropdownButton<int>(
                      value: _settings.previewCacheBytes,
                      items: [
                        for (final mb in [8, 16, 32, 64])
                          DropdownMenuItem(
                              value: mb * 1024 * 1024, child: Text('$mb MB'))
                      ],
                      onChanged: (v) => setState(() => _settings =
                          _settings.copyWith(previewCacheBytes: v)))),
              ListTile(
                  leading: const Icon(Icons.delete_sweep_outlined),
                  title: const Text('Clear preview cache'),
                  onTap: () async {
                    await PreviewLoader.instance.clear();
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                          content: Text('Preview cache cleared')));
                    }
                  }),
              Padding(
                  padding: const EdgeInsets.all(16),
                  child: TextField(
                      controller: _keywords,
                      decoration: const InputDecoration(
                          labelText: 'Global highlight keywords',
                          helperText:
                              'Comma-separated literal words, case-insensitive.'))),
              Padding(
                  padding: const EdgeInsets.all(16),
                  child: FilledButton(
                      onPressed: _save, child: const Text('Save'))),
            ]));
}
