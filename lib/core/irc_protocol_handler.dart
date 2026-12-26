import 'dart:convert';
import 'irc_parser.dart';
import 'scram_sha256.dart';
import '../models/server_config.dart';
import '../models/send_result.dart';

/// Stateful IRC registration/CAP/SASL machine; transport is supplied by its owner.
class IrcProtocolHandler {
  final Future<SendResult> Function(String) sendRaw;
  final void Function(String) notice, onAuthFailed, _observeStsPolicy;
  final void Function() onReady;
  final ServerConfig? Function() getConfig;
  final String? Function() nick;
  IrcProtocolHandler(
      {required this.sendRaw,
      required this.notice,
      required this.onAuthFailed,
      required this.onReady,
      required this.getConfig,
      required this.nick,
      required void Function(String) observeSts})
      : _observeStsPolicy = observeSts;
  bool registrationComplete = false, authFailed = false;
  bool _capEndSent = false, _awaitingSaslResult = false;
  final List<String> _pendingCapReqs = [];
  final Set<String> _inFlight = {};
  final Set<String> acknowledgedCaps = {},
      _advertisedSaslMechs = {},
      _continuityRequested = {};
  ScramSha256Client? _scram;
  String? lastDiagnostic;
  void reset() {
    registrationComplete = false;
    authFailed = false;
    _capEndSent = false;
    _awaitingSaslResult = false;
    _scram = null;
    lastDiagnostic = null;
    _pendingCapReqs.clear();
    _inFlight.clear();
    acknowledgedCaps.clear();
    _advertisedSaslMechs.clear();
    _continuityRequested.clear();
  }

  void _failure() {
    onAuthFailed(
        lastDiagnostic ?? 'Authentication failed. Edit credentials and retry.');
  }

  bool handle(String line) {
    {
      final cap = IrcParser.parseCapLine(line);
      if (cap != null) {
        _handleCapLine(cap);
        return true;
      }
    }

    final config = getConfig();

    // A rejected server password is not transient: retrying with the same
    // credentials would hammer the server (and risk a k-line), so stop.
    if (!registrationComplete && IrcParser.numericFromLine(line) == '464') {
      lastDiagnostic =
          'Server password rejected (464). Edit server credentials.';
      authFailed = true;
      _failure();
      notice(
        'Server password incorrect; auto-reconnect stopped.',
      );
    }

    // SASL payload exchange once sasl has been ACKed during registration.
    if (config != null &&
        config.useSasl &&
        !registrationComplete &&
        _awaitingSaslResult) {
      final numeric = IrcParser.numericFromLine(line);

      if (numeric == '903' || numeric == '907') {
        _awaitingSaslResult = false;
        _scram = null;
        _advanceCapNegotiation();
        return true;
      }

      if (numeric == '904' || numeric == '905' || numeric == '906') {
        lastDiagnostic =
            'SASL $numeric failed. Edit authentication credentials or mechanism.';
        authFailed = true;
        _failure();
        _scram = null;
        _awaitingSaslResult = false;
        _sendCapEnd();
        notice(
          'SASL authentication failed; auto-reconnect stopped. '
          'Check your credentials and reconnect.',
        );
        return true;
      }

      if (line.startsWith('AUTHENTICATE ')) {
        _handleSaslPayload(config, line);
        return true;
      }
    }

    if (IrcParser.isWelcome(line) && !authFailed) {
      registrationComplete = true;
      onReady();
      // Safety net: never leave a server waiting in CAP negotiation, even if
      // it never sent an explicit ACK/NAK (or predates CAP entirely).
      _sendCapEnd();
    }

    return false;
  }

  void _handleSaslPayload(ServerConfig config, String line) {
    final payload = line.substring('AUTHENTICATE '.length);
    final scram = _scram;

    if (scram != null) {
      if (payload.isEmpty || payload == '+') {
        _abortSasl('SCRAM: unexpected empty payload from server');
        return;
      }

      final String decoded;
      try {
        decoded = utf8.decode(base64Decode(payload));
      } on FormatException {
        _abortSasl('SCRAM: malformed payload from server');
        return;
      }

      if (decoded.startsWith('v=')) {
        if (!scram.verifyServerFinal(decoded)) {
          authFailed = true;
          _failure();
          _scram = null;
          _awaitingSaslResult = false;
          _sendCapEnd();
          notice(
            'SCRAM: server signature mismatch; connection not trusted. '
            'Auto-reconnect stopped.',
          );
          return;
        }
        // Server proven; registration finishes with the 903 numeric.
        return;
      }

      final clientFinal = scram.handleServerFirst(
        decoded,
        config.password ?? '',
      );

      if (clientFinal == null) {
        _abortSasl('SCRAM: server sent an invalid challenge');
        return;
      }

      sendRaw('AUTHENTICATE ${base64Encode(utf8.encode(clientFinal))}');
      return;
    }

    // PLAIN: the server asks for credentials with an empty payload ("+").
    if (payload == '+') {
      final authString = base64Encode(
        utf8.encode(
          '${config.loginUsername}\u0000${config.loginUsername}\u0000${config.password}',
        ),
      );

      sendRaw('AUTHENTICATE $authString');
    }
  }

