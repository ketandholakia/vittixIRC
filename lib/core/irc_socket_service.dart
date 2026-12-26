import 'outbound_send_queue.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'irc_message_splitter.dart';
import '../models/send_result.dart';
export '../models/send_result.dart';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:vittix_irc/core/irc_parser.dart';
import 'irc_protocol_handler.dart';
import 'package:vittix_irc/models/server_config.dart';
import 'package:vittix_irc/services/sts_policy_store.dart';
import 'package:vittix_irc/services/tls_pin_store.dart';

enum IrcConnectionStatus {
  disconnected,
  connecting,
  connected,
  error,
  authenticating,
  reconnecting,
  authFailed,
}

class IrcSocketService {
  IrcSocketService({this.sendInterval = const Duration(milliseconds: 800)});
  final Duration sendInterval;
  bool _disposed = false;
  Future<void>? _disposing;
  late final protocol = IrcProtocolHandler(
      sendRaw: sendRaw,
      notice: _lineController.add,
      onAuthFailed: (reason) {
        lastDiagnostic = reason;
        _emitStatus(IrcConnectionStatus.authFailed);
      },
      onReady: () {
        _recentDrops.clear();
        _emitStatus(IrcConnectionStatus.connected);
        _onLoginSuccess();
      },
      getConfig: () => _currentConfig,
      nick: () => _currentNick,
      observeSts: _observeStsPolicy);
  late final sendQueue = OutboundSendQueue(sendInterval);
  int _generation = 0;
  IrcConnectionStatus _currentStatus = IrcConnectionStatus.disconnected;
  String? lastDiagnostic;
  IrcConnectionStatus get currentStatus => _currentStatus;
  bool hasCapability(String name) => protocol.acknowledgedCaps.contains(name);

  bool get isRegistered =>
      protocol.registrationComplete && !protocol.authFailed && isConnected;

  void _emitStatus(IrcConnectionStatus status) {
    _currentStatus = status;
    if (!_disposed) _statusController.add(status);
  }

  @visibleForTesting
  void attachSocket(Socket socket, {bool registered = false}) {
    _socket = socket;
    sendQueue.reset();
    protocol.registrationComplete = registered;

    unawaited(socket.done.then<void>((_) {},
        onError: (Object error, StackTrace stack) {
      if (identical(_socket, socket)) _handleUnexpectedDisconnect();
    }));
  }

  Socket? _socket;
  StreamSubscription<String>? _subscription;
  ServerConfig? _currentConfig;
  String? _currentNick;
  String? _selfHostmask;
  int _nickRetryCount = 0;
  static const int _maxNickRetries = 5;
  Timer? _reconnectTimer;
  Timer? _heartbeatTimer;
  ServerConfig? _lastConfig;

  List<String> _autoJoinChannels = [];
  bool _manualDisconnect = false;
  bool _autoReconnect = true;
  bool _isAppInBackground = false;

  int _reconnectAttempts = 0;
  int? _lastReconnectDelaySeconds;
  DateTime? _lastLineReceivedAt;

  // Reconnect intelligence.

  final List<DateTime> _recentDrops = [];

  // TLS pinning / STS state for the active connection attempt.
  String? _expectedTlsPin;
  bool _certRejected = false;
  String _activeHost = '';
  int _activePort = 0;
  bool _activeTls = false;

  static const Duration _heartbeatInterval = Duration(seconds: 45);
  static const Duration _staleConnectionTimeout = Duration(minutes: 3);
  static const int _flapDropThreshold = 3;
  static const Duration _flapDetectionWindow = Duration(minutes: 15);
  static const int _flapCooldownSeconds = 300;

  final _lineController = StreamController<String>.broadcast();
  final _statusController = StreamController<IrcConnectionStatus>.broadcast();

  Stream<String> get lines => _lineController.stream;
  Stream<IrcConnectionStatus> get status => _statusController.stream;

  bool get isConnected => _socket != null;
  String? get currentNick => _currentNick;
  int get reconnectAttempts => _reconnectAttempts;
  int? get lastReconnectDelaySeconds => _lastReconnectDelaySeconds;

