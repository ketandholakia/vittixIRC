enum MessageDelivery { sending, sent, failed, confirmed }

enum ChatMessageType {
  normal,
  action,
  system,
}

class ChatMessage {
  final String sender;
  final String target;
  final String text;
  final DateTime time;
  final bool isMe;
  final bool isSystem;
  final ChatMessageType type;
  final int? id;
  final String? serverMsgId;
  final String? account;
  final String? replyTo;
  final bool isHighlight;
  final String? localId;
  final MessageDelivery delivery;
  final String? failureReason;

  const ChatMessage({
    required this.sender,
    required this.target,
    required this.text,
    required this.time,
    this.isMe = false,
    this.isSystem = false,
    this.type = ChatMessageType.normal,
    this.id,
    this.serverMsgId,
    this.account,
    this.replyTo,
    this.isHighlight = false,
    this.localId,
    this.delivery = MessageDelivery.sent,
    this.failureReason,
  });

  Map<String, dynamic> toJson() {
    return {
      'sender': sender,
      'target': target,
      'text': text,
      'time': time.toIso8601String(),
      'isMe': isMe,
      'isSystem': isSystem,
      'type': type.name,
      'id': id,
      'serverMsgId': serverMsgId,
      'account': account,
      'replyTo': replyTo,
      'isHighlight': isHighlight,
      'localId': localId,
      'delivery': delivery.name,
      'failureReason': failureReason,
    };
  }

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    return ChatMessage(
      sender: json['sender'] as String,
      target: json['target'] as String,
      text: json['text'] as String,
      time: DateTime.parse(json['time'] as String),
      isMe: json['isMe'] as bool? ?? false,
      isSystem: json['isSystem'] as bool? ?? false,
      id: json['id'] as int?,
      serverMsgId: json['serverMsgId'] as String?,
      account: json['account'] as String?,
      replyTo: json['replyTo'] as String?,
      isHighlight: json['isHighlight'] as bool? ?? false,
      localId: json['localId'] as String?,
      delivery: MessageDelivery.values.firstWhere(
          (d) => d.name == json['delivery'],
          orElse: () => MessageDelivery.sent),
      failureReason: json['failureReason'] as String?,
      type: ChatMessageType.values.firstWhere(
        (t) => t.name == json['type'],
        orElse: () => ChatMessageType.normal,
      ),
    );
  }

  ChatMessage withDelivery(MessageDelivery value,
          {String? reason,
          String? text,
          int? id,
          String? serverMsgId,
          String? account,
          String? replyTo,
          bool? isHighlight}) =>
      ChatMessage(
        sender: sender,
        target: target,
        text: text ?? this.text,
        time: time,
        isMe: isMe,
        isSystem: isSystem,
        type: type,
        id: id ?? this.id,
        serverMsgId: serverMsgId ?? this.serverMsgId,
        account: account ?? this.account,
        replyTo: replyTo ?? this.replyTo,
        isHighlight: isHighlight ?? this.isHighlight,
        localId: localId,
        delivery: value,
        failureReason: reason,
      );
}
