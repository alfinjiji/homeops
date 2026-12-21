
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models_media.dart';
import '../src/sync/sync_controller.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

/// Shared household library. Private items show a lock and are only ever
/// returned by the server to their owner.
class GalleryScreen extends StatefulWidget {
  final ApiClient api;
  final SyncController sync;
  final VoidCallback onOpenSync;
  const GalleryScreen({super.key, required this.api, required this.sync, required this.onOpenSync});

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  final List<MediaItem> _items = [];
  final _thumbs = <String, Future<Uint8List>>{};
  String? _cursor;
  String? _folder;
  MediaSummary? _summary;
  bool _loading = true;
  bool _more = false;
  Object? _error;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 600) _loadMore();
    });
    _reload();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await Future.wait<dynamic>([
        widget.api.getMediaPage(folder: _folder),
        widget.api.getMediaSummary(),
      ]);
      if (!mounted) return;
      final page = r[0] as MediaPage;
      setState(() {
        _items
          ..clear()
          ..addAll(page.items);
        _cursor = page.nextCursor;
        _summary = r[1] as MediaSummary;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_cursor == null || _more) return;
    _more = true;
    try {
      final page = await widget.api.getMediaPage(cursor: _cursor, folder: _folder);
      if (!mounted) return;
      setState(() {
        _items.addAll(page.items);
        _cursor = page.nextCursor;
      });
    } catch (_) {
      // keep what we have; pull to refresh retries
    } finally {
      _more = false;
    }
  }

  Future<Uint8List> _thumb(MediaItem m) => _thumbs.putIfAbsent(m.id, () => widget.api.getMediaBytes(m.id, thumb: true));

  /// Backed up from *this* device, as far as we know.
  bool _onThisDevice(MediaItem m) => m.sha256 != null && widget.sync.store.uploaded.containsValue(m.sha256);

  @override
  Widget build(BuildContext context) {
    if (_loading) return const LoadingList();
    if (_error != null) return ErrorState(message: friendlyError(_error), onRetry: _reload);
    final folders = _summary?.folders ?? const [];
    final header = <Widget>[
      PageHeader(
        title: 'Gallery',
        subtitle: _summary == null
            ? null
            : '${_summary!.count} items · ${formatBytes(_summary!.sizeBytes)} on your home server',
        actions: [
          if (!kIsWeb)
            IconButton.outlined(onPressed: widget.onOpenSync, tooltip: 'Sync settings', icon: const Icon(Icons.cloud_sync_outlined)),
        ],
      ),
      if (folders.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            ChoiceChip(
              label: const Text('All'),
              selected: _folder == null,
              onSelected: (_) {
                _folder = null;
                _reload();
              },
            ),
            for (final f in folders)
              ChoiceChip(
                label: Text('${f.folder} · ${f.count}'),
                selected: _folder == f.folder,
                onSelected: (_) {
                  _folder = f.folder;
                  _reload();
                },
              ),
          ]),
        ),
      const SizedBox(height: 12),
    ];
    if (_items.isEmpty) {
      return Column(children: [
        PageHeaderBar(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: header)),
        Expanded(
          child: EmptyState(
            icon: Icons.photo_library_outlined,
            title: 'No photos yet',
            message: kIsWeb
                ? 'Photos and videos backed up from the Android and desktop apps appear here.'
                : 'Choose folders in Sync and your photos and videos will appear here once backed up.',
            actionLabel: kIsWeb ? null : 'Open Sync',
            onAction: kIsWeb ? null : widget.onOpenSync,
          ),
        ),
      ]);
    }
    // Group by day (items arrive newest first).
    final groups = <String, List<MediaItem>>{};
    for (final m in _items) {
      groups.putIfAbsent(formatDate(m.takenAt.toLocal()), () => []).add(m);
    }
    final cols = (MediaQuery.sizeOf(context).width / 130).floor().clamp(3, 8);
    return RefreshIndicator(
      onRefresh: _reload,
      child: CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 0), sliver: SliverList.list(children: header)),
          for (final e in groups.entries) ...[
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
              sliver: SliverToBoxAdapter(child: SectionLabel(e.key)),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  mainAxisSpacing: 4,
                  crossAxisSpacing: 4,
                ),
                itemCount: e.value.length,
                itemBuilder: (_, i) => _tile(e.value[i]),
              ),
            ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 96)),
        ],
      ),
    );
  }

  Widget _tile(MediaItem m) {
    final colors = context.colors;
    return InkWell(
      key: ValueKey('media-${m.id}'),
      onTap: () => _open(m),
      child: Stack(fit: StackFit.expand, children: [
        FutureBuilder<Uint8List>(
          future: _thumb(m),
          builder: (_, snap) {
            if (snap.hasData) return Image.memory(snap.data!, fit: BoxFit.cover, gaplessPlayback: true);
            return ColoredBox(
              color: colors.muted.withValues(alpha: 0.15),
              child: Icon(m.isVideo ? Icons.videocam_outlined : Icons.image_outlined, color: colors.muted),
            );
          },
        ),
        if (m.isVideo) const Positioned(right: 4, bottom: 4, child: Icon(Icons.play_circle_fill, color: Colors.white, size: 20)),
        if (m.isPrivate)
          const Positioned(left: 4, top: 4, child: Icon(Icons.lock, color: Colors.white, size: 16, shadows: [Shadow(blurRadius: 4)])),
        Positioned(
          right: 4,
          top: 4,
          child: Icon(
            _onThisDevice(m) ? Icons.check_circle : Icons.cloud_done_outlined,
            size: 16,
            color: Colors.white,
            shadows: const [Shadow(blurRadius: 4)],
          ),
        ),
      ]),
    );
  }

  Future<void> _open(MediaItem m) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _Detail(
        api: widget.api,
        item: m,
        mine: m.isPrivate || m.ownerId == widget.api.userId,
        onChanged: (updated) {
          setState(() {
            if (updated == null) {
              _items.removeWhere((x) => x.id == m.id);
            } else {
              final i = _items.indexWhere((x) => x.id == m.id);
              if (i >= 0) _items[i] = updated;
            }
          });
        },
      ),
    );
  }
}

