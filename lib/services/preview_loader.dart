import 'dart:typed_data';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'preview_cache.dart';

class PreviewPayload {
  final Uint8List? data;
  final String type;
  final int length;
  final bool tooLarge;
  const PreviewPayload(
      {this.data, this.type = '', this.length = 0, this.tooLarge = false});
}

class PreviewLoader {
  static final instance = PreviewLoader();
  final http.Client? client;
  final ByteLruCache memory = ByteLruCache(8 * 1024 * 1024);
  DiskPreviewCache? disk;
  PreviewLoader({this.client, this.disk});
  Future<bool> isMetered() async {
    try {
      return await const MethodChannel('vittix_irc/network')
              .invokeMethod<bool>('isMetered') ??
          true;
    } catch (_) {
      return true;
    }
  }

  Future<DiskPreviewCache> _disk(int bytes) async {
    disk ??= DiskPreviewCache(Directory(
        p.join((await getTemporaryDirectory()).path, 'virc_previews')));
    disk!.maxBytes = bytes;
    return disk!;
  }

  Future<PreviewPayload> load(String url,
      {int maxBytes = 2 * 1024 * 1024,
      int cacheBytes = 32 * 1024 * 1024,
      bool override = false}) async {
    final limit =
        override ? 32 * 1024 * 1024 : maxBytes.clamp(1024, 32 * 1024 * 1024);
    memory.resize((cacheBytes ~/ 2).clamp(0, 8 * 1024 * 1024));

    DiskPreviewCache? local;
    Uint8List? cached = memory.get(url);
    try {
      local = await _disk(cacheBytes.clamp(0, 256 * 1024 * 1024));
      await local.prune();
      cached ??= await local.get(url);
    } catch (_) {
      // A missing/unwritable cache must not prevent an explicit preview load.
    }
    if (cached != null) {
      try {
        final meta = jsonDecode(utf8.decode(cached)) as Map<String, dynamic>;
        final bytes = base64Decode(meta['data'] as String);
        if (bytes.length > limit) {
          return PreviewPayload(length: bytes.length, tooLarge: true);
        }
        memory.put(url, cached);
        return PreviewPayload(
            data: bytes, type: meta['type'] as String, length: bytes.length);
      } catch (_) {}
    }
    final uri = Uri.tryParse(url);
    if (uri == null || !['http', 'https'].contains(uri.scheme)) {
      return const PreviewPayload();
    }
    final transport = client ?? http.Client();
    try {
      final response = await transport
          .send(http.Request('GET', uri))
          .timeout(const Duration(seconds: 8));
      final known = response.contentLength;
      if (response.statusCode != 200) return const PreviewPayload();
      if (known != null && known > limit) {
        return PreviewPayload(length: known, tooLarge: true);
      }
      final builder = BytesBuilder(copy: false);
      var length = 0;
      await for (final chunk
          in response.stream.timeout(const Duration(seconds: 8))) {
        length += chunk.length;
        if (length > limit) {
          return PreviewPayload(length: length, tooLarge: true);
        }
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      final type = response.headers['content-type'] ?? '';
      final encoded = Uint8List.fromList(
          utf8.encode(jsonEncode({'type': type, 'data': base64Encode(bytes)})));
      memory.put(url, encoded);
      try {
        await local?.put(url, encoded);
      } catch (_) {
        // The bounded memory cache still works if temporary storage is full.
      }
      return PreviewPayload(data: bytes, type: type, length: bytes.length);
    } catch (_) {
      return const PreviewPayload();
    } finally {
      if (client == null) transport.close();
    }
  }

  Future<void> clear() async {
    memory.clear();
    await (await _disk(32 * 1024 * 1024)).clear();
  }
}