  void _abortSasl(String reason) {
    lastDiagnostic = reason;
    authFailed = true;
    _failure();
    sendRaw('AUTHENTICATE *');
    _scram = null;
    _awaitingSaslResult = false;
    _sendCapEnd();
    notice(reason);
  }

  void _handleCapLine(({String subcommand, List<String> caps}) cap) {
    switch (cap.subcommand) {
      case 'ACK':
        for (final value in cap.caps) {
          final name = value.replaceFirst(RegExp(r'^-'), '').split('=').first;
          _inFlight.remove(name);
          if (value.startsWith('-')) {
            acknowledgedCaps.remove(name);
          } else {
            acknowledgedCaps.add(name);
          }
        }

        if (cap.caps.contains('sasl')) {
          _startSasl();
        }

        _advanceCapNegotiation();
        break;

      case 'NAK':
        for (final name in cap.caps) {
          _inFlight.remove(name.split('=').first);
        }
        _advanceCapNegotiation();
        break;

      case 'LS':
        _observeServerCapabilities(cap.caps);
        break;
    }
  }

  void _startSasl() {
    final config = getConfig();
    if (config == null) return;

    _awaitingSaslResult = true;

    // Prefer SCRAM when the server advertises it: the password never leaves
    // the device. Fall back to PLAIN otherwise.
    final desired = config.saslMechanism;
    if (desired != 'auto' &&
        _advertisedSaslMechs.isNotEmpty &&
        !_advertisedSaslMechs.contains(desired)) {
      _abortSasl('Selected SASL mechanism is unavailable');
      return;
    }
    if (desired == 'SCRAM-SHA-256' ||
        (desired == 'auto' && _advertisedSaslMechs.contains('SCRAM-SHA-256'))) {
      _scram = ScramSha256Client(username: config.loginUsername);
      sendRaw('AUTHENTICATE SCRAM-SHA-256');
    } else {
      sendRaw('AUTHENTICATE PLAIN');
    }
  }

  /// Sends the next queued CAP REQ; once the queue is drained and SASL is
  /// not in flight, finishes negotiation.
  void _requestCapability(String name) {
    _inFlight.add(name);
    sendRaw('CAP REQ :$name');
  }

  void _advanceCapNegotiation() {
    if (_inFlight.isNotEmpty) return;
    if (_pendingCapReqs.isNotEmpty) {
      _requestCapability(_pendingCapReqs.removeAt(0));
      return;
    }

    if (!_awaitingSaslResult) {
      _sendCapEnd();
    }
  }

  /// Records capabilities advertised via CAP LS: STS policies (observed only)
  /// and the SASL mechanisms the server supports.
  void _observeServerCapabilities(List<String> caps) {
    for (final name in ['message-tags', 'echo-message', 'labeled-response']) {
      if (caps.contains(name) && _continuityRequested.add(name)) {
        if (!_capEndSent && _pendingCapReqs.isNotEmpty) {
          _pendingCapReqs.add(name);
        } else {
          _requestCapability(name);
        }
      }
    }
    for (final cap in caps) {
      if (cap.startsWith('sts=')) {
        _observeStsPolicy(cap.substring(4));
        continue;
      }

      if (cap == 'sasl') {
        // No mechanism list advertised (pre-3.2 servers); PLAIN stays the
        // default choice.
        continue;
      }

      if (cap.startsWith('sasl=')) {
        _advertisedSaslMechs.addAll(
          cap
              .substring(5)
              .split(',')
              .map((m) => m.trim().toUpperCase())
              .where((m) => m.isNotEmpty),
        );
      }
    }
  }

  void _sendCapEnd() {
    if (_capEndSent) return;
    _capEndSent = true;
    sendRaw('CAP END');
  }

  void begin(ServerConfig config) {
    if (config.serverPassword?.isNotEmpty ?? false) {
      sendRaw('PASS ${config.serverPassword}');
    }
    final useSasl = config.useSasl &&
        config.password != null &&
        config.password!.isNotEmpty;

    // Each capability is requested on its own line: a REQ containing any
    // unknown capability is NAKed as a whole, so combining them would lose
    // the ones the server does know. sasl goes last so its ACK — which
    // starts authentication — arrives after everything else settled.
    _pendingCapReqs.addAll([
      'server-time',
      'batch',
      'typing',
      'chathistory',
      'draft/chathistory',
      if (useSasl) 'sasl',
    ]);

    // Observe-only LS: lets us learn STS policies and the SASL mechanism
    // list without requesting caps we do not implement. Servers without CAP
    // support reply 421, which is harmless, and the 001 handler below still
    // sends CAP END as a fallback.
    sendRaw('CAP LS 302');

    if (_pendingCapReqs.isNotEmpty) {
      sendRaw('CAP REQ :${_pendingCapReqs.removeAt(0)}');
    }

    sendRaw('NICK ${nick() ?? config.nickname}');
    sendRaw('USER ${config.loginUsername} 0 * :${config.realName}');
  }
}
