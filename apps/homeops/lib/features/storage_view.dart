import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models_media.dart';
import '../src/theme.dart';
import '../src/widgets.dart';
import 'gallery_screen.dart';

typedef _Data = (StorageStatus, StorageUsage?);

const _typeNames = {
  'photo': 'Photos',
  'video': 'Videos',
  'receipt': 'Receipts',
  'backup': 'Database backups',
};

const _typeIcons = {
  'photo': Icons.image_outlined,
  'video': Icons.videocam_outlined,
  'receipt': Icons.receipt_long_outlined,
  'backup': Icons.storage_outlined,
};

enum _View { drives, type, member, files }

String _files(int n) => n == 1 ? '1 file' : '$n files';

/// External storage: the drives as one pool, with per-drive, per-type,
/// per-member and file views.
class StorageView extends StatefulWidget {
  final ApiClient api;
  const StorageView({super.key, required this.api});

  @override
  State<StorageView> createState() => _StorageViewState();
}

class _StorageViewState extends State<StorageView> {
  late Future<_Data> _future = _load();
  _View _view = _View.drives;

  Future<_Data> _load() async {
    final status = await widget.api.getStorage();
    return (status, status.configured ? await widget.api.getStorageUsage() : null);
  }

  void _reload() => setState(() {
        _future = _load();
      });

  @override
  Widget build(BuildContext context) {
    return AsyncBody<_Data>(
      future: _future,
      isEmpty: (d) => !d.$1.configured,
      empty: const EmptyState(
        icon: Icons.usb_off_outlined,
        title: 'External storage is not set up',
        message: 'Files are kept on the server’s internal disk. See the external storage runbook.',
      ),
      onRetry: _reload,
      builder: (context, data) {
        final (status, usage) = data;
        return PageList(children: [
          PageHeader(
            title: 'Storage',
            subtitle: 'All drives work as one pool, with one copy of each file',
            actions: [
              IconButton.outlined(onPressed: _reload, tooltip: 'Refresh', icon: const Icon(Icons.refresh))
            ],
          ),
          const SizedBox(height: 14),
          if (status.status != 'ok') _Notice(status),
          _PoolCard(status),
          const SizedBox(height: 14),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final (view, label) in const [
              (_View.drives, 'Drives'),
              (_View.type, 'By type'),
              (_View.member, 'By member'),
              (_View.files, 'Files'),
            ])
              ChoiceChip(
                label: Text(label),
                selected: _view == view,
                onSelected: (_) => setState(() => _view = view),
              ),
          ]),
          const SizedBox(height: 14),
          switch (_view) {
            _View.drives => Column(children: [for (final d in status.disks) _DiskCard(d)]),
            _View.type => _Totals([
                for (final t in usage?.byType ?? const <StorageTotal>[])
                  (t.label == 'other' ? 'Other' : _typeNames[t.label] ?? t.label, t)
              ], 'Space used on the drives. A file shared by two people is counted once.'),
            _View.member => _Totals(
                [for (final t in usage?.byMember ?? const <StorageTotal>[]) (t.label, t)],
                'What each person has uploaded, including private items.'),
            _View.files => _FileList(api: widget.api, disks: [for (final d in status.disks) d.id]),
          },
        ]);
      },
    );
  }
}

class _Notice extends StatelessWidget {
  final StorageStatus status;
  const _Notice(this.status);

  @override
  Widget build(BuildContext context) {
    final offline = status.status == 'offline';
    final missing = [for (final d in status.disks) if (!d.online) d.id].join(', ');
    final color = offline ? context.colors.danger : context.colors.warning;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Card(
        child: ListTile(
          leading: Icon(Icons.warning_amber_rounded, color: color),
          title: Text(offline ? 'Storage offline' : '$missing is missing',
              style: TextStyle(color: color, fontWeight: FontWeight.w700)),
          subtitle: Text(offline
              ? 'Uploads are paused. Nothing is written to the internal disk.'
              : 'Uploads continue. Files on a missing drive are unavailable until it is reconnected.'),
        ),
      ),
    );
  }
}

class _PoolCard extends StatelessWidget {
  final StorageStatus status;
  const _PoolCard(this.status);

  @override
  Widget build(BuildContext context) {
    final offline = status.status == 'offline';
    final (badge, color) = switch (status.status) {
      'offline' => ('Offline', context.colors.danger),
      'degraded' => ('Degraded', context.colors.warning),
      _ => ('Healthy', context.colors.success),
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Text(
                offline
                    ? 'Unavailable'
                    : '${formatBytes(status.usedBytes)} of ${formatBytes(status.totalBytes)} used',
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
            ),
            Text(badge, style: TextStyle(color: color, fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 10),
          LinearProgressIndicator(
            value: offline || status.totalBytes == 0 ? 0 : status.usedBytes / status.totalBytes,
            semanticsLabel: 'Share of pool used',
          ),
        ]),
      ),
    );
  }
}

