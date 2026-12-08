import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../src/theme.dart';

/// A scanned/typed code is usable as an item-name prefill when it's a
/// plausible barcode or stock label (no external product database in MVP —
/// plan task 3.2: manual entry always available, never blocked).
bool isValidBarcode(String code) {
  final c = code.trim();
  return c.length >= 4 && c.length <= 128 && !c.contains(' ');
}

class BarcodeScanScreen extends StatefulWidget {
  const BarcodeScanScreen({super.key});

  @override
  State<BarcodeScanScreen> createState() => _BarcodeScanScreenState();
}

class _BarcodeScanScreenState extends State<BarcodeScanScreen> {
  final MobileScannerController _controller = MobileScannerController();
  final _manual = TextEditingController();
  bool _done = false;

  @override
  void dispose() {
    _controller.dispose();
    _manual.dispose();
    super.dispose();
  }

  void _finish(String code) {
    if (_done) return;
    final c = code.trim();
    if (!isValidBarcode(c)) return;
    _done = true;
    Navigator.pop(context, c);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Scan barcode')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: ListView(
            children: [
              SizedBox(
                height: 320,
                child: MobileScanner(
                  controller: _controller,
                  onDetect: (capture) {
                    for (final b in capture.barcodes) {
                      final raw = b.rawValue;
                      if (raw != null && isValidBarcode(raw)) {
                        _finish(raw);
                        break;
                      }
                    }
                  },
                  errorBuilder: (context, error) => Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.camera_alt_outlined,
                          size: 40,
                          color: context.colors.muted,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Camera unavailable (${error.errorCode.name}). '
                          'Type the code below instead — scanning is a shortcut, never required.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: context.colors.muted),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Or type the code',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _manual,
                      decoration: const InputDecoration(
                        labelText: 'Barcode / code',
                        hintText: 'e.g. 8901234567890',
                      ),
                      keyboardType: TextInputType.text,
                      onSubmitted: (v) => _finish(v),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () => _finish(_manual.text),
                      child: const Text('Use this code'),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'The code prefills the item name — you can edit it before saving. No product database lookup is done.',
                      style: context.caption,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
