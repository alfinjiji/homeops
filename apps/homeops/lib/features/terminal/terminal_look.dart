import 'package:flutter/widgets.dart';
import 'package:xterm/xterm.dart';

/// The terminal's font: JetBrains Mono is bundled (assets/fonts), so spacing is
/// right on every platform. The fallbacks only matter for glyphs it lacks.
const kTerminalFont = 'JetBrainsMono';
const kTerminalFontFallback = [
  'DejaVu Sans Mono',
  'Menlo',
  'Consolas',
  'Noto Sans Mono',
  'monospace',
];

TerminalStyle terminalStyle(double size) => TerminalStyle(
  fontSize: size,
  height: 1.25,
  fontFamily: kTerminalFont,
  fontFamilyFallback: kTerminalFontFallback,
);

/// Colours that sit well on the app's dark and light themes.
TerminalTheme terminalTheme(Brightness b) =>
    b == Brightness.dark ? _dark : _light;

const _dark = TerminalTheme(
  cursor: Color(0xFF8AB4F8),
  selection: Color(0x663D7BD9),
  foreground: Color(0xFFE3E6EB),
  background: Color(0xFF14161A),
  black: Color(0xFF1E2127),
  red: Color(0xFFE06C75),
  green: Color(0xFF98C379),
  yellow: Color(0xFFE5C07B),
  blue: Color(0xFF61AFEF),
  magenta: Color(0xFFC678DD),
  cyan: Color(0xFF56B6C2),
  white: Color(0xFFABB2BF),
  brightBlack: Color(0xFF5C6370),
  brightRed: Color(0xFFF08A93),
  brightGreen: Color(0xFFB2DB95),
  brightYellow: Color(0xFFF0D399),
  brightBlue: Color(0xFF82C1F7),
  brightMagenta: Color(0xFFD99AEB),
  brightCyan: Color(0xFF7ACDD8),
  brightWhite: Color(0xFFFFFFFF),
  searchHitBackground: Color(0x66E5C07B),
  searchHitBackgroundCurrent: Color(0xCCF08A3C),
  searchHitForeground: Color(0xFFFFFFFF),
);

const _light = TerminalTheme(
  cursor: Color(0xFF0B57D0),
  selection: Color(0x553D7BD9),
  foreground: Color(0xFF24292F),
  background: Color(0xFFFBFBFC),
  black: Color(0xFF24292F),
  red: Color(0xFFCF222E),
  green: Color(0xFF116329),
  yellow: Color(0xFF7D4E00),
  blue: Color(0xFF0550AE),
  magenta: Color(0xFF8250DF),
  cyan: Color(0xFF1B7C83),
  white: Color(0xFF6E7781),
  brightBlack: Color(0xFF57606A),
  brightRed: Color(0xFFA40E26),
  brightGreen: Color(0xFF1A7F37),
  brightYellow: Color(0xFF9A6700),
  brightBlue: Color(0xFF218BFF),
  brightMagenta: Color(0xFFA475F9),
  brightCyan: Color(0xFF3192AA),
  brightWhite: Color(0xFF8C959F),
  searchHitBackground: Color(0x66E5C07B),
  searchHitBackgroundCurrent: Color(0xCCF08A3C),
  searchHitForeground: Color(0xFF000000),
);
