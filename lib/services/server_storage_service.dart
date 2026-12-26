import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vittix_irc/models/server_config.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class ServerStorageService {
  Future<List<ServerConfig>> getPublicServers() async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = prefs.getString(_key);
    if (encoded == null) return [];
    return (jsonDecode(encoded) as List)
        .map((row) => ServerConfig.fromJson(row as Map<String, dynamic>))
        .toList();
  }

  static const String _key = 'irc_servers';

  final _secureStorage = const FlutterSecureStorage();

  String _passwordKey(String serverId) => 'irc_server_password_$serverId';

  Future<List<ServerConfig>> getServers() async {
    final prefs = await SharedPreferences.getInstance();
    final jsonString = prefs.getString(_key);

    if (jsonString == null || jsonString.isEmpty) {
      return [];
    }

    final List decoded = jsonDecode(jsonString) as List;

    final servers = decoded
        .map((item) => ServerConfig.fromJson(item as Map<String, dynamic>))
        .toList();

    final result = <ServerConfig>[];

    for (final server in servers) {
      final password = await _secureStorage.read(
        key: _passwordKey(server.id),
      );

      final extraEncoded =
          await _secureStorage.read(key: 'irc_extra_${server.id}');
      final extra = extraEncoded == null
          ? <String, dynamic>{}
          : jsonDecode(extraEncoded) as Map<String, dynamic>;
      result.add(server.copyWith(
          password: password,
          serverPassword: extra['serverPassword'] as String?,
          nickServPassword: extra['nickServPassword'] as String?,
          clientKeyPassword: extra['clientKeyPassword'] as String?,
          autoCommands: (extra['autoCommands'] as List? ?? []).cast<String>()));
    }

    return result;
  }

  Future<void> saveServers(List<ServerConfig> servers) async {
    final prefs = await SharedPreferences.getInstance();

    final jsonString = jsonEncode(
      servers.map((server) => server.toJson()).toList(),
    );

    await prefs.setString(_key, jsonString);
  }

  Future<void> _saveExtras(ServerConfig server) => _secureStorage.write(
      key: 'irc_extra_${server.id}',
      value: jsonEncode({
        'serverPassword': server.serverPassword,
        'nickServPassword': server.nickServPassword,
        'clientKeyPassword': server.clientKeyPassword,
        'autoCommands': server.autoCommands
      }));

  Future<void> addServer(ServerConfig server) async {
    await _saveExtras(server);
    final servers = await getServers();

    servers.add(
      server.copyWith(password: null),
    );

    await saveServers(servers);

    if (server.password != null && server.password!.isNotEmpty) {
      await _secureStorage.write(
        key: _passwordKey(server.id),
        value: server.password,
      );
    }
  }

  Future<void> updateServer(ServerConfig updatedServer) async {
    await _saveExtras(updatedServer);
    final servers = await getServers();

    final index = servers.indexWhere((s) => s.id == updatedServer.id);

    final cleanServer = updatedServer.copyWith(password: null);

    if (index == -1) {
      servers.add(cleanServer);
    } else {
      servers[index] = cleanServer;
    }

    await saveServers(servers);

    if (updatedServer.password != null && updatedServer.password!.isNotEmpty) {
      await _secureStorage.write(
        key: _passwordKey(updatedServer.id),
        value: updatedServer.password,
      );
    } else {
      await _secureStorage.delete(
        key: _passwordKey(updatedServer.id),
      );
    }
  }

  Future<void> deleteServer(String id) async {
    await _secureStorage.delete(key: 'irc_extra_$id');
    final servers = await getServers();
    servers.removeWhere((server) => server.id == id);
    await saveServers(servers);

    await _secureStorage.delete(
      key: _passwordKey(id),
    );
  }
}
