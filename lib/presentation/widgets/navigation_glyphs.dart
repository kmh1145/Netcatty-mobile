import 'package:prism_ui/icons/glyph.dart';

/// Outlined 24x24 glyphs for the primary home navigation destinations.
///
/// The vault, terminal, snippets, and settings glyphs match FlClash's
/// `AppGlyphs` (`dns`, `logs`, `code`, `settings`) so the prism_ui dock and
/// navigation bar can animate strokes and detail cutouts cleanly.
abstract final class NavigationGlyphs {
  static const vault = Glyph([
    GlyphBox(3.5, 3.5, 20.5, 10.5, 2.5),
    GlyphBox(3.5, 13.5, 20.5, 20.5, 2.5),
    GlyphCircle(7.2, 7, 1.1, role: GlyphRole.detail, solid: true),
    GlyphCircle(7.2, 17, 1.1, role: GlyphRole.detail, solid: true),
  ]);

  static const terminal = Glyph([
    GlyphBox(3, 4.5, 21, 19.5, 3.5),
    GlyphPolyline([
      GlyphVertex(7.3, 9.3),
      GlyphVertex(9.9, 11.9, 0.4),
      GlyphVertex(7.3, 14.5),
    ], role: GlyphRole.detail),
    GlyphPolyline([
      GlyphVertex(12.2, 14.5),
      GlyphVertex(16.2, 14.5),
    ], role: GlyphRole.detail),
  ]);

  static const files = Glyph([
    GlyphPolyline([
      GlyphVertex(3, 5.8, 2.2),
      GlyphVertex(9.4, 5.8, 1.4),
      GlyphVertex(11.3, 8.2, 1.2),
      GlyphVertex(21, 8.2, 2.2),
      GlyphVertex(21, 19.2, 2.5),
      GlyphVertex(3, 19.2, 2.5),
    ], closed: true),
  ]);

  static const snippets = Glyph([
    GlyphPolyline([
      GlyphVertex(7.5, 7.5),
      GlyphVertex(3, 12, 0.5),
      GlyphVertex(7.5, 16.5),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(16.5, 7.5),
      GlyphVertex(21, 12, 0.5),
      GlyphVertex(16.5, 16.5),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(13.8, 5),
      GlyphVertex(10.2, 19),
    ], role: GlyphRole.line),
  ]);

  static const settings = Glyph([
    GlyphPolyline([
      GlyphVertex(9.87, 5.44, 0.6),
      GlyphVertex(10.09, 3, 0.9),
      GlyphVertex(13.91, 3, 0.9),
      GlyphVertex(14.13, 5.44, 0.6),
      GlyphVertex(16.62, 6.87, 0.6),
      GlyphVertex(18.84, 5.84, 0.9),
      GlyphVertex(20.75, 9.16, 0.9),
      GlyphVertex(18.75, 10.57, 0.6),
      GlyphVertex(18.75, 13.43, 0.6),
      GlyphVertex(20.75, 14.84, 0.9),
      GlyphVertex(18.84, 18.16, 0.9),
      GlyphVertex(16.62, 17.13, 0.6),
      GlyphVertex(14.13, 18.56, 0.6),
      GlyphVertex(13.91, 21, 0.9),
      GlyphVertex(10.09, 21, 0.9),
      GlyphVertex(9.87, 18.56, 0.6),
      GlyphVertex(7.38, 17.13, 0.6),
      GlyphVertex(5.16, 18.16, 0.9),
      GlyphVertex(3.25, 14.84, 0.9),
      GlyphVertex(5.25, 13.43, 0.6),
      GlyphVertex(5.25, 10.57, 0.6),
      GlyphVertex(3.25, 9.16, 0.9),
      GlyphVertex(5.16, 5.84, 0.9),
      GlyphVertex(7.38, 6.87, 0.6),
    ], closed: true),
    GlyphCircle(12, 12, 3, role: GlyphRole.detail),
  ]);
}
