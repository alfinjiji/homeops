import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:xterm/xterm.dart';

/// Sizes the terminal to a whole number of character cells.
///
/// xterm fills whatever box it is given: it counts rows as `floor(height /
/// line)` but scrolls by the exact pixel height, so a pane that is not a
/// multiple of the line height leaves a sliver of the top row hidden under the
/// title bar ("Temperature" cut in half). It also counts columns from the full
/// width, ignoring horizontal padding, so the last characters run into the
/// pane's right edge and scrollbar. Here the box is rounded down to whole
/// cells; the leftover pixels become margin at the bottom and right, in the
/// terminal's own background colour.
class CellFit extends StatelessWidget {
  final TerminalStyle style;
  final EdgeInsets padding;
  final Widget Function(EdgeInsets verticalPadding) builder;

  const CellFit({
    super.key,
    required this.style,
    required this.padding,
    required this.builder,
  });

  /// The size of one character cell, measured as xterm does.
  static Size measure(TerminalStyle style, TextScaler scaler) {
    const probe = 'mmmmmmmmmm';
    // The same measurement xterm makes, so the two always agree.
    final textStyle = style.toTextStyle();
    final builder = ui.ParagraphBuilder(textStyle.getParagraphStyle())
      ..pushStyle(textStyle.getTextStyle(textScaler: scaler))
      ..addText(probe);
    final paragraph = builder.build()
      ..layout(const ui.ParagraphConstraints(width: double.infinity));
    final size = Size(paragraph.maxIntrinsicWidth / probe.length, paragraph.height);
    paragraph.dispose();
    return size;
  }

  /// How many whole cells fit in [available] (never fewer than one).
  static (int, int) cells(Size available, Size cell, EdgeInsets padding) {
    int fit(double room, double unit) =>
        ((room + 0.001) ~/ unit).clamp(1, 1 << 16);
    return (
      fit(available.width - padding.horizontal, cell.width),
      fit(available.height - padding.vertical, cell.height),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cell = measure(style, MediaQuery.textScalerOf(context));
    return LayoutBuilder(
      builder: (context, box) {
        if (!box.hasBoundedWidth ||
            !box.hasBoundedHeight ||
            box.biggest <= cell) {
          return builder(padding);
        }
        final (cols, rows) = cells(box.biggest, cell, padding);
        return Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: EdgeInsets.only(left: padding.left, right: padding.right),
            child: SizedBox(
              // A hair over, so rounding never costs the last row or column.
              width: cols * cell.width + 0.01,
              height: rows * cell.height + padding.vertical + 0.01,
              child: builder(EdgeInsets.only(top: padding.top, bottom: padding.bottom)),
            ),
          ),
        );
      },
    );
  }
}
