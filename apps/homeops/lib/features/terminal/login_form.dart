import 'package:material_ui/material_ui.dart';

import '../../src/terminal_login_store.dart';
import '../../src/theme.dart';
import '../../src/widgets.dart';
import '../server_common.dart';

/// What the form hands back when the person taps Connect.
typedef LoginSubmit = void Function(
  String username,
  String password,
  bool remember,
);

/// The sign-in form. It remembers the username, and, when the person allowed
/// it, offers a saved password so signing in is one tap. A saved password is
/// not used on an address that is not encrypted.
class TerminalLoginForm extends StatefulWidget {
  final SavedLogin? saved;
  final bool canSavePassword;
  final bool unencrypted;
  final bool busy;
  final String? error;
  final LoginSubmit onSubmit;
  final VoidCallback onForget;

  const TerminalLoginForm({
    super.key,
    required this.saved,
    required this.canSavePassword,
    required this.unencrypted,
    required this.busy,
    required this.error,
    required this.onSubmit,
    required this.onForget,
  });

  @override
  State<TerminalLoginForm> createState() => _TerminalLoginFormState();
}

class _TerminalLoginFormState extends State<TerminalLoginForm> {
  late final _user = TextEditingController(text: widget.saved?.username ?? '');
  final _pass = TextEditingController();
  final _passFocus = FocusNode();
  late bool _remember = widget.saved?.password != null;
  String? _localError;

  bool get _usesSaved =>
      widget.saved?.password != null &&
      !widget.unencrypted &&
      _pass.text.isEmpty &&
      _user.text.trim() == widget.saved!.username;

  @override
  void didUpdateWidget(TerminalLoginForm old) {
    super.didUpdateWidget(old);
    // The saved login arrives after the first frame.
    if (old.saved == null && widget.saved != null) {
      if (_user.text.isEmpty) _user.text = widget.saved!.username;
      _remember = widget.saved!.password != null;
      if (widget.saved!.password == null) _passFocus.requestFocus();
    }
  }

  @override
  void dispose() {
    _user.dispose();
    _pass.dispose();
    _passFocus.dispose();
    super.dispose();
  }

  void _submit() {
    final user = _user.text.trim();
    final password = _usesSaved ? widget.saved!.password! : _pass.text;
    if (user.isEmpty || password.isEmpty) {
      setState(() => _localError = 'Enter the username and password.');
      return;
    }
    setState(() => _localError = null);
    widget.onSubmit(user, password, widget.canSavePassword && _remember);
  }

  @override
  Widget build(BuildContext context) {
    final error = _localError ?? widget.error;
    final savedPw = widget.saved?.password != null;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Sign in to the server',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                widget.canSavePassword
                    ? 'Use your server’s SSH account. The username is remembered on this device. '
                          'The password is kept only if you turn that on.'
                    : 'Use your server’s SSH account. The username is remembered on this device; '
                          'the password is never saved in the browser.',
                style: context.caption,
              ),
              if (widget.unencrypted)
                NoticeBanner(
                  'This address is not encrypted. Your password crosses the home network in '
                  'clear text. Use the Tailscale address to protect it.'
                  '${savedPw ? ' A saved password is not used here.' : ''}',
                ),
              const SizedBox(height: 16),
              TextField(
                controller: _user,
                enabled: !widget.busy,
                autocorrect: false,
                enableSuggestions: false,
                autofillHints: const [AutofillHints.username],
                textInputAction: TextInputAction.next,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(labelText: 'Username'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _pass,
                focusNode: _passFocus,
                enabled: !widget.busy,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                autofocus: widget.saved != null && !savedPw,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: 'Password',
                  hintText: _usesSaved ? 'Saved on this device' : null,
                  prefixIcon: _usesSaved
                      ? const Icon(Icons.key_outlined, size: 20)
                      : null,
                ),
              ),
              if (widget.canSavePassword)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _remember,
                  onChanged: widget.busy
                      ? null
                      : (v) => setState(() => _remember = v ?? false),
                  title: const Text('Remember password on this device'),
                  subtitle: const Text(
                    'Kept in the system keyring. Turn off to forget it.',
                  ),
                ),
              if (error != null) ...[
                const SizedBox(height: 12),
                InlineError(error),
              ],
              const SizedBox(height: 16),
              FilledButton(
                onPressed: widget.busy ? null : _submit,
                child: widget.busy
                    ? const BusyIndicator()
                    : Text(
                        _usesSaved
                            ? 'Connect as ${widget.saved!.username}'
                            : 'Connect',
                      ),
              ),
              if (widget.saved != null) ...[
                const SizedBox(height: 4),
                TextButton(
                  onPressed: widget.busy
                      ? null
                      : () {
                          widget.onForget();
                          _user.clear();
                          _pass.clear();
                          setState(() => _remember = false);
                        },
                  child: const Text('Forget saved login'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
