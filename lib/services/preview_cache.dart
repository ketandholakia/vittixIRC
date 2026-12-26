import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

class ByteLruCache {
  int maxBytes;
  int bytes = 0;
  void resize(int budget) {
    maxBytes = budget;
    while ((bytes > maxBytes || _entries.length > 128) && _entries.isNotEmpty) {
      bytes -= _entries.remove(_entries.keys.first)!.length;
    }
  }

  final _entries = <String, Uint8List>{};
  ByteLruCache(this.maxBytes);
  Uint8List? get(String key) {
    final data = _entries.remove(key);
    if (data != null) _entries[key] = data;
    return data;
  }

  void put(String key, Uint8List data) {
    final previous = _entries.remove(key);
    bytes -= previous?.length ?? 0;
    if (data.length <= maxBytes) {
      _entries[key] = data;
      bytes += data.length;
    }
    while ((bytes > maxBytes || _entries.length > 128) && _entries.isNotEmpty) {
      bytes -= _entries.remove(_entries.keys.first)!.length;
    }
  }

  void clear() {
    _entries.clear();
    bytes = 0;
  }
}

class DiskPreviewCache {
  final Map<String, int> _access = {};
  int _sequence = 0;
  final Directory directory;
  int maxBytes;
  final int maxEntries;
  Future<void> _tail = Future.value();
  DiskPreviewCache(this.directory,
      {this.maxBytes = 32 * 1024 * 1024, this.maxEntries = 128});
  File _file(String url) => File(
      p.join(directory.path, '${sha256.convert(utf8.encode(url))}.preview'));
  Future<T> _locked<T>(Future<T> Function() work) {
    final next = _tail.then((_) => work());
    _tail = next.then<void>((_) {}, onError: (Object error) {});
    return next;
  }

  Future<Uint8List?> get(String url) => _locked(() async {
        final file = _file(url);
        if (!await file.exists()) return null;
        _access[file.path] = ++_sequence;
        await file.setLastModified(DateTime.now());
        return file.readAsBytes();
      });
  Future<void> put(String url, Uint8List bytes) => _locked(() async {
        await directory.create(recursive: true);
        if (bytes.length > maxBytes) return;
        await _file(url).writeAsBytes(bytes, flush: true);
        _access[_file(url).path] = ++_sequence;
        await _prune();
      });
  Future<void> _prune() async {
    if (!await directory.exists()) return;
    final files = await directory
        .list()
        .where((f) => f is File && f.path.endsWith('.preview'))
        .cast<File>()
        .toList();
    final stats = <File, FileStat>{for (final f in files) f: await f.stat()};
    files.sort((a, b) {
      final access = (_access[a.path] ?? 0).compareTo(_access[b.path] ?? 0);
      return access != 0
          ? access
          : stats[a]!.modified.compareTo(stats[b]!.modified);
    });
    var size = stats.values.fold<int>(0, (sum, s) => sum + s.size);
    var count = files.length;
    for (final file in files) {
      if (size <= maxBytes && count <= maxEntries) break;
      size -= stats[file]!.size;
      count--;
      await file.delete();
      _access.remove(file.path);
    }
  }

  Future<void> prune() => _locked(_prune);
  Future<void> clear() => _locked(() async {
        _access.clear();
        if (!await directory.exists()) return;
        await for (final file in directory.list()) {
          if (file is File && file.path.endsWith('.preview')) {
            await file.delete();
          }
        }
      });
}
