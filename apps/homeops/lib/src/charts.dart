import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// A line showing how a reading moved, scaled to its own range.
class SparkPainter extends CustomPainter {
  final List<double> values;
  final Color color;

  /// The smallest range worth drawing, so tiny wobbles do not look like spikes.
  final double minSpan;
  SparkPainter(this.values, this.color, {this.minSpan = 0});

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) {
      // No history yet: a dashed baseline, so the space does not look broken.
      final dash = Paint()
        ..color = color.withValues(alpha: 0.35)
        ..strokeWidth = 2;
      for (var x = 0.0; x < size.width; x += 10) {
        canvas.drawLine(Offset(x, size.height - 1),
            Offset((x + 4).clamp(0, size.width), size.height - 1), dash);
      }
      return;
    }
    var lo = values.reduce((a, b) => a < b ? a : b);
    var hi = values.reduce((a, b) => a > b ? a : b);
    if (hi - lo < minSpan) {
      final mid = (hi + lo) / 2;
      lo = mid - minSpan / 2;
      if (lo < 0) lo = 0;
      hi = lo + minSpan;
    }
    final span = hi - lo == 0 ? 1.0 : hi - lo;
    final line = Path();
    for (var i = 0; i < values.length; i++) {
      final x = size.width * i / (values.length - 1);
      final y = size.height - 1 - (values[i] - lo) / span * (size.height - 2);
      i == 0 ? line.moveTo(x, y) : line.lineTo(x, y);
    }
    final fill = Path.from(line)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(fill, Paint()..color = color.withValues(alpha: 0.10));
    canvas.drawPath(
      line,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(SparkPainter old) =>
      old.values != values || old.color != color;
}

class Bar {
  final String label;
  final double value;

  /// Drawn faintly behind the bar, such as a month-end projection.
  final double? ghost;
  final bool faded;
  const Bar(this.label, this.value, {this.ghost, this.faded = false});
}

/// Monthly bars with a value scale, so heights can be read as amounts.
class BarChart extends StatelessWidget {
  final List<Bar> bars;
  final String Function(double) format;
  final double? limit;
  const BarChart({
    super.key,
    required this.bars,
    required this.format,
    this.limit,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: [for (final b in bars) '${b.label}: ${format(b.value)}'].join(', '),
      child: SizedBox(
        height: 180,
        width: double.infinity,
        child: CustomPaint(
          painter: _BarPainter(
            bars,
            format,
            limit,
            kLink,
            context.colors.muted,
            context.colors.danger,
            Theme.of(context).colorScheme.outlineVariant,
            DefaultTextStyle.of(context).style.fontFamily,
          ),
        ),
      ),
    );
  }
}

/// The next round number at or above [v], so the scale reads 0, 600, 1,200
/// and not 0, 583.64, 1,167.27.
double niceCeiling(double v) {
  var unit = 1.0;
  while (unit * 10 <= v) {
    unit *= 10;
  }
  while (unit > v) {
    unit /= 10;
  }
  for (final step in const [1.0, 1.2, 1.6, 2.0, 3.0, 4.0, 5.0, 6.0, 8.0, 10.0]) {
    if (step * unit >= v * 0.999999) return step * unit;
  }
  return 10 * unit;
}

class _BarPainter extends CustomPainter {
  final List<Bar> bars;
  final String Function(double) format;
  final double? limit;
  final Color bar, muted, danger, grid;
  final String? font;
  _BarPainter(this.bars, this.format, this.limit, this.bar, this.muted,
      this.danger, this.grid, this.font);

  TextPainter _text(String s) => TextPainter(
        text: TextSpan(
            text: s,
            style: TextStyle(fontSize: 11, color: muted, fontFamily: font)),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();

  @override
  void paint(Canvas canvas, Size size) {
    if (bars.isEmpty) return;
    var top = limit ?? 0;
    for (final b in bars) {
      if (b.value > top) top = b.value;
      if ((b.ghost ?? 0) > top) top = b.ghost!;
    }
    final empty = top <= 0;
    top = empty ? 1 : niceCeiling(top);

    const labelBand = 22.0, headroom = 8.0;
    final ticks = empty ? <double>[0] : <double>[0, top / 2, top];
    final labels = [for (final t in ticks) _text(format(t))];
    final axis =
        labels.map((t) => t.width).reduce((a, b) => a > b ? a : b) + 8;
    final base = size.height - labelBand;
    final h = base - headroom;
    for (var i = 0; i < ticks.length; i++) {
      final y = base - ticks[i] / top * h;
      canvas.drawLine(Offset(axis, y), Offset(size.width, y),
          Paint()..color = grid..strokeWidth = 1);
      labels[i].paint(canvas, Offset(0, y - labels[i].height / 2));
    }

    final slot = (size.width - axis) / bars.length;
    final w = (slot * 0.6).clamp(2.0, 40.0);
    void draw(double x, double value, Color color) {
      if (value <= 0) return;
      final height = (value / top * h).clamp(2.0, h);
      canvas.drawRRect(
        RRect.fromRectAndCorners(Rect.fromLTWH(x, base - height, w, height),
            topLeft: const Radius.circular(4), topRight: const Radius.circular(4)),
        Paint()..color = color,
      );
    }

    // Skip month names that would run into each other on narrow screens.
    final every = slot < 30 ? 2 : 1;
    for (var i = 0; i < bars.length; i++) {
      final b = bars[i];
      final x = axis + slot * i + (slot - w) / 2;
      if (b.ghost != null) draw(x, b.ghost!, bar.withValues(alpha: 0.25));
      draw(x, b.value, b.faded ? bar.withValues(alpha: 0.6) : bar);
      if ((bars.length - 1 - i) % every == 0) {
        final t = _text(b.label);
        t.paint(canvas,
            Offset(axis + slot * i + (slot - t.width) / 2, base + 6));
      }
    }
    if (limit != null) {
      final y = base - limit! / top * h;
      canvas.drawLine(Offset(axis, y), Offset(size.width, y),
          Paint()..color = danger..strokeWidth = 1.5);
    }
  }

  @override
  bool shouldRepaint(_BarPainter o) => o.bars != bars || o.limit != limit;
}
