import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../server/whois_screen.dart';
import '../../../state/irc_session_controller.dart';
import '../../../utils/nick_color_helper.dart';
import '../../../widgets/app_badge.dart';

/// Buffer-specific member/contact details; the parent chooses its state slice.
class ChatBufferDetails extends StatefulWidget {
  final IrcSessionController controller;
  final String target;
  final ValueChanged<String> onUserActions;
  final Future<void> Function(String) onClear;
  const ChatBufferDetails(
      {super.key,
      required this.controller,
      required this.target,
      required this.onUserActions,
      required this.onClear});
  @override
  State<ChatBufferDetails> createState() => _ChatBufferDetailsState();
}

class _ChatBufferDetailsState extends State<ChatBufferDetails> {
  final _userSearchCtrl = TextEditingController();
  String _userSortMode = 'name';
  bool _showOpsOnly = false;
  String get _displayTarget => widget.target;
  bool get _isPrivateMessage => !widget.target.startsWith('#');
  @override
  void dispose() {
    _userSearchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _buildUsersDrawer();
  Widget _buildUsersDrawer() {
    if (_isPrivateMessage) {
      final nick = _displayTarget;
      final info = widget.controller.whoisFor(nick);
      final history = widget.controller
          .messagesFor(nick)
          .where((msg) => !msg.isSystem)
          .toList();
      final recentHistory =
          history.length <= 5 ? history : history.sublist(history.length - 5);

      return SafeArea(
        child: SizedBox(
          width: 320,
          child: Column(
            children: [
              ListTile(
                title: Text(
                  'Contact',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                subtitle: Text(nick),
                trailing: IconButton(
                  tooltip: 'Close',
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(context),
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: NickColorHelper.forNick(context, nick)
                                .withValues(alpha: 0.16),
                            shape: BoxShape.circle,
                          ),
                          child: Text(
                            nick.isEmpty ? '?' : nick[0].toUpperCase(),
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: NickColorHelper.forNick(context, nick),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                nick,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              Text(
                                info?.account != null &&
                                        info!.account!.isNotEmpty
                                    ? 'Account: ${info.account}'
                                    : 'Private conversation',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _statusChip(
                          label:
                              info?.account != null && info!.account!.isNotEmpty
                                  ? 'Identified'
                                  : 'Unidentified',
                          active: info?.account != null &&
                              info!.account!.isNotEmpty,
                        ),
                        _statusChip(
                          label: info?.idle != null ? 'Idle' : 'Active',
                          active: info?.idle != null,
                        ),
                        _statusChip(
                          label: info?.channels.isNotEmpty == true
                              ? '${info!.channels.length} shared rooms'
                              : 'No shared rooms',
                          active: info?.channels.isNotEmpty == true,
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Activity',
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            const SizedBox(height: 12),
                            _infoRow(
                              'Last seen',
                              _formatLastSeen(info?.updatedAt),
                            ),
                            _infoRow(
                              'WHOIS updated',
                              info != null
                                  ? _formatFullDateTime(info.updatedAt)
                                  : 'Unknown',
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Recent messages',
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            const SizedBox(height: 12),
                            if (recentHistory.isEmpty)
                              Text(
                                'No recent private messages yet.',
                                style: Theme.of(context).textTheme.bodySmall,
                              )
                            else
                              for (final msg in recentHistory)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              msg.isMe ? 'You' : msg.sender,
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .bodySmall
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.w700,
                                                    color: msg.isMe
                                                        ? Theme.of(context)
                                                            .colorScheme
                                                            .primary
                                                        : NickColorHelper
                                                            .forNick(
                                                            context,
                                                            msg.sender,
                                                          ),
                                                  ),
                                            ),
                                          ),
                                          Text(
                                            _formatShortDateTime(msg.time),
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodySmall,
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        msg.text,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodyMedium,
                                      ),
                                    ],
                                  ),
                                ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        ActionChip(
                          label: const Text('WHOIS'),
                          onPressed: () {
                            Navigator.pop(context);
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => WhoisScreen(
                                  controller: widget.controller,
                                  nick: nick,
                                ),
                              ),
                            );
                          },
                        ),
                        ActionChip(
                          label: const Text('Refresh'),
                          onPressed: () {
                            widget.controller.requestWhois(nick);
                          },
                        ),
                        ActionChip(
                          label: const Text('Copy Nick'),
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: nick));
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Copied $nick')),
                            );
                          },
                        ),
                        if (info?.account != null && info!.account!.isNotEmpty)
                          ActionChip(
                            label: const Text('Copy Account'),
                            onPressed: () {
                              Clipboard.setData(
                                  ClipboardData(text: info.account!));
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Copied ${info.account}'),
                                ),
                              );
                            },
                          ),
                        ActionChip(
                          label: const Text('Copy Mention'),
                          onPressed: () {
                            final mention = '$nick: ';
                            Clipboard.setData(ClipboardData(text: mention));
                            widget.controller.addSystemMessage(
                              _displayTarget,
                              'Mention copied: $mention',
                            );
                          },
                        ),
                        ActionChip(
                          label: const Text('Copy Hostmask'),
                          onPressed: () {
                            final value = info?.userHost ?? nick;
                            Clipboard.setData(ClipboardData(text: value));
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Copied $value')),
                            );
                          },
                        ),
                        if (info?.channels.isNotEmpty == true)
                          ActionChip(
                            label: const Text('Copy Shared Rooms'),
                            onPressed: () {
                              final value = info!.channels.join(', ');
                              Clipboard.setData(ClipboardData(text: value));
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                    content: Text('Copied shared rooms')),
                              );
                            },
                          ),
                        ActionChip(
                          avatar: Icon(
                            Icons.delete_sweep_outlined,
                            size: 18,
                            color: Theme.of(context).colorScheme.error,
                          ),
                          label: const Text('Clear History'),
                          onPressed: () => widget.onClear(nick),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _infoRow('Nick', info?.nick ?? nick),
                            _infoRow('User/Host', info?.userHost ?? 'Unknown'),
                            _infoRow('Real name', info?.realName ?? 'Unknown'),
                            _infoRow('Account', info?.account ?? 'Unknown'),
                            _infoRow('Server', info?.server ?? 'Unknown'),
                            _infoRow('Idle', info?.idle ?? 'Unknown'),
                            _infoRow(
                              'Channels',
                              info?.channels.isNotEmpty == true
                                  ? info!.channels.join(', ')
                                  : 'Unknown',
                            ),
                          ],
                        ),
                      ),
                    ),
                    if ((info?.rawLines ?? const []).isNotEmpty) ...[
                      const SizedBox(height: 16),
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: const Text('Raw WHOIS lines'),
                        subtitle: const Text('Useful for troubleshooting'),
                        children: [
                          for (final line in info!.rawLines)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: SelectableText(
                                line,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    final allUsers = [...widget.controller.usersFor(_displayTarget)];
    final query = _userSearchCtrl.text.trim().toLowerCase();

    final users = allUsers.where((user) {
      if (_showOpsOnly && !_isPrivileged(user)) return false;
      if (query.isEmpty) return true;

      final nick = _cleanNick(user).toLowerCase();
      final role = _nickDecoration(user).label.toLowerCase();
      final host = widget.controller
              .whoisFor(_cleanNick(user))
              ?.userHost
              ?.toLowerCase() ??
          '';

      return nick.contains(query) ||
          role.contains(query) ||
          host.contains(query);
    }).toList()
      ..sort((a, b) {
        switch (_userSortMode) {
          case 'role':
            final rankA = _roleRank(a);
            final rankB = _roleRank(b);
            if (rankA != rankB) return rankA.compareTo(rankB);
            return _cleanNick(a)
                .toLowerCase()
                .compareTo(_cleanNick(b).toLowerCase());
          case 'nick':
            return _cleanNick(a)
                .toLowerCase()
                .compareTo(_cleanNick(b).toLowerCase());
          default:
            return _cleanNick(a)
                .toLowerCase()
                .compareTo(_cleanNick(b).toLowerCase());
        }
      });

    return SafeArea(
      child: SizedBox(
        width: 320,
        child: Column(
          children: [
            ListTile(
              title: Text(
                'Users (${users.length})',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              subtitle: Text(_displayTarget),
              trailing: IconButton(
                tooltip: 'Close',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
              child: Column(
                children: [
                  TextField(
                    controller: _userSearchCtrl,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: 'Search users',
                      suffixIcon: _userSearchCtrl.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear search',
                              icon: const Icon(Icons.clear),
                              onPressed: () {
                                _userSearchCtrl.clear();
                                setState(() {});
                              },
                            ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilterChip(
                        label: const Text('Ops only'),
                        selected: _showOpsOnly,
                        onSelected: (selected) {
                          setState(() => _showOpsOnly = selected);
                        },
                      ),
                      SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: 'name', label: Text('Name')),
                          ButtonSegment(value: 'role', label: Text('Role')),
                        ],
                        selected: {_userSortMode},
                        onSelectionChanged: (selection) {
                          setState(() => _userSortMode = selection.first);
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: users.isEmpty
                  ? const Center(
                      child: Text('No users match the current filters'),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      itemCount: users.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 1),
                      itemBuilder: (_, index) {
                        final user = users[index];
                        final decoration = _nickDecoration(user);

                        return Material(
                          color: Colors.transparent,
                          child: InkWell(
                            onTap: () {
                              Navigator.pop(context);
                              widget.onUserActions(user);
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 6,
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 22,
                                    height: 22,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: decoration.color
                                          .withValues(alpha: 0.16),
                                      shape: BoxShape.circle,
                                    ),
                                    child: Text(
                                      decoration.badge.isEmpty
                                          ? '•'
                                          : decoration.badge,
                                      style: TextStyle(
                                        fontSize:
                                            decoration.badge.isEmpty ? 14 : 12,
                                        fontWeight: FontWeight.w800,
                                        color: decoration.color,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text.rich(
                                      TextSpan(
                                        children: [
                                          TextSpan(
                                            text: _cleanNick(user),
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ],
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: NickColorHelper.forNick(
                                          context,
                                          _cleanNick(user),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  AppBadge(
                                    label: _nickDecoration(user).label,
                                    backgroundColor:
                                        _nickDecoration(user).color,
                                    textColor:
                                        Theme.of(context).colorScheme.onPrimary,
                                  ),
                                  const SizedBox(width: 8),
                                  Icon(
                                    Icons.info_outline,
                                    size: 18,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusChip({
    required String label,
    required bool active,
  }) {
    final theme = Theme.of(context);
    return Chip(
      label: Text(label),
      visualDensity: VisualDensity.compact,
      backgroundColor: active
          ? theme.colorScheme.primaryContainer
          : theme.colorScheme.surfaceContainerHighest,
      labelStyle: TextStyle(
        color: active
            ? theme.colorScheme.onPrimaryContainer
            : theme.colorScheme.onSurfaceVariant,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  String _formatLastSeen(DateTime? time) {
    if (time == null) return 'Unknown';

    final diff = DateTime.now().difference(time);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inDays < 1) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  String _formatFullDateTime(DateTime time) {
    final date = time.toLocal();
    final hh = date.hour.toString().padLeft(2, '0');
    final mm = date.minute.toString().padLeft(2, '0');
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')} $hh:$mm';
  }

  String _formatShortDateTime(DateTime time) {
    final date = time.toLocal();
    final hh = date.hour.toString().padLeft(2, '0');
    final mm = date.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }

  String _cleanNick(String user) {
    return user
        .replaceAll('@', '')
        .replaceAll('+', '')
        .replaceAll('%', '')
        .replaceAll('&', '')
        .replaceAll('~', '')
        .trim();
  }

  bool _isPrivileged(String user) {
    return user.isNotEmpty && '@+%&~'.contains(user[0]);
  }

  int _roleRank(String user) {
    if (user.isEmpty) return 99;
    switch (user[0]) {
      case '~':
        return 0;
      case '&':
        return 1;
      case '@':
        return 2;
      case '%':
        return 3;
      case '+':
        return 4;
      default:
        return 5;
    }
  }

  ({String badge, String label, Color color}) _nickDecoration(String rawUser) {
    final prefix = rawUser.isNotEmpty ? rawUser[0] : '';
    switch (prefix) {
      case '@':
        return (
          badge: '@',
          label: 'Op',
          color: Theme.of(context).colorScheme.error,
        );
      case '+':
        return (
          badge: '+',
          label: 'Voice',
          color: Theme.of(context).colorScheme.primary,
        );
      case '%':
        return (
          badge: '%',
          label: 'Half-Op',
          color: Theme.of(context).colorScheme.tertiary,
        );
      case '&':
        return (
          badge: '&',
          label: 'Admin',
          color: Theme.of(context).colorScheme.secondary,
        );
      case '~':
        return (
          badge: '~',
          label: 'Owner',
          color: Theme.of(context).colorScheme.primaryContainer,
        );
      default:
        return (
          badge: '',
          label: 'Member',
          color: NickColorHelper.forNick(context, _cleanNick(rawUser)),
        );
    }
  }
}
