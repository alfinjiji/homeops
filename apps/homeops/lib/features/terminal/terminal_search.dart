import 'package:flutter/widgets.dart';
import 'package:xterm/xterm.dart';

import 'pane_session.dart';

/// Find in a pane's scrollback. Scans the buffer's text (case-insensitive),
/// highlights every hit, and scrolls to the current one.
class PaneSearch extends ChangeNotifier {
  PaneSearch(this.pane, {required this.hitColor, required this.currentColor});

  final PaneSession pane;
  final Color hitColor, currentColor;

  static const maxHits = 500;

  String query = '';
  var current = -1;
  final _hits = <({int row, int col, int len})>[];
  final _marks = <TerminalHighlight>[];

  int get count => _hits.length;

  void setQuery(String q) {
    query = q;
    _scan();
    if (_hits.isNotEmpty) {
      // Start from the newest match, nearest the prompt.
      current = _hits.length - 1;
      _paint();
      _reveal();
    } else {
      current = -1;
      _paint();
    }
    notifyListeners();
  }

  void next() => _move(1);
  void previous() => _move(-1);

  void _move(int delta) {
    if (_hits.isEmpty) return;
    current = (current + delta) % _hits.length;
    if (current < 0) current += _hits.length;
    _paint();
    _reveal();
    notifyListeners();
  }

  void _scan() {
    _hits.clear();
    final q = query.toLowerCase();
    if (q.isEmpty) return;
    final lines = pane.terminal.buffer.lines;
    for (var y = 0; y < lines.length && _hits.length < maxHits; y++) {
      final text = lines[y].getText().toLowerCase();
      var from = 0;
      while (_hits.length < maxHits) {
        final i = text.indexOf(q, from);
        if (i < 0) break;
        _hits.add((row: y, col: i, len: q.length));
        from = i + q.length;
      }
    }
  }

  void _clearMarks() {
    for (final m in _marks) {
      m.dispose();
    }
    _marks.clear();
  }

  void _paint() {
    _clearMarks();
    final buffer = pane.terminal.buffer;
    for (var i = 0; i < _hits.length; i++) {
      final h = _hits[i];
      if (h.row >= buffer.lines.length) continue;
      _marks.add(
        pane.controller.highlight(
          p1: buffer.createAnchor(h.col, h.row),
          p2: buffer.createAnchor(h.col + h.len, h.row),
          color: i == current ? currentColor : hitColor,
        ),
      );
    }
  }

  void _reveal() {
    if (current < 0) return;
    final s = pane.scroll;
    if (!s.hasClients) return;
    final pos = s.position;
    final total = pane.terminal.buffer.lines.length;
    if (total == 0) return;
    final content = pos.maxScrollExtent + pos.viewportDimension;
    final y = _hits[current].row / total * content;
    final target = (y - pos.viewportDimension / 2).clamp(
      0.0,
      pos.maxScrollExtent,
    );
    s.jumpTo(target);
  }

  @override
  void dispose() {
    _clearMarks();
    super.dispose();
  }
}
