import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/media_cache.dart';
import '../src/models_media.dart';
import '../src/play_video.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

/// What the viewer pages through. The gallery keeps loading more behind it.
abstract class MediaSource {
  List<MediaItem> get items;
  Future<void> loadMore();

  /// An item changed, or was deleted when [updated] is null.
  void replace(String id, MediaItem? updated);
}

class _SingleItem extends MediaSource {
  _SingleItem(MediaItem item, this.onChanged) : items = [item];
  final void Function(MediaItem?) onChanged;

  @override
  final List<MediaItem> items;

  @override
  Future<void> loadMore() async {}

  @override
  void replace(String id, MediaItem? updated) {
    if (updated == null) {
      items.clear();
    } else {
      items[0] = updated;
    }
    onChanged(updated);
  }
}

/// Opens one photo or video, outside the gallery (the storage file list).
Future<void> showMediaDetail(
  BuildContext context,
  ApiClient api,
  MediaItem item, {
  void Function(MediaItem?)? onChanged,
}) => openMediaViewer(
  context,
  api: api,
  cache: MediaCache(api),
  source: _SingleItem(item, onChanged ?? (_) {}),
  index: 0,
);

/// Full-screen viewer: swipe or arrow keys to move, pinch or double-tap to
/// zoom, tap to hide the controls.
Future<void> openMediaViewer(
  BuildContext context, {
  required ApiClient api,
  required MediaCache cache,
  required MediaSource source,
  required int index,
  bool Function(MediaItem)? onThisDevice,
}) => Navigator.of(context, rootNavigator: true).push(
  PageRouteBuilder<void>(
    transitionDuration: const Duration(milliseconds: 220),
    reverseTransitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (_, _, _) => Theme(
      // Photos read best on black, whatever the app theme is.
      data: buildHomeOpsTheme(Brightness.dark)
          .copyWith(scaffoldBackgroundColor: Colors.black),
      child: _Viewer(
        api: api,
        cache: cache,
        source: source,
        index: index,
        onThisDevice: onThisDevice,
      ),
    ),
    transitionsBuilder: (_, animation, _, child) =>
        FadeTransition(opacity: animation, child: child),
  ),
);

/// Formats no Flutter platform can draw; downloading them would be wasted.
bool _isRaw(MediaItem m) =>
    RegExp(r'x-adobe-dng|x-canon|x-nikon|x-sony|tiff').hasMatch(m.mime);

bool _isMine(ApiClient api, MediaItem m) =>
    m.isPrivate || m.ownerId == api.userId;

/// Most a browser or phone can be asked to hold in memory to save a file.
const _maxBufferedSave = 200 * 1024 * 1024;

const _panelBreakpoint = 900.0;

class _Viewer extends StatefulWidget {
  final ApiClient api;
  final MediaCache cache;
  final MediaSource source;
  final int index;
  final bool Function(MediaItem)? onThisDevice;
  const _Viewer({
    required this.api,
    required this.cache,
    required this.source,
    required this.index,
    this.onThisDevice,
  });

  @override
  State<_Viewer> createState() => _ViewerState();
}

class _ViewerState extends State<_Viewer> {
  late int _index = widget.index;
  late final _pages = PageController(initialPage: widget.index);
  bool _chrome = true;
  bool _zoomed = false;
  bool _info = false;
  bool _busy = false;

  /// Bytes received while a video downloads; null when none is.
  int? _videoBytes;
  String? _videoId;

