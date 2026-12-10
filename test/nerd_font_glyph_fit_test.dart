// ignore_for_file: implementation_imports
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm2/src/ui/glyph_fit.dart';

/// Typical values: a 13 pt monospace cell is about 0.6 em wide, while a
/// Symbols Nerd Font Mono icon is about one em wide.
GlyphFit? fit(
  int codePoint, {
  double width = 13,
  double height = 15,
  int span = 1,
  bool nextBlank = true,
}) =>
    fitPrivateUseGlyph(
      codePoint: codePoint,
      glyphWidth: width,
      glyphHeight: height,
      cellWidth: 7.8,
      cellHeight: 15.6,
      cellSpan: span,
      nextCellBlank: nextBlank,
    );

void main() {
  const apple = 0xf179; // nf-fa-apple, the p10k macOS icon
  const home = 0xf015; // nf-fa-home
  const materialIcon = 0xf0a1d; // nf-md range, Supplementary PUA-A

  test('an icon followed by a space spills into it at full size', () {
    expect(fit(apple), const GlyphFit(15.6, 1));
    expect(fit(home), const GlyphFit(15.6, 1));
    expect(fit(materialIcon), const GlyphFit(15.6, 1));
  });

  test('an icon followed by text is scaled into its own cell', () {
    final result = fit(apple, nextBlank: false)!;
    expect(result.width, 7.8);
    expect(result.scale, closeTo(7.8 / 13, 1e-9));
  });

  test('an icon too wide even for two cells is scaled to two cells', () {
    final result = fit(apple, width: 20)!;
    expect(result.width, 15.6);
    expect(result.scale, closeTo(15.6 / 20, 1e-9));
  });

  test('an icon that fits its cell keeps the regular path', () {
    expect(fit(apple, width: 7.5), isNull);
  });

  test('characters outside the Private Use Areas keep the regular path', () {
    expect(fit(0x4f60 /* 你 */, width: 13), isNull);
    expect(fit(0x1f600 /* 😀 */, width: 13), isNull);
    expect(fit(0xe0b0 /* powerline arrow */, width: 7.8), isNull);
  });
}
