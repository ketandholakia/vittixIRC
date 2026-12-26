import 'dart:async';
import '../models/send_result.dart';

/// Per-connection FIFO with a cancellable pacing timer and serialized writes.
class OutboundSendQueue {
  final Duration interval;
  Future<void> _tail = Future.value(), _writeTail = Future.value();
  Completer<void> _ended = Completer<void>();
  final Set<Timer> _timers = {};
  DateTime? _lastWrite;
  OutboundSendQueue(this.interval);
  bool get hasPendingTimer => _timers.isNotEmpty;
  void abort() {
    if (!_ended.isCompleted) _ended.complete();
    for (final timer in _timers) {
      timer.cancel();
    }
    _timers.clear();
  }

  void reset() {
    abort();
    _ended = Completer<void>();
    _tail = Future.value();
    _writeTail = Future.value();
    _lastWrite = null;
  }

  Future<void> _pace(Duration delay, Future<void> ended) async {
    final ready = Completer<void>();
    final timer = Timer(delay, ready.complete);
    _timers.add(timer);
    try {
      await Future.any([ready.future, ended]);
    } finally {
      timer.cancel();
      _timers.remove(timer);
    }
  }

  Future<SendResult> send(
    List<String> lines, {
    required bool urgent,
    required bool Function() valid,
    required Future<void> Function(String) write,
    required void Function() onError,
    List<String>? messageParts,
  }) async {
    final previous = _tail;
    final complete = Completer<void>();
    final ended = _ended.future;
    final connection = _ended;
    bool connected() =>
        !connection.isCompleted && identical(connection, _ended) && valid();
    if (!urgent) _tail = complete.future;
    try {
      if (!urgent) await Future.any([previous, ended]);
      for (var i = 0; i < lines.length; i++) {
        if (!urgent && _lastWrite != null) {
          final delay = interval - DateTime.now().difference(_lastWrite!);
          if (delay > Duration.zero) await _pace(delay, ended);
        }
        if (!connected()) {
          return SendResult(SendOutcome.notConnected,
              reason: 'Connection lost; remaining text was not sent',
              unsentText: messageParts?.skip(i).join());
        }
        final previousWrite = _writeTail;
        final written = Completer<void>();
        _writeTail = written.future;
        try {
          await Future.any([previousWrite, ended]);
          if (!connected()) throw StateError('Connection closed before write');
          await Future.any([write(lines[i]), ended])
              .timeout(const Duration(seconds: 15));
          if (!connected()) throw StateError('Connection closed during write');
          if (!urgent) _lastWrite = DateTime.now();
        } catch (_) {
          onError();
          return SendResult(SendOutcome.socketError,
              reason:
                  'Socket write failed; delivery of the last chunk is uncertain',
              unsentText: messageParts?.skip(i).join());
        } finally {
          written.complete();
        }
      }
      return const SendResult(SendOutcome.sent);
    } finally {
      complete.complete();
    }
  }
}