  List<MediaItem> get _items => widget.source.items;
  MediaItem get _item => _items[_index];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _neighbours());
  }

  @override
  void dispose() {
    _videoId = null; // stops a download in progress
    _pages.dispose();
    super.dispose();
  }

  /// Fetches the photos either side so a swipe is instant, and the next page of
  /// the library when the end is near.
  Future<void> _neighbours() async {
    for (final i in [_index + 1, _index - 1]) {
      if (i < 0 || i >= _items.length) continue;
      final m = _items[i];
      if (!m.isVideo && !_isRaw(m)) widget.cache.original(m.id).ignore();
    }
    if (_index >= _items.length - 4) {
      await widget.source.loadMore();
      if (mounted) setState(() {});
    }
  }

  void _onPage(int i) {
    setState(() {
      _index = i;
      _zoomed = false;
      _videoId = null;
      _videoBytes = null;
    });
    _neighbours();
  }

  void _step(int by) {
    final to = _index + by;
    if (to < 0 || to >= _items.length) return;
    _pages.animateToPage(
      to,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  Future<void> _toggle() async {
    final m = _item;
    setState(() => _busy = true);
    try {
      final updated = await widget.api.setMediaVisibility(
        m.id,
        m.isPrivate ? 'shared' : 'private',
      );
      widget.source.replace(m.id, updated);
      if (mounted) {
        showSnack(
          context,
          updated.isPrivate
              ? 'Only you can see this now'
              : 'Shared with your household',
        );
      }
    } catch (e) {
      if (mounted) showSnack(context, friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final m = _item;
    final ok = await confirmDialog(
      context,
      title: 'Delete from home server?',
      message: 'This removes it from the shared library for everyone. Copies on phones are not touched.',
      actionLabel: 'Delete',
      destructive: true,
    );
    if (!ok || !mounted) return;
    try {
      await widget.api.deleteMedia(m.id);
      widget.source.replace(m.id, null);
      if (!mounted) return;
      if (_items.isEmpty) {
        Navigator.pop(context);
        return;
      }
      // The next photo slides into this place; at the end, step back.
      final next = math.min(_index, _items.length - 1);
      setState(() {
        _index = next;
        _zoomed = false;
      });
      if (_pages.hasClients) _pages.jumpToPage(next);
      _neighbours();
    } catch (e) {
      if (mounted) showSnack(context, friendlyError(e));
    }
  }

  Future<void> _save() async {
    final m = _item;
    setState(() => _busy = true);
    try {
      final Uri? saved;
      if (FilePicker.supportsSaveFileFromStream) {
        saved = await FilePicker.saveFileFromStream(
          fileName: m.filename,
          mimeType: m.mime,
          data: widget.api.streamMediaFile(m.id),
        );
      } else if (m.sizeBytes <= _maxBufferedSave) {
        saved = await FilePicker.saveFile(
          fileName: m.filename,
          mimeType: m.mime,
          bytes: m.isVideo
              ? await widget.api.getMediaBytes(m.id)
              : await widget.cache.original(m.id),
        );
      } else {
        if (mounted) {
          showSnack(
            context,
            'Too large to save here. Use the desktop app for this file.',
          );
        }
        return;
      }
      if (saved != null && mounted) showSnack(context, 'Saved ${m.filename}');
    } catch (e) {
      if (mounted) showSnack(context, 'Could not save. ${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _play() async {
    final m = _item;
    _videoId = m.id;
    setState(() => _videoBytes = 0);
    var shown = 0;
    String? problem;
    try {
      problem = await playVideo(widget.api, m, (received) {
        if (!mounted || _videoId != m.id) return false;
        // Redraw once per percent, not once per network packet.
        if (received - shown > m.sizeBytes / 100) {
          shown = received;
          setState(() => _videoBytes = received);
        }
        return true;
      });
    } catch (e) {
      problem = 'Could not play. ${friendlyError(e)}';
    }
    if (!mounted || _videoId != m.id) return;
    setState(() => _videoBytes = null);
    if (problem != null) showSnack(context, problem);
  }

  void _openInfo(bool wide) {
    if (wide) {
      setState(() => _info = !_info);
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) =>
          SafeArea(child: SingleChildScrollView(child: _details(_item))),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_items.isEmpty) return const Scaffold();
    final wide = MediaQuery.sizeOf(context).width >= _panelBreakpoint;
    final stage = Stack(
      children: [
        PageView.builder(
          controller: _pages,
          // While zoomed a drag moves the photo, not the page.
          physics: _zoomed
              ? const NeverScrollableScrollPhysics()
              : const PageScrollPhysics(),
          onPageChanged: _onPage,
          itemCount: _items.length,
          itemBuilder: (_, i) => _Page(
            key: ValueKey(_items[i].id),
            cache: widget.cache,
            item: _items[i],
            onTap: () => setState(() => _chrome = !_chrome),
            onZoom: (z) {
              if (z != _zoomed) setState(() => _zoomed = z);
            },
            onPlay: canPlayVideo ? _play : null,
            videoProgress: _items[i].id == _videoId && _videoBytes != null
                ? _videoBytes! / math.max(1, _items[i].sizeBytes)
                : null,
          ),
        ),
        if (wide && _chrome) ...[
          if (_index > 0) _arrow(Alignment.centerLeft, -1),
          if (_index < _items.length - 1) _arrow(Alignment.centerRight, 1),
        ],
        _bar(top: true, child: _topBar(_item)),
        _bar(top: false, child: _bottomBar(_item, wide)),
      ],
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _step(-1),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () => _step(1),
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.maybePop(context),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            body: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: stage),
                if (wide && _info)
                  Material(
                    color: Theme.of(context).colorScheme.surface,
                    child: SizedBox(
                      width: 320,
                      child: SafeArea(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.only(top: 16),
                          child: _details(_item),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _arrow(Alignment side, int by) => Align(
    alignment: side,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: IconButton.filled(
        tooltip: by < 0 ? 'Previous' : 'Next',
        style: IconButton.styleFrom(
          backgroundColor: Colors.black54,
          foregroundColor: Colors.white,
        ),
        onPressed: () => _step(by),
        icon: Icon(by < 0 ? Icons.chevron_left : Icons.chevron_right),
      ),
    ),
  );

  /// A control strip over the photo that fades away on tap.
  Widget _bar({required bool top, required Widget child}) => Positioned(
    left: 0,
    right: 0,
    top: top ? 0 : null,
    bottom: top ? null : 0,
    child: IgnorePointer(
      ignoring: !_chrome,
      child: AnimatedOpacity(
        opacity: _chrome ? 1 : 0,
        duration: const Duration(milliseconds: 160),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: top ? Alignment.topCenter : Alignment.bottomCenter,
              end: top ? Alignment.bottomCenter : Alignment.topCenter,
              colors: const [Color(0xB3000000), Color(0x00000000)],
            ),
          ),
          child: SafeArea(top: top, bottom: !top, child: child),
        ),
      ),
    ),
  );

  Widget _topBar(MediaItem m) {
    final taken = m.takenAt.toLocal();
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 16, 24),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Close',
            color: Colors.white,
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.arrow_back),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  formatDate(taken),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  formatTime(taken),
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ],
            ),
          ),
          if (_items.length > 1)
            Text(
              '${_index + 1} of ${_items.length}',
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
        ],
      ),
    );
  }

  Widget _bottomBar(MediaItem m, bool wide) {
    Widget action(
      IconData icon,
      String label,
      VoidCallback? onPressed, {
      Key? key,
    }) => Expanded(
      child: TextButton(
        key: key,
        style: TextButton.styleFrom(
          foregroundColor: Colors.white,
          disabledForegroundColor: Colors.white38,
          padding: const EdgeInsets.symmetric(vertical: 10),
        ),
        onPressed: onPressed,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 22),
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12),
            ),
          ],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 24, 8, 8),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Row(
            children: [
              action(Icons.info_outline, 'Info', () => _openInfo(wide)),
              action(
                Icons.file_download_outlined,
                'Save',
                _busy ? null : _save,
              ),
              if (_isMine(widget.api, m)) ...[
                action(
                  m.isPrivate ? Icons.lock_open : Icons.lock_outline,
                  m.isPrivate ? 'Make shared' : 'Make private',
                  _busy ? null : _toggle,
                  key: const ValueKey('toggle-private'),
                ),
                action(Icons.delete_outline, 'Delete', _busy ? null : _delete),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _details(MediaItem m) {
    final taken = m.takenAt.toLocal();
    Widget row(IconData icon, String title, String? detail) => ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: detail == null ? null : Text(detail),
    );
    final type = m.mime.split('/').last.replaceAll('x-', '').toUpperCase();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            'Details',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
        ),
        row(Icons.event_outlined, formatDate(taken), formatTime(taken)),
        row(
          m.isVideo ? Icons.videocam_outlined : Icons.image_outlined,
          m.filename,
          '${formatBytes(m.sizeBytes)} · $type',
        ),
        if (m.folder != null) row(Icons.folder_outlined, m.folder!, 'Folder'),
        if (m.ownerName != null)
          row(Icons.person_outline, m.ownerName!, 'Backed up by'),
        row(
          m.isPrivate ? Icons.visibility_off_outlined : Icons.group_outlined,
          m.isPrivate ? 'Private' : 'Shared',
          m.isPrivate
              ? 'Only you can see this'
              : 'Everyone in your household can see this',
        ),
        if (widget.onThisDevice?.call(m) ?? false)
          row(Icons.smartphone, 'Also on this device', null),
        const SizedBox(height: 16),
      ],
    );
  }
}