  Future<void> connect(ServerConfig config) async {
    if (_disposed) throw StateError('Socket service is disposed');
    if (kIsWeb) {
      throw UnsupportedError(
        'Direct IRC TCP connections are not supported on Flutter web. '
        'Run this app on Android, iOS, desktop, or use a server-side IRC proxy.',
      );
    }

    lastDiagnostic = null;
    _lastConfig = config;
    _manualDisconnect = false;
    _certRejected = false;
    protocol.reset();
    _reconnectTimer?.cancel();

    await disconnect(sendQuit: false, manual: false);
    final attempt = _generation;

    _currentConfig = config;
    _currentNick = config.nickname;
    _selfHostmask = null;
    _nickRetryCount = 0;
    _emitStatus(IrcConnectionStatus.connecting);

    // Enforce a learned STS policy: a host that advertised STS must not be
    // contacted over plaintext, so upgrade to its advertised secure port.
    var host = config.host;
    var port = config.port;
    var useTls = config.useTls;

    final stsPolicy = await StsPolicyStore().policyFor(host);
    if (stsPolicy != null &&
        !stsPolicy.isExpired &&
        !useTls &&
        stsPolicy.securePort > 0) {
      _lineController.add(
        'STS: ${config.host} requires TLS; connecting to port ${stsPolicy.securePort}',
      );
      port = stsPolicy.securePort;
      useTls = true;
    }

    _activeHost = host;
    _activePort = port;
    _activeTls = useTls;

    // TOFU pin preloaded so the certificate callback can stay synchronous.
    _expectedTlsPin = useTls ? await TlsPinStore().pinFor(config.id) : null;

    try {
      Socket connection;
      if (useTls) {
        SecurityContext? context;
        if (config.clientCertificatePath?.isNotEmpty ?? false) {
          context = SecurityContext(withTrustedRoots: true);
          context.useCertificateChain(config.clientCertificatePath!);
          if (config.clientPrivateKeyPath?.isNotEmpty ?? false) {
            context.usePrivateKey(config.clientPrivateKeyPath!,
                password: config.clientKeyPassword);
          }
        }
        connection = await SecureSocket.connect(
          host,
          port,
          timeout: const Duration(seconds: 15),
          context: context,
          onBadCertificate: (certificate) =>
              _shouldAcceptCertificate(config, certificate),
        );
      } else {
        connection = await Socket.connect(
          host,
          port,
          timeout: const Duration(seconds: 15),
        );
      }

      if (_disposed || attempt != _generation) {
        connection.destroy();
        return;
      }
      attachSocket(connection);
      _lastLineReceivedAt = DateTime.now();
      _reconnectAttempts = 0;
      _emitStatus(IrcConnectionStatus.authenticating);

      protocol.begin(config);
      _startHeartbeat();

      _subscription = _socket!
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
        (line) {
          _handleIncomingLine(line);
        },
        onError: (error) {
          if (_socket == null) return;
          _cleanupClosedSocket();
          _emitStatus(IrcConnectionStatus.error);
          _scheduleReconnect();
        },
        onDone: () {
          if (_socket == null) return;
          _cleanupClosedSocket();
          _emitStatus(protocol.authFailed
              ? IrcConnectionStatus.authFailed
              : IrcConnectionStatus.disconnected);
          _scheduleReconnect();
        },
        cancelOnError: false,
      );
    } catch (e) {
      if (_disposed || attempt != _generation) return;
      lastDiagnostic = e is HandshakeException
          ? 'TLS handshake failed. Verify TLS, port and certificate settings.'
          : e is TimeoutException
              ? 'Connection timed out. Check the host, port and network.'
              : 'Connection failed. Check host, port, network and client certificate settings.';
      _emitStatus(IrcConnectionStatus.error);
      rethrow;
    }
  }

  /// TOFU (trust-on-first-use) check for certificates that fail normal CA
  /// validation (self-signed certs, typical for bouncers). CA-valid chains
  /// never reach this callback, so routine CA renewal cannot trip the pin.
  bool _shouldAcceptCertificate(
      ServerConfig config, X509Certificate certificate) {
    final fingerprint = sha256.convert(certificate.der).toString();

    if (_expectedTlsPin == null) {
      _expectedTlsPin = fingerprint;
      unawaited(TlsPinStore().setPin(config.id, fingerprint));
      _lineController.add(
        'TLS: pinned self-signed certificate for ${config.host} '
        '(sha256/${fingerprint.substring(0, 12)})',
      );
      return true;
    }

    if (_expectedTlsPin == fingerprint) return true;

    _certRejected = true;
    _lineController.add(
      'TLS certificate for ${config.host} changed since first connection '
      '(was sha256/${_expectedTlsPin!.substring(0, 12)}, '
      'now sha256/${fingerprint.substring(0, 12)}). Connection refused. '
      'Delete and re-add the server to accept the new certificate.',
    );
    return false;
  }

  void _handleIncomingLine(String line) {
    _lastLineReceivedAt = DateTime.now();
    _logLine('<', line);
    final prefix = IrcParser.splitLine(line)?.$1;
    if (prefix != null &&
        prefix.contains('!') &&
        prefix.split('!').first.toLowerCase() == _currentNick?.toLowerCase()) {
      _selfHostmask = prefix;
    }

    final pingToken = IrcParser.parsePingToken(line);
    if (pingToken != null) {
      sendRaw('PONG $pingToken');
      return;
    }

    if (protocol.handle(line)) return;

    if (IrcParser.isNicknameInUse(line)) {
      _handleNicknameInUse();
      return;
    }

    final nickChange = IrcParser.parseOwnNickChange(
      line: line,
      currentNick: _currentNick ?? _currentConfig?.nickname ?? '',
    );

    if (nickChange != null) {
      _currentNick = nickChange;
    }

    _lineController.add(line);
  }

  /// Handles an AUTHENTICATE payload from the server, for either the PLAIN
  /// credential push or the SCRAM challenge/response steps.
  /// Records an STS policy advertised via CAP LS. The capability is observed
  /// only — it is never requested.
  void _observeStsPolicy(String value) {
    final parsed = IrcParser.parseStsCapValue(
      value,
      isTlsConnection: _activeTls,
      currentPort: _activePort,
    );

    if (parsed == null) return;

    if (parsed.durationSeconds <= 0) {
      unawaited(StsPolicyStore().delete(_activeHost));
    } else {
      unawaited(StsPolicyStore().upsert(StsPolicy(
        host: _activeHost,
        securePort: parsed.securePort,
        durationSeconds: parsed.durationSeconds,
        createdAt: DateTime.now(),
      )));
    }
  }

  void _handleNicknameInUse() {
    final config = _currentConfig;
    if (config == null) return;

    if (_nickRetryCount >= _maxNickRetries) {
      _lineController.add(
        'Nickname conflict: maximum alternate nickname attempts reached',
      );
      return;
    }

    lastDiagnostic =
        'Nickname in use. Trying an alternate nickname; edit your nickname if needed.';
    _nickRetryCount++;

    final baseNick = config.nickname;
    final newNick = _nickRetryCount < _maxNickRetries
        ? '$baseNick${'_' * _nickRetryCount}'
        : '${baseNick}123';

    _currentNick = newNick;

    sendRaw('NICK $newNick');

    _lineController.add(
      'Nickname already in use. Trying $newNick...',
    );
  }

  void setAutoJoinChannels(List<String> channels) {
    _autoJoinChannels = channels;
  }

  void _onLoginSuccess() {
    final config = _currentConfig;
    if (config == null) return;

    if (config.nickServPassword?.isNotEmpty ?? false) {
      sendRaw('PRIVMSG NickServ :IDENTIFY ${config.nickServPassword}');
    }
    for (final command in config.autoCommands) {
      if (command.trim().isNotEmpty) sendRaw(command.trim());
    }
    final channels =
        _autoJoinChannels.isEmpty ? [config.defaultChannel] : _autoJoinChannels;

    for (final channel in channels) {
      if (channel.isNotEmpty) {
        sendRaw('JOIN $channel');
      }
    }
  }

  void identifyNickServ() {
    final config = _currentConfig;
    if (config == null) return;

    final password = config.password;
    if (password == null || password.isEmpty) return;

    sendRaw('PRIVMSG NickServ :IDENTIFY $password');
  }

  /// Sends a typing status for [target] (the `typing` client capability).
  /// Silently ignored when the server did not acknowledge the capability.
  void sendTyping(String target, bool active) {
    if (!protocol.acknowledgedCaps.contains('typing')) return;

    sendRaw('@+typing=${active ? 'active' : 'done'} TYPING $target');
  }

  Future<SendResult> sendRaw(String line) async {
    final socket = _socket;
    final generation = _generation;
    if (socket == null) {
      return const SendResult(SendOutcome.notConnected, reason: 'Disconnected');
    }

    // A raw CR/LF inside the payload would terminate the IRC line early and
    // let pasted text inject protocol commands.
    final safeLine = line.replaceAll(RegExp(r'[\r\n]'), ' ');

    final match = RegExp(r'^(?:(@\S+) )?(PRIVMSG|NOTICE) ([^ ]+) :(.*)$')
        .firstMatch(safeLine);
    var lines = [safeLine];
    List<String>? messageParts;
    if (match != null) {
      if (!isRegistered) {
        return const SendResult(SendOutcome.notRegistered,
            reason: 'Waiting for IRC registration');
      }
      try {
        final payload = match[4]!;
        final action =
            payload.startsWith('\u0001ACTION ') && payload.endsWith('\u0001');
        final chunks = IrcMessageSplitter.split(
            action ? payload.substring(8, payload.length - 1) : payload,
            target: match[3]!,
            command: match[2]!,
            tags: match[1] ?? '',
            nick: currentNick ?? '',
            hostmask: _selfHostmask,
            action: action);
        messageParts = chunks;
        lines = chunks
            .map((part) =>
                '${match[1] == null ? '' : '${match[1]} '}${match[2]} ${match[3]} :${action ? '\u0001ACTION $part\u0001' : part}')
            .toList();
      } on FormatException catch (error) {
        return SendResult(SendOutcome.invalidMessage, reason: error.message);
      }
    } else if (utf8.encode('$safeLine\r\n').length > 512) {
      return const SendResult(SendOutcome.invalidMessage,
          reason: 'IRC line exceeds 512 bytes');
    }
    final urgent =
        RegExp(r'^(PASS|PONG|PING|CAP|AUTHENTICATE|NICK|USER|QUIT)( |$)')
            .hasMatch(safeLine);
    return sendQueue.send(lines,
        urgent: urgent,
        messageParts: messageParts,
        valid: () => generation == _generation && identical(socket, _socket),
        write: (line) async {
          _logLine('>', line);
          socket.add(utf8.encode('$line\r\n'));
          await socket.flush();
        },
        onError: () {
          if (identical(socket, _socket)) _handleUnexpectedDisconnect();
        });
  }

  /// Logs raw traffic only in debug builds, with credentials redacted:
  /// SASL payloads, NickServ IDENTIFY, channel join keys and +k modes.
  void _logLine(String direction, String line) {
    if (!kDebugMode) return;
    debugPrint('IRC $direction ${_redactSecrets(line)}');
  }

  String _redactSecrets(String line) {
    if (line.toUpperCase().startsWith('PASS ')) return 'PASS ***';
    var redacted = line;

    redacted = redacted.replaceFirst(
      RegExp(r'^(AUTHENTICATE)\s+\S+$', caseSensitive: false),
      r'$1 ***',
    );

    redacted = redacted.replaceFirst(
      RegExp(r'(IDENTIFY)\s+\S+\s*$', caseSensitive: false),
      r'$1 ***',
    );

    redacted = redacted.replaceFirst(
      RegExp(r'^(JOIN\s+#\S+)\s+\S+\s*$', caseSensitive: false),
      r'$1 ***',
    );

    redacted = redacted.replaceFirst(
      RegExp(r'^(MODE\s+#\S+\s+\+k)\s+\S+\s*$', caseSensitive: false),
      r'$1 ***',
    );

    return redacted;
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(_heartbeatInterval, (_) {
      final socket = _socket;
      if (socket == null) return;

      if (!_isAppInBackground) {
        final lastSeen = _lastLineReceivedAt;
        if (lastSeen != null &&
            DateTime.now().difference(lastSeen) > _staleConnectionTimeout) {
          _lineController.add('Connection timed out. Reconnecting...');
          _handleUnexpectedDisconnect();
          return;
        }
      }

      sendRaw('PING :vittix-${DateTime.now().millisecondsSinceEpoch}');
    });
  }

  void setAppInBackground(bool value) {
    _isAppInBackground = value;

    if (!value && _socket != null) {
      _lastLineReceivedAt = DateTime.now();
    }
  }

  void _handleUnexpectedDisconnect() {
    _cleanupClosedSocket();
    _emitStatus(protocol.authFailed
        ? IrcConnectionStatus.authFailed
        : IrcConnectionStatus.disconnected);
    _scheduleReconnect();
  }

  void _cleanupClosedSocket() {
    _generation++;
    protocol.registrationComplete = false;
    sendQueue.abort();
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;

    _subscription?.cancel();
    _subscription = null;

    try {
      _socket?.destroy();
    } catch (_) {}

    _socket = null;
  }

  Future<void> disconnect({
    bool sendQuit = true,
    bool manual = true,
  }) async {
    _generation++;
    protocol.registrationComplete = false;
    sendQueue.abort();
    if (manual) {
      _manualDisconnect = true;
      _reconnectTimer?.cancel();
    }

    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;

    await _subscription?.cancel();
    _subscription = null;

    try {
      if (sendQuit && _socket != null) {
        _socket!.add(utf8.encode('QUIT :Leaving\r\n'));
      }

      await _socket?.flush();
      await _socket?.close();
    } catch (_) {}

    _socket = null;
    _lastLineReceivedAt = null;
    _lastReconnectDelaySeconds = null;
    _emitStatus(IrcConnectionStatus.disconnected);
  }

  void _scheduleReconnect() {
    if (_disposed) return;
    if (!_autoReconnect) return;
    if (_manualDisconnect) return;
    // Failed authentication and a changed TLS fingerprint are not transient;
    // retrying would fail identically and hammer the server.
    if (protocol.authFailed) return;
    if (_certRejected) return;

    final config = _lastConfig;
    if (config == null) return;

    _reconnectTimer?.cancel();

    _reconnectAttempts++;

    // Flap detection: repeated drops inside the window mean the connection
    // is unstable — back off hard instead of cycling every minute.
    final now = DateTime.now();
    _recentDrops.add(now);
    _recentDrops.removeWhere(
      (t) => now.difference(t) > _flapDetectionWindow,
    );

    final isFlapping = _recentDrops.length >= _flapDropThreshold;
    if (isFlapping) {
      _recentDrops.clear();
      _lineController.add(
        'Connection unstable ($_flapDropThreshold drops in '
        '${_flapDetectionWindow.inMinutes} minutes); pausing auto-reconnect '
        'for $_flapCooldownSeconds s.',
      );
    }

    final delaySeconds = isFlapping
        ? _flapCooldownSeconds
        : switch (_reconnectAttempts) {
            1 => 2,
            2 => 4,
            3 => 8,
            4 => 16,
            5 => 30,
            _ => 60,
          };
    _lastReconnectDelaySeconds = delaySeconds;
    _emitStatus(IrcConnectionStatus.reconnecting);

    _lineController.add(
      'Reconnecting to ${config.host} in ${delaySeconds}s (attempt $_reconnectAttempts)...',
    );

    _reconnectTimer = Timer(Duration(seconds: delaySeconds), () async {
      try {
        await connect(config);
      } catch (_) {
        _scheduleReconnect();
      }
    });
  }

  Future<void> dispose() => _disposing ??= _dispose();
  Future<void> _dispose() async {
    _disposed = true;
    _autoReconnect = false;
    _reconnectTimer?.cancel();
    _heartbeatTimer?.cancel();

    await disconnect();
    await _lineController.close();
    await _statusController.close();
  }
}
