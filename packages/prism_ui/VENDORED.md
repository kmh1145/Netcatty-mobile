# Vendored prism_ui

Source: `prism_ui` 0.1.3 (https://github.com/chen08209/prism_ui, commit `ace24ee`), referenced by FlClash v0.9.5 (commit `deba70d`).

License: GPL-3.0 (see `LICENSE`). Third-party notices are preserved in `NOTICE`.

Package name note: the package name `prism_ui` is intentionally preserved because `lib/liquid_glass.dart` and `lib/press_sparkle.dart` load shader assets from `packages/prism_ui/shaders/liquid_glass.frag` and `packages/prism_ui/shaders/ink_sparkle.frag`.

Local changes:
- `lib/segmented_control.dart`: wrapped segment label text in horizontal padding and `FittedBox(fit: BoxFit.scaleDown)` so long or scaled labels shrink smoothly instead of clipping or ellipsizing inside narrow pill tracks.
- `lib/liquid_glass.dart` & `lib/liquid_glass_capture.dart`: added an optional `minSnapshotInterval` on `LiquidGlassHost` to throttle redundant stationary backdrop re-snapshots when underlying content (such as high-rate terminal output) repaints continuously, scheduling a deferred catch-up frame once the cooldown expires.
