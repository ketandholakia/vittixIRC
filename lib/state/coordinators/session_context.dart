import '../../core/irc_socket_service.dart';
import '../../models/app_settings.dart';
import '../../models/chat_message.dart';
import '../../models/server_config.dart';
import '../../services/sqlite_message_storage_service.dart';
import '../irc_session_state.dart';

/// Narrow state/persistence port shared by independently testable domains.
class SessionContext {
  final IrcSessionState Function() read;
  final void Function(IrcSessionState) write;
  final void Function() notify;
  final bool Function() disposed;
  final AppSettings Function() settings;
  final IrcSocketService irc;
  final SqliteMessageStorageService storage;
  SessionContext(
      {required this.read,
      required this.write,
      required this.notify,
      required this.disposed,
      required this.settings,
      required this.irc,
      required this.storage});
}

abstract class SessionDomain {
  final SessionContext context;
  SessionDomain(this.context);
  IrcSessionState get state => context.read();
  set state(IrcSessionState value) {
    if (!context.disposed()) context.write(value);
  }

  ServerConfig get server => state.server;
  IrcSocketService get irc => context.irc;
  String get currentNick => irc.currentNick ?? server.nickname;
  SqliteMessageStorageService get storage => context.storage;
  bool get disposed => context.disposed();
  void notifyListeners() {
    if (!disposed) context.notify();
  }

  List<ChatMessage> messagesFor(String target) =>
      state.messagesByTarget[target.trim().toLowerCase()] ?? const [];
}