/// One photo or video. The thumbnail shows at once; the original replaces it.
class _Page extends StatefulWidget {
  final MediaCache cache;
  final MediaItem item;
  final VoidCallback onTap;
  final void Function(bool) onZoom;
  final VoidCallback? onPlay;
  final double? videoProgress;
  const _Page({
    super.key,
    required this.cache,
    required this.item,
    required this.onTap,
    required this.onZoom,
    this.onPlay,
    this.videoProgress,
  });

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> with SingleTickerProviderStateMixin {
  final _view = TransformationController();
  late final _zoom = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  );
  Animation<Matrix4>? _tween;
  Offset _tapAt = Offset.zero;
  bool _zoomed = false;

  /// The original arrived but this device cannot draw it (HEIC, mostly).
  bool _undecodable = false;

  late Future<Uint8List>? _thumb = widget.item.isVideo
      ? null
      : widget.cache.thumb(widget.item.id);
  late Future<Uint8List>? _original = _load();

  Future<Uint8List>? _load() => widget.item.isVideo || _isRaw(widget.item)
      ? null
      : widget.cache.original(widget.item.id);

  @override
  void initState() {
    super.initState();
    _view.addListener(() {
      final zoomed = _view.value.getMaxScaleOnAxis() > 1.01;
      if (zoomed == _zoomed) return;
      setState(() => _zoomed = zoomed);
      widget.onZoom(zoomed);
    });
    _zoom.addListener(() => _view.value = _tween!.value);
  }

