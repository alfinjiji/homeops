import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../src/sync/net_bridge.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

/// Joins this device to the household by scanning (or pasting) the pairing
/// QR an admin shows under Settings → Devices.
class PairScreen extends StatefulWidget {
  /// Completes the pairing; returns an error message, or null on success.
  final Future<String?> Function(PairingInfo info) onPair;
  const PairScreen({super.key, required this.onPair});

  @override
  State<PairScreen> createState() => _PairScreenState();
}

class _PairScreenState extends State<PairScreen> {
  final _text = TextEditingController();
  bool _busy = false;
  bool _scanning = false;
  String? _error;

  Future<void> _submit(String raw) async {
    final info = PairingInfo.parse(raw);
    if (info == null) {
      setState(() => _error = 'That is not a HomeOps pairing code.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _scanning = false;
    });
    final err = await widget.onPair(info);
    if (!mounted) return;
    if (err == null) {
      Navigator.pop(context);
    } else {
      setState(() {
        _busy = false;
        _error = err;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Pair this device')),
      body: PageList(children: [
        Text(
          'On a signed-in device open Settings → Devices → Add device, then scan the QR code here. The code works once and expires in 10 minutes.',
          style: context.caption,
        ),
        const SizedBox(height: 16),
        if (_scanning)
          SizedBox(
            height: 280,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: MobileScanner(
                onDetect: (capture) {
                  final v = capture.barcodes.map((b) => b.rawValue).whereType<String>().firstOrNull;
                  if (v != null && !_busy) _submit(v);
                },
              ),
            ),
          )
        else
          OutlinedButton.icon(
            key: const ValueKey('scan-qr'),
            onPressed: _busy ? null : () => setState(() => _scanning = true),
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('Scan QR code'),
          ),
        const SizedBox(height: 16),
        TextField(
          key: const ValueKey('pair-text'),
          controller: _text,
          minLines: 2,
          maxLines: 4,
          decoration: const InputDecoration(labelText: 'Or paste the pairing code'),
        ),
        if (_error != null) ...[const SizedBox(height: 12), InlineError(_error!)],
        const SizedBox(height: 16),
        FilledButton(
          key: const ValueKey('pair-submit'),
          onPressed: _busy ? null : () => _submit(_text.text),
          child: _busy ? const BusyIndicator() : const Text('Pair'),
        ),
      ]),
    );
  }
}