/// Opens the photo/video viewer outside the gallery (the storage file list).
Future<void> showMediaDetail(BuildContext context, ApiClient api, MediaItem item,
        {void Function(MediaItem?)? onChanged}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _Detail(
        api: api,
        item: item,
        mine: item.isPrivate || item.ownerId == api.userId,
        onChanged: onChanged ?? (_) {},
      ),
    );

class _Detail extends StatefulWidget {
  final ApiClient api;
  final MediaItem item;
  final bool mine;
  final void Function(MediaItem?) onChanged;
  const _Detail({required this.api, required this.item, required this.mine, required this.onChanged});

  @override
  State<_Detail> createState() => _DetailState();
}

class _DetailState extends State<_Detail> {
  late MediaItem _item = widget.item;
  bool _busy = false;
  late final Future<Uint8List> _bytes = widget.api.getMediaBytes(_item.id, thumb: true);

  Future<void> _toggle() async {
    setState(() => _busy = true);
    try {
      final u = await widget.api.setMediaVisibility(_item.id, _item.isPrivate ? 'shared' : 'private');
      widget.onChanged(u);
      if (mounted) setState(() => _item = u);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final ok = await confirmDialog(
      context,
      title: 'Delete from home server?',
      message: 'This removes it from the shared library for everyone. Copies on phones are not touched.',
      actionLabel: 'Delete',
    );
    if (!ok || !mounted) return;
    try {
      await widget.api.deleteMedia(_item.id);
      widget.onChanged(null);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 360),
            child: Center(
              child: FutureBuilder<Uint8List>(
                future: _bytes,
                builder: (_, s) => s.hasData
                    ? Image.memory(s.data!, fit: BoxFit.contain)
                    : Icon(_item.isVideo ? Icons.videocam_outlined : Icons.image_outlined, size: 64),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(_item.filename, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
          Text(
            [
              formatDate(_item.takenAt.toLocal()),
              formatBytes(_item.sizeBytes),
              if (_item.ownerName != null) 'by ${_item.ownerName}',
              _item.isPrivate ? 'Private — only you' : 'Shared with household',
            ].join(' · '),
            style: context.caption,
          ),
          if (widget.mine) ...[
            const SizedBox(height: 12),
            Wrap(spacing: 8, children: [
              OutlinedButton.icon(
                key: const ValueKey('toggle-private'),
                onPressed: _busy ? null : _toggle,
                icon: Icon(_item.isPrivate ? Icons.lock_open : Icons.lock_outline, size: 18),
                label: Text(_item.isPrivate ? 'Make shared' : 'Make private'),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                onPressed: _busy ? null : _delete,
                icon: const Icon(Icons.delete_outline, size: 18),
                label: const Text('Delete'),
              ),
            ]),
          ],
        ]),
      ),
    );
  }
}
