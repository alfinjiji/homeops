import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/features/terminal/cell_fit.dart';
import 'package:homeops/features/terminal/terminal_look.dart';
import 'package:xterm/xterm.dart';

void main() {
  const pad = EdgeInsets.fromLTRB(8, 6, 12, 6);
  const cell = Size(9, 22);

  test('rounds the pane down to whole cells, padding excluded', () {
    // 640 wide: (640 - 20) / 9 = 68.8 -> 68; 700 high: (700 - 12) / 22 = 31.27 -> 31
    expect(CellFit.cells(const Size(640, 700), cell, pad), (68, 31));
  });

  test('an exact fit loses nothing to rounding', () {
    expect(CellFit.cells(Size(20 + 9 * 80, 12 + 22 * 24), cell, pad), (80, 24));
  });

  test('never reports fewer than one row or column', () {
    expect(CellFit.cells(const Size(5, 5), cell, pad), (1, 1));
  });

  testWidgets('the terminal box is a whole number of lines tall', (tester) async {
    final style = terminalStyle(14);
    final terminal = Terminal();
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: const MediaQueryData(),
        child: Center(
          child: SizedBox(
            width: 641,
            height: 703,
            child: CellFit(
              style: style,
              padding: pad,
              builder: (p) => TerminalView(terminal, textStyle: style, padding: p),
            ),
          ),
        ),
      ),
    ));
    final line = CellFit.measure(style, TextScaler.noScaling).height;
    final view = tester.getSize(find.byType(TerminalView));
    final rows = (view.height - 12) / line;
    expect((rows - rows.round()).abs(), lessThan(0.01));
    expect(terminal.viewHeight, rows.round());
    expect(view.width + 20, lessThanOrEqualTo(641.02));
  });
}
