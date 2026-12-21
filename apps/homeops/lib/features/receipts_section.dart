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

class PickedBillFile {
  final String name;
  final String mime;
  final List<int> bytes;
  const PickedBillFile(this.name, this.mime, this.bytes);
}

/// Asks for a photo or PDF of a bill. Null when cancelled or unsupported.
Future<PickedBillFile?> pickBillFile(BuildContext context) async {
  final file = await FilePicker.pickFile(
    type: FileType.custom,
    allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp', 'pdf'],
  );
  if (file == null) return null;
  final mime = _extMime[(file.extension ?? '').toLowerCase()];
  if (mime == null) {
    if (context.mounted) showSnack(context, 'Unsupported file type');
    return null;
  }
  return PickedBillFile(file.name, mime, await file.readAsBytes());
}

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

  void _reload() {
    setState(() {
      _future = widget.api.getReceipts(widget.billId, widget.occurrenceId);
    });
  }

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
              return Text(
                'Nothing attached to this payment yet.',
                style: context.caption,
              );
            }
            return GroupCard(
              children: [
                for (var i = 0; i < items.length; i++)
                  ListTile(
                    leading: Icon(
                      items[i].contentType == 'application/pdf'
                          ? Icons.picture_as_pdf_outlined
                          : Icons.image_outlined,
                    ),
                    title: Text(items[i].filename),
                    subtitle: Text(
                      '${items[i].contentType == 'application/pdf' ? 'PDF' : 'Image'} · ${(items[i].sizeBytes / 1024).toStringAsFixed(0)} KB · ${formatDate(items[i].createdAt)}',
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      tooltip: 'Delete receipt',
                      onPressed: _busy ? null : () => _delete(items[i]),
                    ),
                    onTap: () => _view(items[i]),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 12,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: _busy ? null : _attach,
              icon: _busy
                  ? const BusyIndicator()
                  : const Icon(Icons.attach_file, size: 18),
              label: const Text('Attach receipt'),
            ),
            Text('Photo or PDF, up to 10 MB', style: context.caption),
          ],
        ),
      ],
    );
  }

  Future<void> _attach() async {
    final file = await pickBillFile(context);
    if (file == null || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.api.uploadReceipt(
        widget.billId,
        widget.occurrenceId,
        filename: file.name,
        contentType: file.mime,
        bytes: file.bytes,
      );
      if (!mounted) return;
      showSnack(context, 'Receipt attached');
      _reload();
    } catch (e) {
      if (mounted) showSnack(context, 'Upload failed. ${friendlyError(e)}');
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
                  style: context.caption,
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not open receipt. ${friendlyError(e)}'),
          ),
        );
      }
    }
  }

  Future<void> _delete(ReceiptFile r) async {
    final ok = await confirmDialog(
      context,
      title: 'Delete receipt?',
      message: '“${r.filename}” will be removed from the server.',
      actionLabel: 'Delete',
      destructive: true,
    );
    if (!ok || !mounted) return;
    try {
      await widget.api.deleteReceipt(r.id);
      _reload();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not delete. ${friendlyError(e)}')),
        );
      }
    }
  }
}
