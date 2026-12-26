import 'dart:async';

/// Orders asynchronous events and invalidates queued work at connection boundaries.
class SessionLineDispatcher {
  final Future<void> Function(String) handle;
  Future<void> _tail = Future.value();
  int _epoch = 0;
  bool _disposed = false;
  SessionLineDispatcher(this.handle);
  Future<void> enqueue(String line) {
    final epoch = _epoch;
    final next = _tail.then((_) async {
      if (!_disposed && epoch == _epoch) await handle(line);
    });
    _tail = next.catchError((Object error, StackTrace stack) {});
    return next;
  }

  void reset() {
    _epoch++;
  }

  void dispose() {
    _disposed = true;
    reset();
  }

  Future<void> get drained => _tail;
}
