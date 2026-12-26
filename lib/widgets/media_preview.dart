import 'dart:convert';
import 'package:flutter/material.dart';
import '../services/preview_loader.dart';
import '../services/app_settings_service.dart';
import '../models/app_settings.dart';

class MediaPreview extends StatefulWidget {
  final String url;
  final PreviewLoader? loader;
  final bool autoLoad;
  const MediaPreview(
      {super.key, required this.url, required this.autoLoad, this.loader});
  @override
  State<MediaPreview> createState() => _MediaPreviewState();
}

class _MediaPreviewState extends State<MediaPreview> {
  PreviewPayload? _payload;
  bool _loading = false;
  AppSettings _settings = const AppSettings();
  @override
  void initState() {
    super.initState();
    _prepare();
  }

  Future<void> _prepare() async {
    _settings = await AppSettingsService().getSettings();
    final metered = await (widget.loader ?? PreviewLoader.instance).isMetered();
    if (mounted &&
        widget.autoLoad &&
        (!metered || _settings.previewsOnMetered)) {
      _load();
    }
  }

  Future<void> _load({bool override = false}) async {
    setState(() => _loading = true);
    final payload = await (widget.loader ?? PreviewLoader.instance).load(
        widget.url,
        maxBytes: _settings.previewMaxBytes,
        cacheBytes: _settings.previewCacheBytes,
        override: override);
    if (mounted) {
      setState(() {
        _payload = payload;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Padding(
          padding: EdgeInsets.all(8), child: LinearProgressIndicator());
    }
    final payload = _payload;
    if (payload == null) {
      return TextButton.icon(
          onPressed: _load,
          icon: const Icon(Icons.image_outlined),
          label: const Text('Load preview'));
    }
    if (payload.tooLarge) {
      return Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text('Preview exceeds limit (${(payload.length / 1024).ceil()} KB)'),
        TextButton(
            onPressed: () => _load(override: true),
            child: const Text('Load anyway (up to 32 MB)'))
      ]);
    }
    if (payload.data == null) {
      return TextButton(
          onPressed: _load, child: const Text('Preview unavailable · Retry'));
    }
    if (payload.type.toLowerCase().startsWith('image/')) {
      return ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 240),
          child: Image.memory(payload.data!,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) =>
                  const Text('Image preview unavailable')));
    }
    final text = utf8.decode(payload.data!, allowMalformed: true);
    final title = RegExp(r'<title[^>]*>([^<]+)</title>', caseSensitive: false)
        .firstMatch(text)
        ?.group(1);
    return Padding(
        padding: const EdgeInsets.all(8),
        child: Text(title ?? '${payload.length} bytes · ${payload.type}',
            maxLines: 3, overflow: TextOverflow.ellipsis));
  }
}