  @override
  void dispose() {
    _zoom.dispose();
    _view.dispose();
    super.dispose();
  }

  void _markUndecodable() {
    if (_undecodable) return;
    // Called while building, so the change waits for the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _undecodable = true);
    });
  }

  void _doubleTap() {
    const scale = 2.5;
    final end = _zoomed
        ? Matrix4.identity()
        // Keep the tapped point under the finger.
        : (Matrix4.identity()
            ..translateByDouble(
              -_tapAt.dx * (scale - 1),
              -_tapAt.dy * (scale - 1),
              0,
              1,
            )
            ..scaleByDouble(scale, scale, 1, 1));
    _tween = Matrix4Tween(
      begin: _view.value,
      end: end,
    ).animate(CurvedAnimation(parent: _zoom, curve: Curves.easeOut));
    _zoom.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.item.isVideo) return _video();
    final size = MediaQuery.sizeOf(context);
    // Enough pixels to zoom into, without decoding a 50 MP photo whole.
    final cap =
        (size.longestSide * MediaQuery.devicePixelRatioOf(context) * 1.5)
            .clamp(1600, 4096)
            .round();
    return FutureBuilder<Uint8List>(
      future: _original,
      builder: (_, full) => Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onDoubleTapDown: (d) => _tapAt = d.localPosition,
            onDoubleTap: _doubleTap,
            child: InteractiveViewer(
              transformationController: _view,
              panEnabled: _zoomed,
              minScale: 1,
              maxScale: 6,
              child: Hero(
                tag: 'media-${widget.item.id}',
                child: SizedBox.expand(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _preview(
                        full.hasError || _original == null || _undecodable,
                      ),
                      if (full.hasData)
                        Image(
                          image: ResizeImage(
                            MemoryImage(full.data!),
                            width: cap,
                            height: cap,
                            policy: ResizeImagePolicy.fit,
                          ),
                          fit: BoxFit.contain,
                          filterQuality: FilterQuality.medium,
                          gaplessPlayback: true,
                          semanticLabel: widget.item.filename,
                          errorBuilder: (_, _, _) {
                            _markUndecodable();
                            return const SizedBox.shrink();
                          },
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          // Outside the zoom and double-tap area, so it answers at once.
          if (full.hasError && full.connectionState == ConnectionState.done)
            _retry(full.error!),
        ],
      ),
    );
  }

  /// The thumbnail while the original loads, or a file card when there is
  /// nothing that can be drawn.
  Widget _preview(bool noOriginal) => FutureBuilder<Uint8List>(
    future: _thumb,
    builder: (_, thumb) {
      if (thumb.hasData) {
        return Image.memory(
          thumb.data!,
          fit: BoxFit.contain,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _fileCard(),
        );
      }
      if (thumb.hasError && noOriginal) return _fileCard();
      return const Center(child: CircularProgressIndicator());
    },
  );

  Widget _retry(Object error) => Align(
    alignment: const Alignment(0, 0.5),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
          child: Text(
            'Full photo not loaded. ${friendlyError(error)}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
        ),
        FilledButton.icon(
          onPressed: () => setState(() {
            _thumb = widget.cache.thumb(widget.item.id);
            _original = _load();
          }),
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('Retry'),
        ),
      ],
    ),
  );

  Widget _fileCard() => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(
          Icons.insert_drive_file_outlined,
          size: 56,
          color: Colors.white54,
        ),
        const SizedBox(height: 12),
        Text(
          widget.item.filename,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white, fontSize: 15),
        ),
        const SizedBox(height: 4),
        const Text(
          'No preview for this file type. Save it to open it.',
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.white60, fontSize: 13),
        ),
      ],
    ),
  );

  Widget _video() {
    final progress = widget.videoProgress;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (progress != null) ...[
                CircularProgressIndicator(
                  value: progress.clamp(0, 1).toDouble(),
                  color: Colors.white,
                ),
                const SizedBox(height: 16),
                Text(
                  'Getting video… ${(progress * 100).clamp(0, 100).round()}%',
                  style: const TextStyle(color: Colors.white),
                ),
              ] else ...[
                if (widget.onPlay != null)
                  IconButton.filled(
                    tooltip: 'Play video',
                    iconSize: 48,
                    padding: const EdgeInsets.all(16),
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.white24,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: widget.onPlay,
                    icon: const Icon(Icons.play_arrow_rounded),
                  )
                else
                  const Icon(
                    Icons.videocam_outlined,
                    size: 56,
                    color: Colors.white54,
                  ),
                const SizedBox(height: 16),
                Text(
                  widget.item.filename,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 15),
                ),
                const SizedBox(height: 4),
                Text(
                  widget.onPlay != null
                      ? '${formatBytes(widget.item.sizeBytes)} · opens in your video player'
                      : '${formatBytes(widget.item.sizeBytes)} · save it to watch in the browser app',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white60, fontSize: 13),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
