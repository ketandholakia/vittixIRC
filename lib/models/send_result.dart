enum SendOutcome {
  sent,
  notConnected,
  notRegistered,
  socketError,
  invalidMessage,
  storageError,
}

/// `sent` means flushed to the local socket, not delivered or read remotely.
class SendResult {
  final SendOutcome outcome;
  final String? reason;
  final String? unsentText;
  const SendResult(this.outcome, {this.reason, this.unsentText});
  bool get isSent => outcome == SendOutcome.sent;
}
