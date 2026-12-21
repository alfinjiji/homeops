import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/media_cache.dart';
import '../src/models_media.dart';
import '../src/sync/sync_controller.dart';
import '../src/theme.dart';
import '../src/widgets.dart';
import 'media_viewer.dart';

enum _Show { all, photos, videos, mine }

/// Shared household library. Private items show a lock and are only ever
/// returned by the server to their owner.
class GalleryScreen extends StatefulWidget {
  final ApiClient api;
  final SyncController sync;
  final VoidCallback onOpenSync;
  const GalleryScreen({
    super.key,
    required this.api,
    required this.sync,
    required this.onOpenSync,
  });

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> implements MediaSource {
  @override
  final List<MediaItem> items = [];
  late final _cache = MediaCache(widget.api);
  final _scroll = ScrollController();

  String? _cursor;
  _Show _show = _Show.all;
  String? _folder;
  MediaSummary? _summary;

  /// First page of the current filter is on its way.
  bool _loading = true;
  Object? _error;

  /// Loading the next page, or why it failed.
  Future<void>? _more;
  Object? _moreError;

  /// Bumped on every reload, so a late reply for an old filter is dropped.
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_fill);
    _reload();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<MediaPage> _page(String? cursor) => widget.api.getMediaPage(
    cursor: cursor,
    folder: _folder,
    kind: switch (_show) {
      _Show.photos => 'photo',
      _Show.videos => 'video',
      _ => null,
    },
    mine: _show == _Show.mine,
  );

