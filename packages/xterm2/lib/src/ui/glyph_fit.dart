/// Netcatty: how a glyph that is wider than its cell is drawn.
///
/// Icon fonts such as Symbols Nerd Font Mono have square glyphs about one em
/// wide, while a terminal cell is about 0.6 em. Clipping them to the cell, as
/// is done for other characters, cuts the icon in half. Nerd Font icons live in
/// the Private Use Areas, so only those code points get the treatment below,
/// which follows WezTerm's default: an icon may spill into the next cell when
/// that cell is blank, and is scaled down to fit when it still does not fit.
library;

/// The drawing area and scale for one glyph.
class GlyphFit {
  const GlyphFit(this.width, this.scale);

  /// Width of the clip rectangle, starting at the cell's left edge.
  final double width;

  /// Uniform scale applied to the glyph; 1 draws it at its natural size.
  final double scale;

  @override
  bool operator ==(Object other) =>
      other is GlyphFit && other.width == width && other.scale == scale;

  @override
  int get hashCode => Object.hash(width, scale);

  @override
  String toString() => 'GlyphFit($width, scale: $scale)';
}

/// True for the Unicode Private Use Areas, where Nerd Font places its icons.
bool isPrivateUseCodePoint(int codePoint) =>
    (codePoint >= 0xe000 && codePoint <= 0xf8ff) ||
    (codePoint >= 0xf0000 && codePoint <= 0xffffd) ||
    (codePoint >= 0x100000 && codePoint <= 0x10fffd);

/// Returns how to draw a glyph of [glyphWidth] x [glyphHeight] in a cell of
/// [cellWidth] x [cellHeight] spanning [cellSpan] cells, or null when the
/// glyph keeps the regular handling (drawn as is, clipped to its cells).
///
/// [nextCellBlank] tells whether the cell after the glyph is empty or a space.
GlyphFit? fitPrivateUseGlyph({
  required int codePoint,
  required double glyphWidth,
  required double glyphHeight,
  required double cellWidth,
  required double cellHeight,
  required int cellSpan,
  required bool nextCellBlank,
}) {
  if (!isPrivateUseCodePoint(codePoint)) return null;
  final allocated = cellWidth * cellSpan;
  if (glyphWidth <= allocated) return null;
  final available = nextCellBlank ? allocated + cellWidth : allocated;
  if (glyphWidth <= available && glyphHeight <= cellHeight) {
    return GlyphFit(available, 1);
  }
  final scale = [
    available / glyphWidth,
    if (glyphHeight > 0) cellHeight / glyphHeight,
    1.0,
  ].reduce((a, b) => a < b ? a : b);
  return GlyphFit(available, scale);
}
