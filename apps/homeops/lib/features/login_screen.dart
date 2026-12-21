import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../src/api_client.dart';
import '../src/sync/net_bridge.dart';
import '../src/theme.dart';
import '../src/update_check.dart';
import '../src/widgets.dart';
import 'pair_screen.dart';
import 'update_banner.dart';

/// Reachability probe for the server URL field: GET `<url>/health`.
/// Returns (reachable, human-readable detail). Injectable in tests.
/// A non-200 HTML answer (e.g. Apache's default 404 on a borrowed port)
/// gets a named "something else is answering" diagnostic instead of a
/// generic status code.
Future<(bool, String)> defaultTestConnection(
  String url, {
  http.Client? client,
}) async {
  final base = url.trim().replaceAll(RegExp(r'/$'), '');
  try {
    final uri = Uri.parse('$base/health');
    final res = await (client?.get(uri) ?? http.get(uri)).timeout(
      const Duration(seconds: 5),
    );
    if (res.statusCode != 200) {
      final body = res.body.toLowerCase();
      if (body.contains('<html') || body.contains('<!doctype')) {
        return (
          false,
          'Something else is answering on this port (HTTP ${res.statusCode}) — it isn’t a HomeOps server. Check the port matches your server’s HTTP_PORT setting.',
        );
      }
      return (
        false,
        'Server responded ${res.statusCode} — is this a HomeOps server?',
      );
    }
    final decoded = jsonDecode(res.body);
    if (decoded is Map && decoded['status'] == 'ok') {
      final v = decoded['version']?.toString() ?? '';
      return (
        true,
        v.isEmpty
            ? 'Reachable — HomeOps server found'
            : 'Reachable — HomeOps $v',
      );
    }
    return (
      false,
      'Reached something, but it did not answer like HomeOps (/health check failed)',
    );
  } catch (_) {
    return (
      false,
      'Can’t reach $base — check the address, VPN and that the server is running',
    );
  }
}

class LoginScreen extends StatefulWidget {
  final ApiClient api;
  final VoidCallback onLoggedIn;
  final void Function(String newBaseUrl) onBaseUrlChanged;

  /// Pairs this device from a QR payload (null hides the option).
  final Future<String?> Function(PairingInfo info)? onPair;

  /// Test overrides for the logged-out update check and connection test.
  final Future<UpdateInfo?> Function(String currentVersion)? updateCheck;
  final Future<(bool, String)> Function(String url)? testConnection;
  final String? appVersionOverride;