class _DiskCard extends StatelessWidget {
  final StorageDisk disk;
  const _DiskCard(this.disk);

  @override
  Widget build(BuildContext context) {
    final total = disk.totalBytes ?? 0;
    final used = disk.usedBytes ?? 0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Text(total == 0 ? disk.id : '${disk.id} · ${formatBytes(total)}',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              Text(disk.online ? 'Online' : 'Missing',
                  style: TextStyle(
                      color: disk.online ? context.colors.success : context.colors.danger,
                      fontWeight: FontWeight.w600)),
            ]),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: total == 0 ? 0 : used / total),
            const SizedBox(height: 6),
            Text(
                !disk.online
                    ? 'Not connected'
                    : disk.totalBytes == null
                        ? 'Size unavailable'
                        : '${formatBytes(used)} used · ${formatBytes(total - used)} free',
                style: context.caption),
          ]),
        ),
      ),
    );
  }
}

class _Totals extends StatelessWidget {
  final List<(String, StorageTotal)> rows;
  final String note;
  const _Totals(this.rows, this.note);

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) return Text('Nothing stored yet.', style: context.caption);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      GroupCard(children: [
        for (final (name, total) in rows)
          ListTile(
            title: Text(name),
            subtitle: Text(name == 'Other'
                ? 'Thumbnails, partial uploads, deleted files'
                : _files(total.count)),
            trailing: Text(formatBytes(total.bytes)),
          ),
      ]),
      const SizedBox(height: 8),
      Text(note, style: context.caption),
    ]);
  }
}

class _FileList extends StatefulWidget {
  final ApiClient api;
  final List<String> disks;
  const _FileList({required this.api, required this.disks});

  @override
  State<_FileList> createState() => _FileListState();
}

class _FileListState extends State<_FileList> {
  final _items = <StorageFile>[];
  String? _disk;
  String? _type;
  String? _cursor;
  String? _error;
  bool _loading = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  Future<void> _load({bool reset = false}) async {
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
      if (reset) {
        _items.clear();
        _cursor = null;
      }
    });
    try {
      final page = await widget.api.getStorageFiles(disk: _disk, type: _type, cursor: _cursor);
      if (!mounted || request != _request) return;
      setState(() {
        _items.addAll(page.items);
        _cursor = page.nextCursor;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = friendlyError(e);
        _loading = false;
      });
    }
  }

  Future<void> _open(StorageFile f) async {
    try {
      final item = await widget.api.getMediaItem(f.id);
      if (!mounted) return;
      await showMediaDetail(context, widget.api, item, onChanged: (updated) {
        if (updated == null) _load(reset: true);
      });
    } catch (e) {
      if (mounted) showSnack(context, friendlyError(e));
    }
  }

  Widget _chips(String all, Map<String, String> options, String? selected, void Function(String?) pick) =>
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final (value, label) in [(null, all), ...options.entries.map((e) => (e.key, e.value))])
          FilterChip(
            label: Text(label),
            selected: selected == value,
            onSelected: (_) {
              pick(value);
              _load(reset: true);
            },
          ),
      ]);

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _chips('All drives', {for (final d in widget.disks) d: d}, _disk, (v) => _disk = v),
      const SizedBox(height: 8),
      _chips('All types', _typeNames, _type, (v) => _type = v),
      const SizedBox(height: 12),
      if (_items.isNotEmpty)
        GroupCard(children: [
          for (final f in _items)
            ListTile(
              leading: Icon(_typeIcons[f.type] ?? Icons.insert_drive_file_outlined),
              title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text([
                if (f.ownerName != null) f.ownerName!,
                f.diskId ?? 'drive not connected',
              ].join(' · ')),
              trailing: Text(formatBytes(f.sizeBytes)),
              onTap: f.type == 'photo' || f.type == 'video' ? () => _open(f) : null,
            ),
        ]),
      if (_error != null) ...[
        Text(_error!, style: TextStyle(color: context.colors.danger)),
        TextButton(onPressed: () => _load(reset: _items.isEmpty), child: const Text('Try again')),
      ] else if (_loading)
        const Center(child: Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator()))
      else if (_cursor != null)
        Center(child: TextButton(onPressed: _load, child: const Text('Load more')))
      else if (_items.isEmpty)
        Text('No files to show.', style: context.caption),
    ]);
  }
}
