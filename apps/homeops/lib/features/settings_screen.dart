import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter/services.dart';

import '../src/api_client.dart';
import '../src/models.dart';

import 'package:package_info_plus/package_info_plus.dart';

import '../src/theme.dart';
import '../src/update_check.dart';
import 'devices_section.dart';
import 'web_app_section.dart';
import 'update_banner.dart';
import '../src/widgets.dart';

class SettingsScreen extends StatefulWidget {
  final ApiClient api;
  final VoidCallback onLogout;
  final void Function(String newBaseUrl) onBaseUrlChanged;
  final String? awayUrl;
  final void Function(String url)? onAwayUrlChanged;

  const SettingsScreen({
    super.key,
    required this.api,
    required this.onLogout,
    required this.onBaseUrlChanged,
    this.awayUrl,
    this.onAwayUrlChanged,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late Future<(Household, List<Member>)> _future;
  final _urlCtrl = TextEditingController();
  late final _awayCtrl = TextEditingController(text: widget.awayUrl ?? '');

  @override
  void initState() {
    super.initState();
    _urlCtrl.text = widget.api.baseUrl;
    _load();
    _suggestAway();
  }

  /// True when the away field was filled in from the server rather than typed.
  bool _awaySuggested = false;

  /// The server knows its own private-network (Tailscale) name, so offer it as
  /// the away address instead of an empty box. Nothing is saved until the user
  /// taps Save, and a saved or typed address is never replaced.
  Future<void> _suggestAway() async {
    if (widget.onAwayUrlChanged == null || _awayCtrl.text.trim().isNotEmpty) return;
    try {
      final host = (await widget.api.getConnectionInfo()).tailnetHost.trim();
      if (!mounted || host.isEmpty || host.contains('<') || _awayCtrl.text.trim().isNotEmpty) {
        return;
      }
      setState(() {
        _awayCtrl.text = 'https://$host';
        _awaySuggested = true;
      });
    } catch (_) {
      // Offline, or an older server: leave the field empty.
    }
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

  /// Linux and browsers cannot schedule notifications for later.
  static bool get _schedulesNotifications =>
      !kIsWeb && defaultTargetPlatform != TargetPlatform.linux;

  bool get _isAdmin => widget.api.userRole == 'admin';

  void _saveUrl() {
    final url = _urlCtrl.text.trim().replaceAll(RegExp(r'/$'), '');
    if (url.isEmpty || !url.startsWith('http')) {
      _snack('Enter a valid http(s) URL');
      return;
    }
    widget.onBaseUrlChanged(url);
    _snack('Server URL saved. Reconnecting…');
  }

  void _saveAway() {
    final url = _awayCtrl.text.trim().replaceAll(RegExp(r'/+$'), '');
    if (url.isNotEmpty && !url.startsWith('http')) {
      _snack('Enter a valid http(s) URL');
      return;
    }
    widget.onAwayUrlChanged?.call(url);
    _snack(url.isEmpty ? 'Away address cleared' : 'Away address saved');
  }

  static String _role(String? role) => role == 'admin' ? 'Admin' : 'Member';

  @override
  Widget build(BuildContext context) {
    return PageList(
      maxWidth: kFormWidth,
      children: [
        const PageHeader(
          title: 'Settings',
          subtitle: 'Household, members and notifications.',
        ),
        const SectionLabel('Household'),
        FutureBuilder<(Household, List<Member>)>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Card(
                child: SizedBox(
                  height: 90,
                  child: Center(child: CircularProgressIndicator()),
                ),
              );
            }
            if (snap.hasError || snap.data == null) {
              return Card(
                child: ListTile(
                  title: const Text('Couldn’t load household'),
                  trailing: TextButton(
                    onPressed: () => setState(_load),
                    child: const Text('Retry'),
                  ),
                ),
              );
            }
            final (household, members) = snap.data!;
            return GroupCard(
              children: [
                ListTile(
                  leading: const IconBadge(Icons.home_work_outlined),
                  title: Text(household.name),
                  subtitle: Text(
                    '${household.timezone} · ${household.defaultCurrency}',
                  ),
                ),
                for (final m in members)
                  ListTile(
                    leading: CircleAvatar(
                      radius: 20,
                      backgroundColor: Theme.of(context)
                          .colorScheme
                          .primaryContainer,
                      foregroundColor: Theme.of(context)
                          .colorScheme
                          .onPrimaryContainer,
                      child: Text(
                        m.displayName.isEmpty
                            ? '?'
                            : m.displayName[0].toUpperCase(),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    title: Text(
                      m.email == widget.api.userEmail
                          ? '${m.displayName} (you)'
                          : m.displayName,
                    ),
                    subtitle: Text(
                      '${m.email} · ${_role(m.role)}'
                      '${m.telegramLinked ? ' · Telegram linked' : ''}'
                      '${m.isActive ? '' : ' · inactive'}',
                    ),
                    trailing: _isAdmin && m.email != widget.api.userEmail
                        ? PopupMenuButton<String>(
                            tooltip: 'Manage ${m.displayName}',
                            onSelected: (v) => _memberAction(m, v),
                            itemBuilder: (_) => [
                              PopupMenuItem(
                                value: m.role == 'admin' ? 'member' : 'admin',
                                child: Text(
                                  m.role == 'admin'
                                      ? 'Make member'
                                      : 'Make admin',
                                ),
                              ),
                              PopupMenuItem(
                                value: m.isActive ? 'deactivate' : 'activate',
                                child: Text(
                                  m.isActive ? 'Deactivate' : 'Activate',
                                ),
                              ),
                            ],
                          )
                        : null,
                  ),
                if (_isAdmin)
                  ListTile(
                    leading: const IconBadge(Icons.person_add_outlined),
                    title: const Text('Invite member'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _inviteDialog,
                  ),
              ],
            );
          },
        ),
        const SectionLabel('Notifications'),
        GroupCard(
          children: [
            ListTile(
              leading: const IconBadge(Icons.notifications_outlined),
              title: const Text('On this device'),
              subtitle: Text(
                _schedulesNotifications ? 'Bills, expiries and reminders.' : 'Not available on this platform. Use Telegram or the Reminders page.',
              ),
              trailing: StatusPill(
                label: _schedulesNotifications ? 'On' : 'Off',
                color: _schedulesNotifications
                    ? context.colors.success
                    : context.colors.muted,
              ),
            ),
            ListTile(
              leading: const IconBadge(Icons.send_outlined),
              title: const Text('Telegram'),
              subtitle: const Text(
                'Get reminders even when the app is closed.',
              ),
              trailing: TextButton(
                onPressed: _telegramLinkDialog,
                child: const Text('Link'),
              ),
            ),
          ],
        ),
        DevicesSection(api: widget.api),
        WebAppSection(api: widget.api),
        if (!kIsWeb) ...[
          const SectionLabel('Server connection'),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _urlCtrl,
                    decoration: const InputDecoration(
                      labelText: 'HomeOps server URL',
                      hintText: 'http://192.168.1.50:8080',
                      prefixIcon: Icon(Icons.link),
                    ),
                    keyboardType: TextInputType.url,
                    onSubmitted: (_) => _saveUrl(),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Your LAN or VPN address. Changing it signs you out and reconnects.',
                    style: context.caption,
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton(
                      onPressed: _saveUrl,
                      child: const Text('Save server URL'),
                    ),
                  ),
                  if (widget.onAwayUrlChanged != null) ...[
                    const SizedBox(height: 20),
                    TextField(
                      key: const ValueKey('away-url'),
                      controller: _awayCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Away-from-home address (optional)',
                        hintText: 'https://homelab-01.your-tailnet.ts.net',
                        prefixIcon: Icon(Icons.public),
                      ),
                      keyboardType: TextInputType.url,
                      onChanged: (_) {
                        if (_awaySuggested) setState(() => _awaySuggested = false);
                      },
                      onSubmitted: (_) => _saveAway(),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _awaySuggested
                          ? 'Filled in from your server’s Tailscale name. Tap Save to keep it. Works with the Tailscale app turned on.'
                          : 'Used when your home address does not answer. Leave empty to let the server tell the app. Works with the Tailscale app turned on.',
                      style: context.caption,
                    ),
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerRight,
                      child: OutlinedButton(
                        key: const ValueKey('save-away'),
                        onPressed: _saveAway,
                        child: const Text('Save away address'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
        const SectionLabel('App and session'),
        GroupCard(
          children: [
            if (!kIsWeb)
              ListTile(
                leading: const IconBadge(Icons.system_update_outlined),
                title: const Text('Check for updates'),
                subtitle: const Text('Also checked automatically on startup.'),
                trailing: TextButton(
                  onPressed: _checkUpdatesManual,
                  child: const Text('Check now'),
                ),
              ),
            ListTile(
              leading: IconBadge(Icons.logout, color: context.colors.danger),
              title: Text(
                'Log out',
                style: TextStyle(color: context.colors.danger),
              ),
              onTap: () async {
                await widget.api.logout();
                widget.onLogout();
              },
            ),
          ],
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
      _snack(
        current.isEmpty
            ? 'Could not check for updates (offline?)'
            : 'You’re up to date ($current)',
      );
      return;
    }
    await showUpdateFlow(context, info);
  }

  void _snack(String msg) {
    if (!mounted) return;
    showSnack(context, msg);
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
      _snack('Could not update the member. ${friendlyError(e)}');
    }
  }

  /// Submits in place: errors stay in the dialog with the input intact.
  Future<void> _inviteDialog() async {
    final emailCtrl = TextEditingController();
    String role = 'member';
    bool busy = false;
    String? error;
    final res = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => StatefulBuilder(
        builder: (context, setLocal) {
          Future<void> submit() async {
            final email = emailCtrl.text.trim();
            if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
              setLocal(() => error = 'Enter a valid email address');
              return;
            }
            setLocal(() {
              busy = true;
              error = null;
            });
            try {
              final created = await widget.api.createInvite(email, role);
              if (context.mounted) Navigator.pop(context, created);
            } catch (e) {
              setLocal(() {
                busy = false;
                error = friendlyError(e);
              });
            }
          }

          return AlertDialog(
            title: const Text('Invite member'),
            content: DialogBody(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(top: 6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: emailCtrl,
                      decoration: const InputDecoration(labelText: 'Email'),
                      keyboardType: TextInputType.emailAddress,
                      autofocus: true,
                      onSubmitted: (_) => submit(),
                    ),
                    const SizedBox(height: 14),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      initialValue: role,
                      decoration: const InputDecoration(labelText: 'Role'),
                      items: const [
                        DropdownMenuItem(
                          value: 'member',
                          child: Text('Member'),
                        ),
                        DropdownMenuItem(value: 'admin', child: Text('Admin')),
                      ],
                      onChanged: (v) => setLocal(() => role = v ?? 'member'),
                    ),
                    if (error != null) ...[
                      const SizedBox(height: 12),
                      InlineError(error!),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: busy ? null : () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: busy ? null : submit,
                child: busy
                    ? const BusyIndicator()
                    : const Text('Create invite'),
              ),
            ],
          );
        },
      ),
    );
    if (res == null || !mounted) return;
    try {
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
              const Text(
                'Share this code with the new member. It expires in 48 hours.',
              ),
              const SizedBox(height: 12),
              SelectableText(
                code,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 16,
                ),
              ),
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
      _snack('Could not show the invite. ${friendlyError(e)}');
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
              const Text(
                'Send this code to your HomeOps Telegram bot within 10 minutes:',
              ),
              const SizedBox(height: 12),
              SelectableText(
                '/link $code',
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 18,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Then the linked account receives bill, expiry and low-stock alerts in Telegram.',
                style: TextStyle(fontSize: 13),
              ),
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
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Done'),
            ),
          ],
        ),
      );
      setState(_load);
    } catch (e) {
      _snack('Could not create a link code. ${friendlyError(e)}');
    }
  }
}