  Future<void> _reload() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      _moreError = null;
      _more = null;
    });
    try {
      final r = await Future.wait<dynamic>([
        _page(null),
        widget.api.getMediaSummary(),
      ]);
      if (!mounted || generation != _generation) return;
      final page = r[0] as MediaPage;
      setState(() {
        items
          ..clear()
          ..addAll(page.items);
        _cursor = page.nextCursor;
        _summary = r[1] as MediaSummary;
        _loading = false;
      });
      _fillAfterFrame();
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Future<void> loadMore() {
    if (_cursor == null || _loading) return Future.value();
    return _more ??= _nextPage(_generation);
  }

  Future<void> _nextPage(int generation) async {
    // Let [_more] be assigned before anything here can clear it.
    await null;
    if (!mounted) return;
    setState(() => _moreError = null);
    try {
      final page = await _page(_cursor);
      if (!mounted || generation != _generation) return;
      setState(() {
        items.addAll(page.items);
        _cursor = page.nextCursor;
        _more = null;
      });
      _fillAfterFrame();
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _moreError = e;
        _more = null;
      });
    }
  }

  /// Loads ahead when the end is close, including when a page is too short to
  /// scroll at all.
  void _fill() {
    if (_moreError == null &&
        _scroll.hasClients &&
        _scroll.position.extentAfter < 800) {
      loadMore();
    }
  }

  void _fillAfterFrame() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _fill();
  });

  @override
  void replace(String id, MediaItem? updated) {
    if (!mounted) return;
    final i = items.indexWhere((x) => x.id == id);
    if (i < 0) return;
    setState(() {
      if (updated == null) {
        items.removeAt(i);
      } else {
        items[i] = updated;
      }
    });
    // Counts in the header changed.
    widget.api.getMediaSummary().then((s) {
      if (mounted) setState(() => _summary = s);
    }, onError: (_) {});
  }

  /// Backed up from *this* device, as far as we know.
  bool _onThisDevice(MediaItem m) =>
      m.sha256 != null && widget.sync.store.uploaded.containsValue(m.sha256);

  void _open(int index) => openMediaViewer(
    context,
    api: widget.api,
    cache: _cache,
    source: this,
    index: index,
    onThisDevice: _onThisDevice,
  );

  void _pick(_Show show, String? folder) {
    _show = show;
    _folder = folder;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _reload();
  }

  bool get _filtered => _show != _Show.all || _folder != null;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= kWideBreakpoint;
        // Phones run photos edge to edge; wider windows keep a margin.
        final gutter = wide ? math.max(32.0, (box.maxWidth - 1400) / 2) : 0.0;
        final textGutter = wide ? gutter : 16.0;
        return RefreshIndicator(
          onRefresh: _reload,
          child: CustomScrollView(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.only(top: wide ? 28 : 16),
                sliver: SliverToBoxAdapter(child: _header(textGutter)),
              ),
              ..._body(box.maxWidth - gutter * 2, gutter, textGutter, wide),
            ],
          ),
        );
      },
    );
  }

  List<Widget> _body(
    double width,
    double gutter,
    double textGutter,
    bool wide,
  ) {
    final gap = wide ? 6.0 : 2.0;
    final columns = math.max(3, (width / (wide ? 180 : 125)).floor());
    final grid = SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      mainAxisSpacing: gap,
      crossAxisSpacing: gap,
    );
    SliverPadding padded(Widget sliver) => SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      sliver: sliver,
    );

    if (_error != null) {
      return [
        SliverFillRemaining(
          hasScrollBody: true,
          child: ErrorState(message: friendlyError(_error), onRetry: _reload),
        ),
      ];
    }
    if (_loading && items.isEmpty) {
      return [
        const SliverToBoxAdapter(child: SizedBox(height: 16)),
        padded(
          SliverGrid.builder(
            gridDelegate: grid,
            itemCount: columns * 4,
            itemBuilder: (context, _) => Semantics(
              label: 'Loading',
              child: ColoredBox(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
              ),
            ),
          ),
        ),
      ];
    }
    if (items.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: true,
          child: _filtered
              ? EmptyState(
                  icon: Icons.filter_alt_off_outlined,
                  title: 'Nothing here',
                  message: 'No items match this filter.',
                  actionLabel: 'Show everything',
                  onAction: () => _pick(_Show.all, null),
                )
              : EmptyState(
                  icon: Icons.photo_library_outlined,
                  title: 'No photos yet',
                  message: kIsWeb
                      ? 'Photos and videos backed up from the Android and desktop apps appear here.'
                      : 'Choose folders in Sync and your photos and videos will appear here once backed up.',
                  actionLabel: kIsWeb ? null : 'Open Sync',
                  onAction: kIsWeb ? null : widget.onOpenSync,
                ),
        ),
      ];
    }

    // Group by day (items arrive newest first).
    final now = DateTime.now();
    final days = <DateTime, List<int>>{};
    for (var i = 0; i < items.length; i++) {
      final t = items[i].takenAt.toLocal();
      days.putIfAbsent(DateTime(t.year, t.month, t.day), () => []).add(i);
    }
    return [
      for (final day in days.entries) ...[
        SliverPadding(
          padding: EdgeInsets.fromLTRB(textGutter, 20, textGutter, 8),
          sliver: SliverToBoxAdapter(
            child: Semantics(
              header: true,
              child: Text(
                dayLabel(day.key, now),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
        padded(
          SliverGrid.builder(
            gridDelegate: grid,
            itemCount: day.value.length,
            itemBuilder: (_, i) {
              final index = day.value[i];
              return _Tile(
                key: ValueKey('media-${items[index].id}'),
                item: items[index],
                cache: _cache,
                radius: wide ? 6 : 0,
                onTap: () => _open(index),
              );
            },
          ),
        ),
      ],
      SliverToBoxAdapter(child: _footer()),
    ];
  }

  Widget _footer() {
    if (_moreError != null) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Text(
              'Could not load more. ${friendlyError(_moreError)}',
              textAlign: TextAlign.center,
              style: context.caption,
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: () {
                setState(() => _moreError = null);
                loadMore();
              },
              child: const Text('Retry'),
            ),
          ],
        ),
      );
    }
    if (_cursor != null) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: BusyIndicator()),
      );
    }
    return const SizedBox(height: 96);
  }

  Widget _header(double gutter) {
    final folders = _summary?.folders ?? const [];
    Widget chip(String label, _Show show) => Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        showCheckmark: false,
        selected: _show == show,
        onSelected: (_) => _pick(show, _folder),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: PageHeader(
            title: 'Gallery',
            subtitle: _summary == null
                ? null
                : '${_summary!.count} items · ${formatBytes(_summary!.sizeBytes)} on your home server',
            actions: [
              if (!kIsWeb)
                IconButton.outlined(
                  onPressed: widget.onOpenSync,
                  tooltip: 'Sync settings',
                  icon: const Icon(Icons.cloud_sync_outlined),
                ),
            ],
          ),
        ),
        if (_summary != null && (_summary!.count > 0 || _filtered)) ...[
          const SizedBox(height: 14),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            // Padding inside, so the row scrolls right to the screen's edge.
            padding: EdgeInsets.symmetric(horizontal: gutter),
            child: Row(
              children: [
                chip('All', _Show.all),
                chip('Photos', _Show.photos),
                chip('Videos', _Show.videos),
                chip('Mine', _Show.mine),
                if (folders.isNotEmpty) _folderMenu(folders),
              ],
            ),
          ),
        ],
        // Changing a filter keeps the page in place and shows progress here.
        SizedBox(
          height: 2,
          child: _loading && items.isNotEmpty
              ? const LinearProgressIndicator()
              : null,
        ),
      ],
    );
  }

  Widget _folderMenu(List<({String folder, int count})> folders) => MenuAnchor(
    menuChildren: [
      MenuItemButton(
        onPressed: () => _pick(_show, null),
        child: const Text('All folders'),
      ),
      for (final f in folders)
        MenuItemButton(
          onPressed: () => _pick(_show, f.folder),
          trailingIcon: Text('${f.count}', style: context.caption),
          child: Text(f.folder),
        ),
    ],
    builder: (context, menu, _) => ActionChip(
      avatar: const Icon(Icons.folder_outlined, size: 18),
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_folder ?? 'All folders'),
          const Icon(Icons.arrow_drop_down, size: 18),
        ],
      ),
      backgroundColor: _folder == null
          ? null
          : Theme.of(context).colorScheme.primaryContainer,
      onPressed: () => menu.isOpen ? menu.close() : menu.open(),
    ),
  );
}

