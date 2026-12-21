import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models.dart';
import '../src/theme.dart';
import '../src/update_check.dart';
import '../src/widgets.dart';
import 'update_banner.dart';

/// Own-account page: identity, email/password changes, household, app
/// version + updates, logout. Credential changes revoke all sessions
/// server-side, so success hands back to the login screen via
/// [onSessionEnded].
class ProfileScreen extends StatefulWidget {
  final ApiClient api;
  final Future<void> Function() onSessionEnded;
  final VoidCallback onProfileUpdated;
  final UpdateInfo? updateInfo;
  final String? currentVersion;

  const ProfileScreen({
    super.key,
    required this.api,
    required this.onSessionEnded,
    required this.onProfileUpdated,
    this.updateInfo,
    this.currentVersion,
  });

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _nameCtrl = TextEditingController();
  final _newEmailCtrl = TextEditingController();
  final _emailPwCtrl = TextEditingController();
  final _currentPwCtrl = TextEditingController();
  final _newPwCtrl = TextEditingController();
  final _confirmPwCtrl = TextEditingController();
  ProfileData? _profile;
  String? _error;
  bool _busy = false;
  bool _obscureCurrent = true;
  bool _obscureEmailPw = true;
  bool _obscureNew = true;
  bool _updateDismissed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _newEmailCtrl.dispose();
    _emailPwCtrl.dispose();
    _currentPwCtrl.dispose();
    _newPwCtrl.dispose();
    _confirmPwCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final p = await widget.api.getProfile();
      if (!mounted) return;
      setState(() {
        _profile = p;
        _nameCtrl.text = p.displayName;
        _error = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'Could not load profile. ${friendlyError(e)}');
      }
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    showSnack(context, msg);
  }

  Future<void> _saveName() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      _snack('Display name cannot be empty');
      return;
    }
    setState(() => _busy = true);
    try {
      final updated = await widget.api.updateDisplayName(name);
      if (!mounted) return;
      setState(() {
        _profile = updated;
        _busy = false;
      });
      widget.onProfileUpdated();
      _snack('Name updated');
    } catch (e) {
      if (mounted) setState(() => _busy = false);
      _snack('Could not update name. ${_msg(e)}');
    }
  }

  Future<void> _changeEmail() async {
    final email = _newEmailCtrl.text.trim();
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      _snack('Enter a valid email address');
      return;
    }
    if (_emailPwCtrl.text.isEmpty) {
      _snack('Enter your current password');
      return;
    }
    final ok = await confirmDialog(
      context,
      title: 'Change email?',
      message:
          'You will be signed out on all devices and must log in with the new email ($email).',
      actionLabel: 'Change email',
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.api.changeEmail(_emailPwCtrl.text, email);
      await widget.api.logout();
      await widget.onSessionEnded();
    } catch (e) {
      if (mounted) setState(() => _busy = false);
      _snack('Could not change email. ${_msg(e)}');
    }
  }

  Future<void> _changePassword() async {
    final current = _currentPwCtrl.text;
    final next = _newPwCtrl.text;
    if (current.isEmpty) {
      _snack('Enter your current password');
      return;
    }
    if (next.length < 8) {
      _snack('New password must be at least 8 characters');
      return;
    }
    if (next != _confirmPwCtrl.text) {
      _snack('New passwords do not match');
      return;
    }
    final ok = await confirmDialog(
      context,
      title: 'Change password?',
      message: 'You will be signed out on all devices and must log in again with the new password.',
      actionLabel: 'Change password',
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.api.changePassword(current, next);
      await widget.api.logout();
      await widget.onSessionEnded();
    } catch (e) {
      if (mounted) setState(() => _busy = false);
      _snack('Could not change password. ${_msg(e)}');
    }
  }

  Future<void> _checkUpdatesNow() async {
    try {
      final current =
          widget.currentVersion ?? (await PackageInfo.fromPlatform()).version;
      final info = await UpdateChecker().checkLatest(current);
      if (!mounted) return;
      if (info == null) {
        _snack('You’re up to date ($current)');
      } else {
        await showUpdateFlow(context, info);
      }
    } catch (e) {
      _snack('Could not check for updates. ${_msg(e)}');
    }
  }

  String _msg(Object e) => friendlyError(e);

  Widget _visibilityToggle(bool obscure, VoidCallback onTap) {
    return IconButton(
      icon: Icon(
        obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
      ),
      tooltip: obscure ? 'Show password' : 'Hide password',
      onPressed: onTap,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final p = _profile;
    return PageList(
      maxWidth: kFormWidth,
      children: [
        // A single column child keeps every section built, so focus and
        // scroll-to-field work across the whole form.
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const PageHeader(
              title: 'Profile',
              subtitle: 'Your account on this household server',
            ),
            const SizedBox(height: 16),
            if (widget.updateInfo != null && !_updateDismissed) ...[
              UpdateBanner(
                info: widget.updateInfo!,
                currentVersion: widget.currentVersion,
                onDismiss: () => setState(() => _updateDismissed = true),
              ),
              const SizedBox(height: 16),
            ],
            if (_error != null) ...[
              InlineError(_error!),
              const SizedBox(height: 16),
            ],
            if (p == null)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              )
            else ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      CircleAvatar(
                        radius: 30,
                        backgroundColor: kLink,
                        foregroundColor: Colors.white,
                        child: Text(
                          p.initials,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              p.displayName,
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              p.email,
                              style: TextStyle(color: scheme.onSurfaceVariant),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              [
                                if (p.primaryRole != null)
                                  p.primaryRole == 'admin' ? 'Admin' : 'Member',
                                if (p.createdAt != null)
                                  'since ${formatDate(p.createdAt)}',
                              ].join(' · '),
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SectionLabel('Display name'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _nameCtrl,
                        decoration: const InputDecoration(labelText: 'Name'),
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _busy ? null : _saveName(),
                      ),
                      const SizedBox(height: 12),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton(
                          onPressed: _busy ? null : _saveName,
                          child: const Text('Save name'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SectionLabel('Change email'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _newEmailCtrl,
                        decoration: const InputDecoration(
                          labelText: 'New email',
                          prefixIcon: Icon(Icons.mail_outline),
                        ),
                        keyboardType: TextInputType.emailAddress,
                        autofillHints: const [AutofillHints.email],
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _emailPwCtrl,
                        decoration: InputDecoration(
                          labelText: 'Current password',
                          prefixIcon: const Icon(Icons.lock_outline),
                          suffixIcon: _visibilityToggle(
                            _obscureEmailPw,
                            () => setState(
                              () => _obscureEmailPw = !_obscureEmailPw,
                            ),
                          ),
                        ),
                        obscureText: _obscureEmailPw,
                        autofillHints: const [AutofillHints.password],
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'You’ll be signed out everywhere and log in with the new email.',
                        style: context.caption,
                      ),
                      const SizedBox(height: 12),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton(
                          onPressed: _busy ? null : _changeEmail,
                          child: const Text('Change email'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SectionLabel('Change password'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _currentPwCtrl,
                        decoration: InputDecoration(
                          labelText: 'Current password',
                          prefixIcon: const Icon(Icons.lock_outline),
                          suffixIcon: _visibilityToggle(
                            _obscureCurrent,
                            () => setState(
                              () => _obscureCurrent = !_obscureCurrent,
                            ),
                          ),
                        ),
                        obscureText: _obscureCurrent,
                        autofillHints: const [AutofillHints.password],
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _newPwCtrl,
                        decoration: InputDecoration(
                          labelText: 'New password',
                          prefixIcon: const Icon(Icons.lock_outline),
                          suffixIcon: _visibilityToggle(
                            _obscureNew,
                            () => setState(() => _obscureNew = !_obscureNew),
                          ),
                        ),
                        obscureText: _obscureNew,
                        autofillHints: const [AutofillHints.newPassword],
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _confirmPwCtrl,
                        decoration: InputDecoration(
                          labelText: 'Confirm new password',
                          prefixIcon: const Icon(Icons.lock_outline),
                          suffixIcon: _visibilityToggle(
                            _obscureNew,
                            () => setState(() => _obscureNew = !_obscureNew),
                          ),
                        ),
                        obscureText: _obscureNew,
                        autofillHints: const [AutofillHints.newPassword],
                        onSubmitted: (_) => _busy ? null : _changePassword(),
                      ),
                      const SizedBox(height: 12),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton(
                          onPressed: _busy ? null : _changePassword,
                          child: const Text('Change password'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SectionLabel('Household'),
              Card(
                child: Column(
                  children: [
                    for (final m in p.memberships)
                      ListTile(
                        leading: const Icon(Icons.home_work_outlined),
                        title: Text(m.householdName),
                        subtitle: Text(
                          '${m.role == 'admin' ? 'Admin' : 'Member'} · ${m.timezone} · ${m.currency}',
                        ),
                      ),
                  ],
                ),
              ),
              const SectionLabel('App'),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.info_outline),
                      title: Text('HomeOps ${widget.currentVersion ?? ''}'),
                      subtitle: const Text('Installed version'),
                    ),
                    if (!kIsWeb) ...[
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.system_update_outlined),
                        title: const Text('Updates'),
                        subtitle: Text(
                          widget.updateInfo == null
                              ? 'No update found at startup — check manually anytime.'
                              : 'HomeOps ${widget.updateInfo!.tag} is available',
                        ),
                        trailing: TextButton(
                          onPressed: _busy ? null : _checkUpdatesNow,
                          child: const Text('Check now'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 24),
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () async {
                        await widget.api.logout();
                        await widget.onSessionEnded();
                      },
                style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
                icon: const Icon(Icons.logout, size: 18),
                label: const Text('Log out'),
              ),
            ],
          ],
        ),
      ],
    );
  }
}
