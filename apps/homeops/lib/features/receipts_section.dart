import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

const _extMime = {
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'webp': 'image/webp',
  'pdf': 'application/pdf',
};

class ReceiptsSection extends StatefulWidget {
  final ApiClient api;
  final String billId;
  final String occurrenceId;
  const ReceiptsSection({
    super.key,
    required this.api,
    required this.billId,
    required this.occurrenceId,
  });

  @override
  State<ReceiptsSection> createState() => _ReceiptsSectionState();
}

class _ReceiptsSectionState extends State<ReceiptsSection> {
  late Future<List<ReceiptFile>> _future;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _future = widget.api.getReceipts(widget.billId, widget.occurrenceId);
  }

  void _reload() => setState(
      () => _future = widget.api.getReceipts(widget.billId, widget.occurrenceId));

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionLabel('Receipts'),
        FutureBuilder<List<ReceiptFile>>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Padding(
                padding: EdgeInsets.all(16),
                child: Center(child: CircularProgressIndicator()),
              );
            }
            final items = snap.data ?? const <ReceiptFile>[];
            if (items.isEmpty) {
              return const Text('No receipts attached to this payment yet.',
                  style: TextStyle(color: kText2));
            }
            return Card(
              child: Column(
                children: [
                  for (var i = 0; i < items.length; i++) ...[
                    if (i > 0) const Divider(height: 1),
                    ListTile(
                      leading: Icon(
                          items[i].contentType == 'application/pdf'
                              ? Icons.picture_as_pdf_outlined
                              : Icons.image_outlined),
                      title: Text(items[i].filename),
                      subtitle: Text(
                          '${items[i].contentType} · ${(items[i].sizeBytes / 1024).toStringAsFixed(0)} KB · ${formatDate(items[i].createdAt)}'),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline),
                        tooltip: 'Delete receipt',
                        onPressed: _busy ? null : () => _delete(items[i]),
                      ),
                      onTap: () => _view(items[i]),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: _busy ? null : _attach,
          icon: _busy
              ? const SizedBox(
                  width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.attach_file),
          label: const Text('Attach receipt (image or PDF, max 2 MB)'),
        ),
      ],
    );
  }

  Future<void> _attach() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp', 'pdf'],
    );
    if (file == null || !mounted) return;
    final ext = (file.extension ?? '').toLowerCase();
    final mime = _extMime[ext];
    if (mime == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Unsupported file type')));
      return;
    }
    setState(() => _busy = true);
    try {
      final bytes = await file.readAsBytes();
      await widget.api.uploadReceipt(
        widget.billId,
        widget.occurrenceId,
        filename: file.name,
        contentType: mime,
        bytes: bytes,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Receipt attached')));
      _reload();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Upload failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _view(ReceiptFile r) async {
    try {
      final bytes = await widget.api.downloadReceipt(r.id);
      if (!mounted) return;
      final isImage = r.contentType.startsWith('image/');
      await showDialog<void>(
        context: context,
        builder: (_) => AlertDialog(
          title: Text(r.filename),
          content: isImage
              ? Image.memory(Uint8List.fromList(bytes), fit: BoxFit.contain)
              : Text(
                  'PDF receipt (${(bytes.length / 1024).toStringAsFixed(0)} KB). Preview isn’t available in-app for PDFs; the file is stored on your HomeOps server.',
                  style: const TextStyle(color: kText2)),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context), child: const Text('Close')),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not open receipt: $e')));
      }
    }
  }

  Future<void> _delete(ReceiptFile r) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete receipt?'),
        content: Text('“${r.filename}” will be removed from the server.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await widget.api.deleteReceipt(r.id);
      _reload();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not delete: $e')));
      }
    }
  }
}