class _Tile extends StatelessWidget {
  final MediaItem item;
  final MediaCache cache;
  final double radius;
  final VoidCallback onTap;
  const _Tile({
    super.key,
    required this.item,
    required this.cache,
    required this.radius,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: [
        item.isVideo ? 'Video' : 'Photo',
        formatDate(item.takenAt.toLocal()),
        if (item.isPrivate) 'private',
      ].join(', '),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Stack(
          fit: StackFit.expand,
          children: [
            item.isVideo ? _video() : _photo(context),
            if (item.isPrivate) ...[
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomLeft,
                    end: Alignment.center,
                    colors: [Color(0x80000000), Color(0x00000000)],
                  ),
                ),
              ),
              const Positioned(
                left: 6,
                bottom: 6,
                child: Icon(Icons.lock, color: Colors.white, size: 16),
              ),
            ],
            // On top, so hover and press show over the picture.
            Material(
              type: MaterialType.transparency,
              child: InkWell(onTap: onTap),
            ),
          ],
        ),
      ),
    );
  }

  /// Videos have no poster, so they get a deliberate dark tile.
  Widget _video() => const DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF3A3F4A), Color(0xFF1C1F26)],
      ),
    ),
    child: Center(
      child: Icon(Icons.play_circle_fill, color: Colors.white, size: 36),
    ),
  );

  Widget _photo(BuildContext context) {
    final back = Theme.of(context).colorScheme.surfaceContainerHighest;
    // HEIC, RAW and the like have no thumbnail: name the type instead.
    final dot = item.filename.lastIndexOf('.');
    final noPreview = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(Icons.image_outlined, color: context.colors.muted),
        if (dot >= 0)
          Text(
            item.filename.substring(dot + 1).toUpperCase(),
            style: context.caption.copyWith(fontSize: 11),
          ),
      ],
    );
    return Hero(
      tag: 'media-${item.id}',
      child: ColoredBox(
        color: back,
        child: FutureBuilder<Uint8List>(
          future: cache.thumb(item.id),
          builder: (_, snap) {
            if (snap.hasError) return noPreview;
            if (!snap.hasData) return const SizedBox.shrink();
            return Image.memory(
              snap.data!,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => noPreview,
              frameBuilder: (_, child, frame, sync) => sync
                  ? child
                  : AnimatedOpacity(
                      opacity: frame == null ? 0 : 1,
                      duration: const Duration(milliseconds: 200),
                      child: child,
                    ),
            );
          },
        ),
      ),
    );
  }
}
