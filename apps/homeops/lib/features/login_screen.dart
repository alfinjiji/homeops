import 'package:material_ui/material_ui.dart';

import 'dart:async';

import 'package:package_info_plus/package_info_plus.dart';

import '../src/api_client.dart';
import '../src/theme.dart';
import '../src/update_check.dart';
import 'update_banner.dart';

class LoginScreen extends StatefulWidget {
  final ApiClient api;
  final VoidCallback onLoggedIn;
  final void Function(String newBaseUrl) onBaseUrlChanged;

  /// Test overrides for the logged-out update check.
  final Future<UpdateInfo?> Function(String currentVersion)? updateCheck;
  final String? appVersionOverride;

  const LoginScreen({
    super.key,
    required this.api,
    required this.onLoggedIn,
    required this.onBaseUrlChanged,
    this.updateCheck,
    this.appVersionOverride,
  });

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  final _name = TextEditingController();
  final _newPassword = TextEditingController();
  bool _inviteMode = false;
  bool _busy = false;
  String? _error;
  UpdateInfo? _updateInfo;
  String? _currentVersion;
  bool _updateDismissed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_checkUpdates());
  }

  /// Logged-out update check (throttled 12h via the offline cache):
  /// users stuck at the login screen still learn an update exists.
  Future<void> _checkUpdates() async {
    try {
      final current = widget.appVersionOverride ??
          (await PackageInfo.fromPlatform()).version;
      final info = widget.updateCheck != null
          ? await widget.updateCheck!(current)
          : await checkForUpdateThrottled(current, cache: widget.api.cache);
      if (mounted && info != null) {
        setState(() {
          _currentVersion = current;
          _updateInfo = info;
        });
      }
    } catch (_) {
      // Best-effort; never block login.
    }
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_inviteMode) {
        await widget.api.acceptInvite(
            _code.text.trim(), _name.text.trim(), _newPassword.text);
      } else {
        await widget.api.login(_email.text.trim(), _password.text);
      }
      if (mounted) widget.onLoggedIn();
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } on ApiNetworkException {
      setState(() => _error =
          'Could not reach the server at ${widget.api.baseUrl}. Check the URL, VPN and that HomeOps is running.');
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.home_work_outlined, size: 48, color: kLink),
                const SizedBox(height: 12),
                const Text('HomeOps',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 26, fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                _ServerUrlField(
                  key: ValueKey(widget.api.baseUrl),
                  initialUrl: widget.api.baseUrl,
                  onSave: widget.onBaseUrlChanged,
                ),
                const SizedBox(height: 24),
                if (_updateInfo != null && !_updateDismissed) ...[
                  UpdateBanner(
                    info: _updateInfo!,
                    currentVersion: _currentVersion,
                    onDismiss: () => setState(() => _updateDismissed = true),
                  ),
                  const SizedBox(height: 16),
                ],
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('Log in')),
                    ButtonSegment(value: true, label: Text('Accept invite')),
                  ],
                  selected: {_inviteMode},
                  onSelectionChanged: (s) => setState(() => _inviteMode = s.first),
                ),
                const SizedBox(height: 20),
                if (!_inviteMode) ...[
                  TextField(
                    controller: _email,
                    decoration: const InputDecoration(labelText: 'Email'),
                    keyboardType: TextInputType.emailAddress,
                    autofocus: true,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _password,
                    decoration: const InputDecoration(labelText: 'Password'),
                    obscureText: true,
                    onSubmitted: (_) => _submit(),
                  ),
                ] else ...[
                  TextField(
                    controller: _code,
                    decoration: const InputDecoration(labelText: 'Invite code'),
                    autofocus: true,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _name,
                    decoration: const InputDecoration(labelText: 'Your name'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _newPassword,
                    decoration: const InputDecoration(labelText: 'Choose a password'),
                    obscureText: true,
                    onSubmitted: (_) => _submit(),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 14),
                  Text(_error!, style: const TextStyle(color: kDanger)),
                ],
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: _busy ? null : _submit,
                  child: _busy
                      ? const SizedBox(
                          width: 20, height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : Text(_inviteMode ? 'Join household' : 'Log in'),
                ),
                const SizedBox(height: 12),
                const Text(
                  'First admin is created by the server operator (bootstrap). Members join via an admin invite. Reachable over LAN/VPN only.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: kText3, fontSize: 13),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Editable HomeOps server URL shown before login — a phone's default
/// `127.0.0.1:8080` points at itself, so the LAN/VPN address of the server
/// must be settable here, not only in Settings after login.
class _ServerUrlField extends StatefulWidget {
  final String initialUrl;
  final void Function(String newBaseUrl) onSave;
  const _ServerUrlField({super.key, required this.initialUrl, required this.onSave});

  @override
  State<_ServerUrlField> createState() => _ServerUrlFieldState();
}

class _ServerUrlFieldState extends State<_ServerUrlField> {
  late final TextEditingController _urlCtrl =
      TextEditingController(text: widget.initialUrl);

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  void _save() {
    final url = _urlCtrl.text.trim().replaceAll(RegExp(r'/$'), '');
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Enter a valid http(s) server URL')));
      return;
    }
    widget.onSave(url);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _urlCtrl,
          decoration: const InputDecoration(
            labelText: 'HomeOps server URL',
            hintText: 'http://192.168.1.50:8080',
            helperText: 'LAN or VPN address of your HomeOps server',
          ),
          keyboardType: TextInputType.url,
          onSubmitted: (_) => _save(),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: OutlinedButton.icon(
            onPressed: _save,
            icon: const Icon(Icons.link),
            label: const Text('Save & reconnect'),
          ),
        ),
      ],
    );
  }
}
