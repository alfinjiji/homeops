import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'widgets.dart';

/// What a [LiveBuilder] child knows about the data it is showing.
class LiveState {
  /// When the data on screen was fetched.
  final DateTime updatedAt;

  /// The latest refresh failed; the data shown is the last that arrived.
  final Object? error;

  /// Fetches again now.
  final Future<void> Function() refresh;

  const LiveState(this.updatedAt, this.error, this.refresh);
}

/// Loads data and keeps it current. Only the first load shows a placeholder:
/// later refreshes replace the numbers in place, so the page never flashes or
/// loses its scroll position. Polling stops while the app is in the background.
class LiveBuilder<T> extends StatefulWidget {
  final Future<T> Function() load;
  final Duration interval;
  final Widget Function(BuildContext context, T data, LiveState live) builder;

  const LiveBuilder({
    super.key,
    required this.load,
    required this.interval,
    required this.builder,
  });

  @override
  State<LiveBuilder<T>> createState() => _LiveBuilderState<T>();
}

class _LiveBuilderState<T> extends State<LiveBuilder<T>>
    with WidgetsBindingObserver {
  T? _data;
  Object? _error;
  DateTime _updatedAt = DateTime.now();
  Timer? _timer;
  bool _loading = false;
  bool _again = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
    _start();
  }

  void _start() {
    _timer?.cancel();
    _timer = Timer.periodic(widget.interval, (_) {
      if (!_loading) _refresh();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
      _start();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _timer?.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    // A refresh asked for while one is running runs right after it, so a
    // change the user just made is never missed.
    if (_loading) {
      _again = true;
      return;
    }
    _loading = true;
    try {
      do {
        _again = false;
        try {
          final data = await widget.load();
          if (!mounted) return;
          setState(() {
            _data = data;
            _error = null;
            _updatedAt = DateTime.now();
          });
        } catch (e) {
          if (!mounted) return;
          setState(() => _error = e);
        }
      } while (_again);
    } finally {
      _loading = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    if (data == null) {
      final error = _error;
      if (error != null) {
        return ErrorState(message: friendlyError(error), onRetry: _refresh);
      }
      return const LoadingList();
    }
    return RefreshIndicator(
      onRefresh: _refresh,
      child: widget.builder(context, data, LiveState(_updatedAt, _error, _refresh)),
    );
  }
}
