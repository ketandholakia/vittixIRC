import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../models/whois_info.dart';
import '../../../utils/nick_color_helper.dart';
import '../../../widgets/app_badge.dart';

class ConversationMembers extends StatefulWidget {
  final String? target;
  final List<String> users, friends;
  final Map<String, bool> online;
  final WhoisInfo? whois;
  final Future<void> Function(String, {bool isPrivate}) openTarget;
  final Future<void> Function(String) onAddFriend, onClear;
  final ValueChanged<String> onWhois, onUserActions;
  const ConversationMembers(
      {super.key,
      required this.target,
      required this.users,
      required this.friends,
      required this.online,
      required this.whois,
      required this.openTarget,
      required this.onAddFriend,
      required this.onClear,
      required this.onWhois,
      required this.onUserActions});
  @override
  State<ConversationMembers> createState() => _ConversationMembersState();
}

class _ConversationMembersState extends State<ConversationMembers> {
  @override
  Widget build(BuildContext context) => _buildUsersDrawer();
  Widget _buildUsersDrawer() {
    final target = widget.target;
    if (target != null && !target.startsWith('#')) {
      return _buildPrivateUserDrawer(target);
    }

    final users = target == null ? const <String>[] : widget.users;

    String query = '';
    bool opsOnly = false;
    bool sortByRole = false;

    return SafeArea(
      child: SizedBox(
        width: 344,
        child: StatefulBuilder(
          builder: (context, setState) {
            List<String> filteredUsers() {
              final result = users.where((user) {
                final clean = _cleanNick(user).toLowerCase();
                if (opsOnly && !_isOperator(user)) return false;
                if (query.isNotEmpty && !clean.contains(query)) return false;
                return true;
              }).toList();

              result.sort((a, b) {
                if (sortByRole) {
                  final roleA = _roleWeight(a);
                  final roleB = _roleWeight(b);
                  if (roleA != roleB) return roleA.compareTo(roleB);
                }
                return _cleanNick(a)
                    .toLowerCase()
                    .compareTo(_cleanNick(b).toLowerCase());
              });
              return result;
            }

            final filtered = filteredUsers();

            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 10, 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Users (${users.length})',
                              style: Theme.of(context)
                                  .textTheme
                                  .titleLarge
                                  ?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 18,
                                  ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              target ?? 'No channel selected',
                              style: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints(minWidth: 32, minHeight: 32),
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
                  child: TextField(
                    decoration: InputDecoration(
                      hintText: 'Search users',
                      prefixIcon: const Icon(Icons.search),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                      isDense: true,
                      prefixIconConstraints:
                          const BoxConstraints(minWidth: 36, minHeight: 36),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    onChanged: (value) {
                      query = value.trim().toLowerCase();
                      setState(() {});
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.start,
                    children: [
                      FilterChip(
                        label: const Text('Ops only'),
                        selected: opsOnly,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                        labelPadding: const EdgeInsets.symmetric(horizontal: 6),
                        onSelected: (value) {
                          opsOnly = value;
                          setState(() {});
                        },
                      ),
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment<bool>(
                            value: false,
                            label: Text('Name'),
                          ),
                          ButtonSegment<bool>(
                            value: true,
                            label: Text('Role'),
                          ),
                        ],
                        selected: {sortByRole},
                        onSelectionChanged: (selection) {
                          sortByRole = selection.first;
                          setState(() {});
                        },
                        showSelectedIcon: false,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: filtered.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              target == null
                                  ? 'Open a channel to see users.'
                                  : 'No users match your filters.',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) =>
                              const Divider(height: 10),
                          itemBuilder: (_, index) {
                            final user = filtered[index];
                            final clean = _cleanNick(user);
                            final role = _userRole(user);
                            final isFriend = widget.friends.any(
                              (nick) =>
                                  nick.toLowerCase() == clean.toLowerCase(),
                            );
                            final isOnline = (widget
                                    .online[_cleanNick(user).toLowerCase()] ??
                                false);
                            final accent = NickColorHelper.forNick(
                              context,
                              clean,
                            );

                            return InkWell(
                              borderRadius: BorderRadius.circular(16),
                              onTap: () async {
                                if (clean.isEmpty) return;
                                Navigator.pop(context);
                                await widget.openTarget(
                                  clean,
                                  isPrivate: true,
                                );
                              },
                              onLongPress: () => widget.onUserActions(clean),
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 0),
                                child: Row(
                                  children: [
                                    CircleAvatar(
                                      radius: 14,
                                      backgroundColor: accent.withValues(
                                        alpha: 0.16,
                                      ),
                                      child: Text(
                                        clean.isEmpty
                                            ? '?'
                                            : clean[0].toUpperCase(),
                                        style: TextStyle(
                                          color: accent,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        clean,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: role.color,
                                          fontWeight: FontWeight.w700,
                                          fontSize: 14.5,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    AppBadge(
                                      label: isFriend
                                          ? (isOnline ? 'online' : 'offline')
                                          : role.label,
                                      backgroundColor: isFriend
                                          ? (isOnline
                                              ? Colors.green
                                              : Colors.grey)
                                          : role.color,
                                      fontSize: 10.5,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1,
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    IconButton(
                                      tooltip: 'User info',
                                      visualDensity: VisualDensity.compact,
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(
                                        minWidth: 32,
                                        minHeight: 32,
                                      ),
                                      icon: const Icon(Icons.info_outline),
                                      onPressed: () => widget.onWhois(clean),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildPrivateUserDrawer(String nick) {
    final info = widget.whois;
    final accent = NickColorHelper.forNick(context, nick);

    return SafeArea(
      child: Column(
        children: [
          ListTile(
            title: Text('User', style: Theme.of(context).textTheme.titleMedium),
            subtitle: Text(nick),
            trailing: IconButton(
              tooltip: 'Close',
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.pop(context),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: 24,
                      backgroundColor: accent.withValues(alpha: 0.16),
                      child: Text(
                        nick.isEmpty ? '?' : nick[0].toUpperCase(),
                        style: TextStyle(
                          color: accent,
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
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
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          Text(
                            info?.account?.isNotEmpty == true
                                ? 'Account: ${info!.account}'
                                : 'Private conversation',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.info_outline),
                  title: const Text('View WHOIS'),
                  subtitle: const Text('Open user details'),
                  onTap: () => widget.onWhois(nick),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.refresh),
                  title: const Text('Refresh WHOIS'),
                  subtitle: const Text('Request latest user info'),
                  onTap: () => widget.onWhois(nick),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.copy),
                  title: const Text('Copy nick'),
                  subtitle: Text(nick),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: nick));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Copied $nick')),
                    );
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.alternate_email),
                  title: const Text('Copy mention'),
                  subtitle: Text('$nick:'),
                  onTap: () {
                    final mention = '$nick: ';
                    Clipboard.setData(ClipboardData(text: mention));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Mention copied: $mention')),
                    );
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.person_add_alt_1),
                  title: const Text('Add to friends'),
                  subtitle: const Text('Track online status'),
                  onTap: () async {
                    await widget.onAddFriend(nick);
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Added $nick to friends')),
                    );
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.delete_sweep_outlined,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  title: const Text('Clear chat history'),
                  subtitle: const Text('Delete local messages for this chat'),
                  onTap: () => widget.onClear(nick),
                ),
                const Divider(height: 24),
                _privateUserInfoRow('Host', info?.userHost ?? 'Unknown'),
                _privateUserInfoRow('Real name', info?.realName ?? 'Unknown'),
                _privateUserInfoRow('Server', info?.server ?? 'Unknown'),
                _privateUserInfoRow('Idle', info?.idle ?? 'Unknown'),
                _privateUserInfoRow(
                  'Shared rooms',
                  info?.channels.isNotEmpty == true
                      ? info!.channels.join(', ')
                      : 'Unknown',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _privateUserInfoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
          Expanded(
            child: Text(value, style: Theme.of(context).textTheme.bodySmall),
          ),
        ],
      ),
    );
  }

  String _cleanNick(String nick) {
    return nick.replaceAll('@', '').replaceAll('+', '').trim();
  }

  bool _isOperator(String nick) => nick.startsWith('@');

  ({String label, Color color}) _userRole(String nick) {
    if (nick.startsWith('@')) {
      return (label: 'Op', color: Colors.redAccent);
    }
    if (nick.startsWith('+')) {
      return (label: 'Voice', color: Colors.green);
    }
    return (label: 'Member', color: Theme.of(context).colorScheme.primary);
  }

  int _roleWeight(String nick) {
    if (nick.startsWith('@')) return 0;
    if (nick.startsWith('+')) return 1;
    return 2;
  }
}