  const LoginScreen({
    super.key,
    required this.api,
    required this.onLoggedIn,
    required this.onBaseUrlChanged,
    this.onPair,
    this.updateCheck,
    this.testConnection,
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
  final _passwordFocus = FocusNode();
  bool _inviteMode = false;
  bool _busy = false;
  bool _obscurePassword = true;
  bool _obscureNewPassword = true;
  String? _error;
  UpdateInfo? _updateInfo;
  String? _currentVersion;
  bool _updateDismissed = false;
  bool _checkingUpdate = false;
  bool _connectionExpanded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_checkUpdates());
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _code.dispose();
    _name.dispose();
    _newPassword.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  /// Logged-out update check (throttled via the offline cache):
  /// users stuck at the login screen still learn an update exists.
  /// [force] bypasses the cache — used by the manual "Check for updates"
  /// button so a just-published release is found immediately instead of
  /// after the negative-cache window (30 min) expires.
  Future<void> _checkUpdates({bool force = false, bool manual = false}) async {
    // Only manual checks show the footer spinner; the silent startup check
    // must not spin (or flash) on every launch.
    if (mounted && manual) setState(() => _checkingUpdate = true);
    try {
      final current =
          widget.appVersionOverride ??
          (await PackageInfo.fromPlatform()).version;
      if (mounted) setState(() => _currentVersion = current);
      // The web app is updated on the server, not downloaded.
      if (kIsWeb) return;
      final info = widget.updateCheck != null
          ? await widget.updateCheck!(current)
          : await checkForUpdateThrottled(
              current,
              cache: widget.api.cache,
              force: force,
            );
      if (!mounted) return;
      setState(() {
        _checkingUpdate = false;
        if (info != null) {
          _updateInfo = info;
          _updateDismissed = false;
        }
      });
      if (force && info == null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('You’re up to date ($current)')));
      }
    } catch (_) {
      if (mounted) setState(() => _checkingUpdate = false);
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
          _code.text.trim(),
          _name.text.trim(),
          _newPassword.text,
        );
      } else {
        await widget.api.login(_email.text.trim(), _password.text);
      }
      if (mounted) widget.onLoggedIn();
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } on ApiNetworkException {
      // The likeliest cause on a first run is a wrong/unreachable server
      // URL — open the connection card so the fix is one tap away.
      setState(() {
        _error = 'Could not reach the server. Check the Server connection card below.';
        _connectionExpanded = true;
      });
    } catch (e) {
      setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<(bool, String)> _testConnection(String url) =>
      widget.testConnection?.call(url) ?? defaultTestConnection(url);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: AutofillGroup(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Icon(Icons.home_work_outlined, size: 44, color: kLink),
                  const SizedBox(height: 14),
                  Text(
                    'Welcome to HomeOps',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Sign in to your household server',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 28),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(
                        value: false,
                        icon: Icon(Icons.login, size: 18),
                        label: Text('Log in'),
                      ),
                      ButtonSegment(
                        value: true,
                        icon: Icon(Icons.mail_outlined, size: 18),
                        label: Text('Accept invite'),
                      ),
                    ],
                    selected: {_inviteMode},
                    onSelectionChanged: (s) =>
                        setState(() => _inviteMode = s.first),
                  ),
                  const SizedBox(height: 20),
                  if (_updateInfo != null && !_updateDismissed) ...[
                    UpdateBanner(
                      info: _updateInfo!,
                      currentVersion: _currentVersion,
                      onDismiss: () => setState(() => _updateDismissed = true),
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (!_inviteMode) ...[
                    TextField(
                      controller: _email,
                      decoration: const InputDecoration(
                        labelText: 'Email',
                        prefixIcon: Icon(Icons.mail_outline),
                      ),
                      keyboardType: TextInputType.emailAddress,
                      textInputAction: TextInputAction.next,
                      autofillHints: const [AutofillHints.email],
                      autofocus: true,
                      onSubmitted: (_) => _passwordFocus.requestFocus(),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _password,
                      focusNode: _passwordFocus,
                      decoration: InputDecoration(
                        labelText: 'Password',
                        prefixIcon: const Icon(Icons.lock_outline),
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscurePassword
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                          tooltip: _obscurePassword
                              ? 'Show password'
                              : 'Hide password',
                          onPressed: () => setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
                        ),
                      ),
                      obscureText: _obscurePassword,
                      autofillHints: const [AutofillHints.password],
                      onSubmitted: (_) => _submit(),
                    ),
                  ] else ...[
                    TextField(
                      controller: _code,
                      decoration: const InputDecoration(
                        labelText: 'Invite code',
                        prefixIcon: Icon(Icons.key_outlined),
                      ),
                      autofocus: true,
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _name,
                      decoration: const InputDecoration(
                        labelText: 'Your name',
                        prefixIcon: Icon(Icons.person_outline),
                      ),
                      autofillHints: const [AutofillHints.name],
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => FocusScope.of(context).nextFocus(),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _newPassword,
                      decoration: InputDecoration(
                        labelText: 'Choose a password',
                        prefixIcon: const Icon(Icons.lock_outline),
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscureNewPassword
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                          tooltip: _obscureNewPassword
                              ? 'Show password'
                              : 'Hide password',
                          onPressed: () => setState(
                            () => _obscureNewPassword = !_obscureNewPassword,
                          ),
                        ),
                      ),
                      obscureText: _obscureNewPassword,
                      autofillHints: const [AutofillHints.newPassword],
                      onSubmitted: (_) => _submit(),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 14),
                    InlineError(_error!),
                  ],
                  const SizedBox(height: 18),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(44, 52),
                    ),
                    onPressed: _busy ? null : _submit,
                    child: _busy
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(_inviteMode ? 'Join household' : 'Log in'),
                  ),
                  if (widget.onPair != null) ...[
                    const SizedBox(height: 8),
                    TextButton.icon(
                      key: const ValueKey('pair-device'),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => PairScreen(
                            onPair: (info) async {
                              final err = await widget.onPair!(info);
                              if (err == null) widget.onLoggedIn();
                              return err;
                            },
                          ),
                        ),
                      ),
                      icon: const Icon(Icons.qr_code_scanner, size: 18),
                      label: const Text('Pair with QR code'),
                    ),
                  ],
                  const SizedBox(height: 20),
                  // The web app only talks to the server that served it.
                  if (!kIsWeb)
                    _ConnectionCard(
                      key: ValueKey(widget.api.baseUrl),
                      initialUrl: widget.api.baseUrl,
                      expanded: _connectionExpanded,
                      onToggleExpanded: () => setState(
                        () => _connectionExpanded = !_connectionExpanded,
                      ),
                      onSave: widget.onBaseUrlChanged,
                      onTest: _testConnection,
                    ),
                  const SizedBox(height: 8),
                  Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 4,
                    children: [
                      if (_currentVersion != null)
                        Text(
                          'HomeOps $_currentVersion',
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: 13,
                          ),
                        ),
                      if (!kIsWeb)
                        TextButton.icon(
                          onPressed: _checkingUpdate
                              ? null
                              : () => _checkUpdates(force: true, manual: true),
                          icon: _checkingUpdate
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.refresh, size: 16),
                          label: const Text('Check for updates'),
                        ),
                    ],
                  ),
                  Text(
                    _inviteMode
                        ? 'Codes are single-use and expire after 48 hours. Ask an admin for a new one if yours expired.'
                        : 'First admin is created by the server operator (bootstrap). Members join via an admin invite.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Collapsed-by-default server connection card: shows the current server
/// URL, explains how to reach the server (ⓘ), expands to edit + test.
class _ConnectionCard extends StatefulWidget {
  final String initialUrl;
  final bool expanded;
  final VoidCallback onToggleExpanded;
  final void Function(String newBaseUrl) onSave;
  final Future<(bool, String)> Function(String url) onTest;

  const _ConnectionCard({
    super.key,
    required this.initialUrl,
    required this.expanded,
    required this.onToggleExpanded,
    required this.onSave,
    required this.onTest,
  });

  @override
  State<_ConnectionCard> createState() => _ConnectionCardState();
}

class _ConnectionCardState extends State<_ConnectionCard> {
  late final TextEditingController _urlCtrl = TextEditingController(
    text: widget.initialUrl,
  );
  bool _testing = false;
  (bool, String)? _result;
  String? _testedUrl;

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  String get _currentTypedUrl =>
      _urlCtrl.text.trim().replaceAll(RegExp(r'/$'), '');

  void _save() {
    final url = _currentTypedUrl;
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a valid http(s) server URL')),
      );
      return;
    }
    widget.onSave(url);
  }

  Future<void> _test() async {
    final url = _currentTypedUrl;
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a valid http(s) server URL')),
      );
      return;
    }
    setState(() => _testing = true);
    final result = await widget.onTest(url);
    if (!mounted) return;
    setState(() {
      _testing = false;
      _result = result;
      _testedUrl = url;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final okColor = context.colors.success;
    final badColor = context.colors.danger;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.dns_outlined, color: scheme.onSurfaceVariant),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Server connection',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Text(
                        widget.initialUrl,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.info_outline),
                  tooltip: 'How to connect',
                  onPressed: () => showServerConnectionHelp(context),
                ),
                IconButton(
                  icon: Icon(
                    widget.expanded ? Icons.expand_less : Icons.expand_more,
                  ),
                  tooltip: widget.expanded
                      ? 'Hide server URL'
                      : 'Edit server URL',
                  onPressed: widget.onToggleExpanded,
                ),
              ],
            ),
            if (widget.expanded) ...[
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: TextField(
                  controller: _urlCtrl,
                  decoration: const InputDecoration(
                    labelText: 'HomeOps server URL',
                    hintText: 'http://192.168.1.50:8080',
                    prefixIcon: Icon(Icons.link),
                  ),
                  keyboardType: TextInputType.url,
                  onSubmitted: (_) => _save(),
                ),
              ),
              if (_result != null) ...[
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _result!.$1 ? okColor : badColor,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _result!.$2 +
                              (_testedUrl != null &&
                                      _testedUrl != widget.initialUrl
                                  ? ' · Not saved yet — tap Save & reconnect'
                                  : ''),
                          style: TextStyle(
                            color: _result!.$1 ? okColor : badColor,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                // Stacked full-width: two labelled buttons side-by-side
                // overflow a phone-width card.
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _testing ? null : _test,
                      icon: _testing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.network_check),
                      label: Text(_testing ? 'Testing…' : 'Test connection'),
                    ),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      onPressed: _save,
                      icon: const Icon(Icons.link),
                      label: const Text('Save & reconnect'),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// ⓘ sheet: how to reach your HomeOps server from this device.
