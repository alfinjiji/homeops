import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/theme.dart';

class LoginScreen extends StatefulWidget {
  final ApiClient api;
  final VoidCallback onLoggedIn;
  const LoginScreen({super.key, required this.api, required this.onLoggedIn});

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
                Text(
                  'Server: ${widget.api.baseUrl}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: kText3, fontSize: 13),
                ),
                const SizedBox(height: 24),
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
