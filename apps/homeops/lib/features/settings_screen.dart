import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../src/api_client.dart';
import '../src/models.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../src/theme.dart';
import '../src/update_check.dart';
import 'update_banner.dart';
import '../src/widgets.dart';

class SettingsScreen extends StatefulWidget {
  final ApiClient api;
  final VoidCallback onLogout;
  final void Function(String newBaseUrl) onBaseUrlChanged;

  const SettingsScreen({
    super.key,
    required this.api,
    required this.onLogout,
    required this.onBaseUrlChanged,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late Future<(Household, List<Member>)> _future;
  final _urlCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _urlCtrl.text = widget.api.baseUrl;
    _load();
  }

  void _load() {
    _future = () async {
      final h = await widget.api.getHousehold();
      List<Member> members = const [];
      try {
        members = await widget.api.getMembers();
      } catch (_) {
        members = const [];
      }
      return (h, members);
    }();
  }

  bool get _isAdmin => widget.api.userRole == 'admin';

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Settings',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
        const SizedBox(height: 2),
        const Text('Household, members and notifications.',
            style: TextStyle(color: kText3, fontSize: 13)),
        const SectionLabel('Server'),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('HomeOps server URL',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                const Text(
                  'Your home server over LAN/VPN, e.g. http://homeops.tailnet.ts.net:8080 or http://192.168.1.50:8080',
                  style: TextStyle(color: kText3, fontSize: 13),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _urlCtrl,
                  decoration: const InputDecoration(
                    labelText: 'HomeOps server URL',
                    hintText: 'http://192.168.1.50:8080',
                    prefixIcon: Icon(Icons.link),
                  ),
                  keyboardType: TextInputType.url,
                ),
                const SizedBox(height: 6),
                Text('Changing the server signs you out and reconnects to the new address.',
                    style: TextStyle(
                        fontSize: 13,
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: SizedBox(
                    width: 220,
                    child: FilledButton(
                      onPressed: () {
                        final url =
                            _urlCtrl.text.trim().replaceAll(RegExp(r'/$'), '');
                        if (url.isEmpty || !url.startsWith('http')) {
                          _snack('Enter a valid http(s) URL');
                          return;
                        }
                        widget.onBaseUrlChanged(url);
                        _snack('Server URL saved. Reconnecting…');
                      },
                      child: const Text('Save server URL'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SectionLabel('Household'),
        FutureBuilder<(Household, List<Member>)>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Card(child: SizedBox(height: 90, child: Center(child: CircularProgressIndicator())));
            }
            if (snap.hasError || snap.data == null) {
              return Card(
                child: ListTile(
                  title: const Text('Couldn’t load household'),
                  trailing: TextButton(
                      onPressed: () => setState(_load), child: const Text('Retry')),
                ),
              );
            }
            final (household, members) = snap.data!;
            return Card(
              child: Column(
                children: [
                  ListTile(
                    title: Text(household.name),
                    subtitle: Text(
                        '${household.timezone} · ${household.defaultCurrency} · signed in as ${widget.api.userEmail ?? ''} (${widget.api.userRole ?? 'member'})'),
                  ),
                  const Divider(height: 1),
                  for (final m in members)
                    ListTile(
                      title: Text(m.displayName),
                      subtitle: Text('${m.email} · ${m.role}'
                          '${m.telegramLinked ? ' · Telegram linked' : ''}'
                          '${m.isActive ? '' : ' · inactive'}'),
                      trailing: _isAdmin && m.email != widget.api.userEmail
                          ? PopupMenuButton<String>(
                              onSelected: (v) => _memberAction(m, v),
                              itemBuilder: (_) => [
                                PopupMenuItem(
                                    value: m.role == 'admin' ? 'member' : 'admin',
                                    child: Text(m.role == 'admin'
                                        ? 'Make member'
                                        : 'Make admin')),
                                PopupMenuItem(
                                    value: m.isActive ? 'deactivate' : 'activate',
                                    child: Text(m.isActive ? 'Deactivate' : 'Activate')),
                              ],
                            )
                          : null,
                    ),
                  if (_isAdmin)
                    ListTile(
                      leading: const Icon(Icons.person_add_outlined),
                      title: const Text('Invite member'),
                      onTap: _inviteDialog,
                    ),
                ],
              ),
            );
          },
        ),
        const SectionLabel('Notifications'),
        Card(
          child: Column(
            children: [
              const ListTile(
                title: Text('On this device'),
                subtitle: Text('Local notifications for bills, expiries and reminders (scheduled from synced data).'),
                trailing: StatusPill(label: 'On', color: kSuccess),
              ),
              const Divider(height: 1),
              ListTile(
                title: const Text('Telegram'),
                subtitle: const Text(
                    'Link this account to get reminders in Telegram even when the app is closed.'),
                trailing: TextButton(
                  onPressed: _telegramLinkDialog,
                  child: const Text('Link'),
                ),
              ),
            ],
          ),
        ),
        const SectionLabel('App updates'),
        Card(
          child: ListTile(
            title: const Text('Check for updates'),
            subtitle: const Text(
                'Looks up the latest HomeOps release on GitHub. The app also checks automatically on startup.'),
            trailing: TextButton(
              onPressed: _checkUpdatesManual,
              child: const Text('Check now'),
            ),
          ),
        ),
        const SectionLabel('Session'),
        Card(
          child: ListTile(
            leading: const Icon(Icons.logout, color: kDanger),
            title: const Text('Log out', style: TextStyle(color: kDanger)),
            onTap: () async {
              await widget.api.logout();
              widget.onLogout();
            },
          ),
        ),
        const SizedBox(height: 12),
        const Text(
          'Server management (containers, start/stop/restart) is in the Server tab.',
          style: TextStyle(color: kText3, fontSize: 13),
        ),
      ],
    );
  }

  Future<void> _checkUpdatesManual() async {
    String current = '';
    UpdateInfo? info;
    try {
      current = (await PackageInfo.fromPlatform()).version;
      info = await UpdateChecker().checkLatest(current);
    } catch (_) {
      info = null;
    }
    if (!mounted) return;
    if (info == null) {
      _snack(current.isEmpty
          ? 'Could not check for updates (offline?)'
          : 'You’re up to date ($current)');
      return;
    }
    await showUpdateFlow(context, info);
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _memberAction(Member m, String action) async {
    try {
      if (action == 'admin' || action == 'member') {
        await widget.api.patchMember(m.id, {'role': action});
      } else {
        await widget.api.patchMember(m.id, {'is_active': action == 'activate'});
      }
      setState(_load);
    } catch (e) {
      _snack('Could not update member: $e');
    }
  }

  Future<void> _inviteDialog() async {
    final emailCtrl = TextEditingController();
    String role = 'member';
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: const Text('Invite member'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: emailCtrl,
                decoration: const InputDecoration(labelText: 'Email'),
                keyboardType: TextInputType.emailAddress,
                autofocus: true,
              ),
              DropdownButtonFormField<String>(
                initialValue: role,
                decoration: const InputDecoration(labelText: 'Role'),
                items: const [
                  DropdownMenuItem(value: 'member', child: Text('Member')),
                  DropdownMenuItem(value: 'admin', child: Text('Admin')),
                ],
                onChanged: (v) => setLocal(() => role = v ?? 'member'),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Create invite')),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final res = await widget.api.createInvite(emailCtrl.text.trim(), role);
      final code = res['code']?.toString() ?? '';
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Invite code created'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Share this code with the new member. It expires in 48 hours.'),
              const SizedBox(height: 12),
              SelectableText(code, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: code));
                Navigator.pop(context);
              },
              child: const Text('Copy & close'),
            ),
          ],
        ),
      );
      setState(_load);
    } catch (e) {
      _snack('Could not create invite: $e');
    }
  }

  Future<void> _telegramLinkDialog() async {
    try {
      final res = await widget.api.telegramLinkCode();
      final code = res['code']?.toString() ?? '';
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Link Telegram'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Send this code to your HomeOps Telegram bot within 10 minutes:'),
              const SizedBox(height: 12),
              SelectableText('/link $code',
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 18)),
              const SizedBox(height: 8),
              const Text('Then the linked account receives bill, expiry and low-stock alerts in Telegram.',
                  style: TextStyle(color: kText3, fontSize: 13)),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: '/link $code'));
                Navigator.pop(context);
              },
              child: const Text('Copy code'),
            ),
            FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
          ],
        ),
      );
      setState(_load);
    } catch (e) {
      _snack('Could not create link code: $e');
    }
  }
}