void showServerConnectionHelp(BuildContext context) {
  showAppModal<void>(context, (_) => const _ConnectionHelpSheet());
}

class _ConnectionHelpSheet extends StatelessWidget {
  const _ConnectionHelpSheet();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, context.isWide ? 20 : 0, 20, 24),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.info_outline, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'How to connect to your HomeOps server',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const _HelpSection(
                icon: Icons.wifi_outlined,
                title: '1. At home, on the same Wi-Fi',
                body:
                    'Use your server’s local address, for example '
                    'http://192.168.1.50:8080. Find it on the server with '
                    '`hostname -I`, and use the port from its .env '
                    '(HTTP_PORT, default 8080).',
              ),
              const _HelpSection(
                icon: Icons.vpn_key_outlined,
                title: '2. Away from home — use a VPN',
                body:
                    'Install Tailscale (or WireGuard) on both the server '
                    'and this device, join the same private network, then '
                    'use the server’s VPN address here — its 100.x.y.z '
                    'address or its MagicDNS name like '
                    'http://homeops.tailnet.ts.net:8080.',
              ),
              const _HelpSection(
                icon: Icons.fact_check_outlined,
                title: '3. Check it works before logging in',
                body:
                    'Open http://<server-address>/health in a browser — '
                    'it should show {"status":"ok"}. Or expand this card '
                    'and tap Test connection.',
              ),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.shield_outlined,
                      color: scheme.onErrorContainer,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Never port-forward port 8080 to the public internet. '
                        'HomeOps is designed for your private LAN/VPN only.',
                        style: TextStyle(color: scheme.onErrorContainer),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              TextButton.icon(
                onPressed: () => launchUrl(
                  Uri.parse(
                    'https://github.com/alfinjiji/homeops/blob/main/docs/setup-guide.md',
                  ),
                  mode: LaunchMode.externalApplication,
                ),
                icon: const Icon(Icons.open_in_new),
                label: const Text('Open the full setup guide'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HelpSection extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;
  const _HelpSection({
    required this.icon,
    required this.title,
    required this.body,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: scheme.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(body, style: TextStyle(color: scheme.onSurfaceVariant)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
