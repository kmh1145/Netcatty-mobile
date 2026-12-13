import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../infrastructure/autocomplete/completion_engine.dart';
import '../../infrastructure/autocomplete/remote_path_completer.dart';
import '../localization/localized_widgets.dart';

class AutocompletePopupPlacement {
  const AutocompletePopupPlacement({
    required this.renderUpward,
    required this.top,
    required this.left,
    required this.maxHeight,
  });

  final bool renderUpward;
  final double top;
  final double left;
  final double maxHeight;
}

/// Computes popup placement relative to the terminal cursor anchor inside
/// [viewportSize], flipping upward when there is not enough room below.
AutocompletePopupPlacement computeAutocompletePopupPlacement({
  required double anchorTop,
  required double anchorBottom,
  required double anchorLeft,
  required Size viewportSize,
  required double desiredHeight,
  required double totalWidth,
  double? clampWidth,
  double maxHeight = 240,
  double anchorGap = 8,
  double viewportPadding = 8,
}) {
  final minTop = viewportPadding;
  final maxBottom = math.max(minTop, viewportSize.height - viewportPadding);
  final minLeft = viewportPadding;
  final maxRight = math.max(minLeft, viewportSize.width - viewportPadding);

  final clampedAnchorTop = anchorTop.clamp(minTop, maxBottom).toDouble();
  final clampedAnchorBottom = anchorBottom.clamp(minTop, maxBottom).toDouble();

  final spaceBelow =
      math.max(0.0, maxBottom - (clampedAnchorBottom + anchorGap));
  final spaceAbove = math.max(0.0, clampedAnchorTop - anchorGap - minTop);

  final cappedDesired = math.min(maxHeight, desiredHeight);
  final fitsBelow = spaceBelow >= cappedDesired;
  final fitsAbove = spaceAbove >= cappedDesired;

  bool renderUpward;
  if (fitsBelow) {
    renderUpward = false;
  } else if (fitsAbove) {
    renderUpward = true;
  } else {
    renderUpward = spaceAbove > spaceBelow;
  }

  final availableSpace = renderUpward ? spaceAbove : spaceBelow;
  final effectiveMaxHeight = math.max(
    72.0,
    math.min(maxHeight, availableSpace),
  );
  final usedHeight = math.min(desiredHeight, effectiveMaxHeight);

  final rawTop = renderUpward
      ? clampedAnchorTop - anchorGap - usedHeight
      : clampedAnchorBottom + anchorGap;
  final maxTop = math.max(minTop, maxBottom - usedHeight);
  final top = rawTop.clamp(minTop, maxTop).toDouble();

  final effectiveClampWidth = clampWidth ?? totalWidth;
  final maxLeft = math.max(minLeft, maxRight - effectiveClampWidth);
  final left = anchorLeft.clamp(minLeft, maxLeft).toDouble();

  return AutocompletePopupPlacement(
    renderUpward: renderUpward,
    top: top,
    left: left,
    maxHeight: effectiveMaxHeight,
  );
}

class _SourceStyle {
  const _SourceStyle(this.label, this.fullLabel, this.color);
  final String label;
  final String fullLabel;
  final Color color;
}

const Map<SuggestionSource, _SourceStyle> _sourceStyles = {
  SuggestionSource.history: _SourceStyle('h', 'History', Color(0xFFFBBF24)),
  SuggestionSource.command: _SourceStyle('c', 'Command', Color(0xFF34D399)),
  SuggestionSource.subcommand:
      _SourceStyle('s', 'Subcommand', Color(0xFF60A5FA)),
  SuggestionSource.option: _SourceStyle('o', 'Option', Color(0xFFA78BFA)),
  SuggestionSource.arg: _SourceStyle('a', 'Argument', Color(0xFFF87171)),
  SuggestionSource.path: _SourceStyle('p', 'Path', Color(0xFF38BDF8)),
  SuggestionSource.snippet: _SourceStyle('{}', 'Snippet', Color(0xFFC084FC)),
};

class TerminalAutocompletePopup extends StatefulWidget {
  const TerminalAutocompletePopup({
    super.key,
    required this.suggestions,
    required this.selectedIndex,
    required this.anchorRect,
    required this.containerSize,
    required this.onSelect,
    this.onExpandDirectory,
    this.onSelectSubDirEntry,
    this.onExpandSubDirEntry,
    this.onStepBackSubDir,
    this.subDirPanels = const [],
    this.subDirFocusLevel = -1,
    this.maxHeight = 240,
    this.fontFamily = 'monospace',
  });

  final List<CompletionSuggestion> suggestions;
  final int selectedIndex;
  final Rect anchorRect;
  final Size containerSize;
  final ValueChanged<CompletionSuggestion> onSelect;
  final ValueChanged<int>? onExpandDirectory;
  final void Function(int level, DirEntry entry)? onSelectSubDirEntry;
  final void Function(int level, DirEntry entry)? onExpandSubDirEntry;
  final VoidCallback? onStepBackSubDir;
  final List<SubDirPanel> subDirPanels;
  final int subDirFocusLevel;
  final double maxHeight;
  final String fontFamily;

  @override
  State<TerminalAutocompletePopup> createState() =>
      _TerminalAutocompletePopupState();
}

class _TerminalAutocompletePopupState extends State<TerminalAutocompletePopup> {
  final _listScrollController = ScrollController();

  @override
  void didUpdateWidget(covariant TerminalAutocompletePopup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex &&
        widget.selectedIndex >= 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToSelected());
    }
  }

  @override
  void dispose() {
    _listScrollController.dispose();
    super.dispose();
  }

  void _scrollToSelected() {
    if (!mounted || !_listScrollController.hasClients) return;
    if (widget.selectedIndex < 0) return;
    const itemExtent = 30.0;
    final targetTop = widget.selectedIndex * itemExtent;
    final targetBottom = targetTop + itemExtent;
    final current = _listScrollController.offset;
    final viewport = _listScrollController.position.viewportDimension;
    if (targetTop < current) {
      _listScrollController.jumpTo(targetTop);
    } else if (targetBottom > current + viewport) {
      _listScrollController.jumpTo(
        math.max(0, targetBottom - viewport),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.suggestions.isEmpty ||
        widget.containerSize.width <= 0 ||
        widget.containerSize.height <= 0) {
      return const SizedBox.shrink();
    }

    final scheme = Theme.of(context).colorScheme;
    final bg = scheme.surface;
    final fg = scheme.onSurface;
    final accent = scheme.primary;

    final popupBg = Color.lerp(bg, fg, 0.08)!;
    final popupBorder = Color.lerp(bg, fg, 0.25)!;
    final selectedBg = Color.lerp(bg, accent, 0.26)!;
    final selectedBorderAccent = Color.lerp(bg, accent, 0.60)!;
    final dimTextColor = Color.lerp(fg, bg, 0.50)!;

    final detailIndex = widget.selectedIndex >= 0 ? widget.selectedIndex : 0;
    final detailItem = detailIndex < widget.suggestions.length
        ? widget.suggestions[detailIndex]
        : null;
    final showDetail = detailItem != null &&
        detailItem.source != SuggestionSource.path &&
        (detailItem.description?.isNotEmpty ?? false) &&
        widget.selectedIndex >= 0;

    final availableWidth = math.max(160.0, widget.containerSize.width - 16);
    final wideDesktopLayout = availableWidth >= 520;

    const double flexGap = 4;
    final mainListMaxWidth = wideDesktopLayout ? 400.0 : availableWidth;
    final mainListMinWidth = wideDesktopLayout
        ? math.min(200.0, availableWidth * 0.45)
        : math.min(240.0, availableWidth);
    const detailPanelWidth = 260.0;
    const detailPanelHeight = 96.0;

    final estimatedListHeight = math.min(
      widget.maxHeight,
      widget.suggestions.length * 30.0 + 10,
    );
    final extraBottomHeight = (!wideDesktopLayout && showDetail)
        ? (detailPanelHeight + flexGap)
        : 0.0;
    final desiredHeight = wideDesktopLayout
        ? math.max(
            estimatedListHeight,
            showDetail ? detailPanelHeight : 0.0,
          )
        : estimatedListHeight + extraBottomHeight;

    final totalWidth = wideDesktopLayout
        ? mainListMaxWidth +
            widget.subDirPanels.length * (flexGap + 220.0) +
            (showDetail ? flexGap + detailPanelWidth : 0.0)
        : mainListMaxWidth;

    final placement = computeAutocompletePopupPlacement(
      anchorTop: widget.anchorRect.top,
      anchorBottom: widget.anchorRect.bottom,
      anchorLeft: widget.anchorRect.left,
      viewportSize: widget.containerSize,
      desiredHeight: desiredHeight,
      totalWidth: totalWidth,
      clampWidth: wideDesktopLayout
          ? math.min(totalWidth, availableWidth)
          : mainListMaxWidth,
      maxHeight: widget.maxHeight + extraBottomHeight,
    );

    final listMaxHeight = math.max(
      72.0,
      wideDesktopLayout
          ? placement.maxHeight
          : placement.maxHeight - extraBottomHeight,
    );

    final longestCommandLength = widget.suggestions.fold<int>(
      0,
      (maxLen, s) => math.max(maxLen, s.displayText.length),
    );
    final commandColumnWidth = (longestCommandLength * 7.5 + 12)
        .clamp(52.0, math.min(150.0, availableWidth * 0.42))
        .toDouble();

    BoxDecoration boxDecoration() => BoxDecoration(
          color: popupBg,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: popupBorder, width: 1),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.15),
              blurRadius: 6,
              offset: Offset(0, placement.renderUpward ? -2 : 2),
            ),
          ],
        );

    final focusedSubDir = !wideDesktopLayout &&
        widget.subDirFocusLevel >= 0 &&
        widget.subDirFocusLevel < widget.subDirPanels.length;

    final mainList = ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: mainListMinWidth,
        maxWidth: mainListMaxWidth,
        maxHeight: listMaxHeight,
      ),
      child: Container(
        key: const ValueKey('autocomplete-popup-list'),
        decoration: boxDecoration(),
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: ListView.builder(
          controller: _listScrollController,
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          itemCount: widget.suggestions.length,
          itemBuilder: (context, index) {
            final suggestion = widget.suggestions[index];
            final isSelected = index == widget.selectedIndex;
            final hasInlineDesc =
                suggestion.source != SuggestionSource.snippet &&
                    (suggestion.description?.isNotEmpty ?? false);
            return InkWell(
              onTap: () => widget.onSelect(suggestion),
              child: Container(
                decoration: BoxDecoration(
                  color: isSelected ? selectedBg : Colors.transparent,
                  border: isSelected
                      ? Border(
                          left: BorderSide(
                            color: selectedBorderAccent,
                            width: 2,
                          ),
                        )
                      : null,
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                child: Row(
                  mainAxisSize:
                      wideDesktopLayout ? MainAxisSize.min : MainAxisSize.max,
                  children: [
                    if (suggestion.source == SuggestionSource.path &&
                        suggestion.fileType != null)
                      _FileTypeIcon(fileType: suggestion.fileType!)
                    else
                      _SourceBadge(source: suggestion.source),
                    const SizedBox(width: 8),
                    if (hasInlineDesc)
                      SizedBox(
                        width: commandColumnWidth,
                        child: Text(
                          suggestion.displayText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: widget.fontFamily,
                            fontSize: 13,
                            color: fg,
                            fontWeight:
                                isSelected ? FontWeight.w500 : FontWeight.w400,
                          ),
                        ),
                      )
                    else
                      Flexible(
                        fit: wideDesktopLayout ? FlexFit.loose : FlexFit.tight,
                        child: Text(
                          suggestion.displayText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: widget.fontFamily,
                            fontSize: 13,
                            color: fg,
                            fontWeight:
                                isSelected ? FontWeight.w500 : FontWeight.w400,
                          ),
                        ),
                      ),
                    if (hasInlineDesc) ...[
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          suggestion.description!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: dimTextColor,
                          ),
                        ),
                      ),
                    ],
                    if (suggestion.frequency != null &&
                        suggestion.frequency! > 1) ...[
                      const SizedBox(width: 6),
                      Text(
                        '×${suggestion.frequency}',
                        style: TextStyle(fontSize: 10, color: dimTextColor),
                      ),
                    ],
                    if (suggestion.source == SuggestionSource.path &&
                        suggestion.fileType == DirEntryType.directory)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: widget.onExpandDirectory != null
                            ? () => widget.onExpandDirectory!(index)
                            : null,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: Text(
                            '›',
                            style: TextStyle(
                              fontSize: 13,
                              color: dimTextColor.withValues(
                                  alpha: isSelected ? 0.9 : 0.6),
                            ),
                          ),
                        ),
                      ),
                    if (isSelected) ...[
                      const SizedBox(width: 6),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (suggestion.source == SuggestionSource.path &&
                              suggestion.fileType ==
                                  DirEntryType.directory) ...[
                            _KeyCap(
                              label: '→',
                              color: dimTextColor,
                              bg: popupBg,
                            ),
                            const SizedBox(width: 3),
                          ],
                          _KeyCap(
                            label: '⏎',
                            color: dimTextColor,
                            bg: popupBg,
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );

    Widget buildSubDirPanel(int level, SubDirPanel panel,
        {bool narrow = false}) {
      final isFocused = level == widget.subDirFocusLevel;
      return ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: narrow ? mainListMinWidth : 150,
          maxWidth: narrow ? mainListMaxWidth : 240,
          maxHeight: listMaxHeight,
        ),
        child: Container(
          key: ValueKey('autocomplete-subdir-panel-$level'),
          decoration: boxDecoration(),
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (narrow)
                InkWell(
                  onTap: widget.onStepBackSubDir,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.chevron_left, size: 16, color: dimTextColor),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            panel.dirPath,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: widget.fontFamily,
                              fontSize: 11,
                              color: dimTextColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: panel.entries.length,
                  itemBuilder: (context, idx) {
                    final entry = panel.entries[idx];
                    final isSubSelected =
                        isFocused && idx == panel.selectedIndex;
                    return InkWell(
                      onTap: () =>
                          widget.onSelectSubDirEntry?.call(level, entry),
                      child: Container(
                        decoration: BoxDecoration(
                          color:
                              isSubSelected ? selectedBg : Colors.transparent,
                          border: isSubSelected
                              ? Border(
                                  left: BorderSide(
                                    color: selectedBorderAccent,
                                    width: 2,
                                  ),
                                )
                              : null,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        child: Row(
                          children: [
                            _FileTypeIcon(fileType: entry.type),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '${entry.name}${entry.type == DirEntryType.directory ? '/' : ''}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontFamily: widget.fontFamily,
                                  fontSize: 13,
                                  color: fg,
                                ),
                              ),
                            ),
                            if (entry.type == DirEntryType.directory)
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => widget.onExpandSubDirEntry
                                    ?.call(level, entry),
                                child: Padding(
                                  padding: const EdgeInsets.only(left: 6),
                                  child: Text(
                                    '›',
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: dimTextColor,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    }

    Widget? detailPanel;
    if (showDetail) {
      final style = _sourceStyles[detailItem.source]!;
      detailPanel = Container(
        key: const ValueKey('autocomplete-detail-panel'),
        width: wideDesktopLayout ? detailPanelWidth : mainListMaxWidth,
        constraints: BoxConstraints(
          maxHeight: math.min(detailPanelHeight, placement.maxHeight),
        ),
        decoration: boxDecoration(),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      detailItem.displayText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                        color: fg,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: style.color.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(3),
                    ),
                    child: LText(
                      style.fullLabel,
                      style: TextStyle(
                        fontSize: 10,
                        color: style.color,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                detailItem.description ?? '',
                style: TextStyle(
                  fontFamily: detailItem.source == SuggestionSource.snippet
                      ? widget.fontFamily
                      : null,
                  fontSize:
                      detailItem.source == SuggestionSource.snippet ? 11 : 12,
                  color: dimTextColor,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Positioned(
      left: placement.left,
      top: placement.top,
      child: TapRegion(
        groupId: 'terminal-autocomplete-popup',
        child: wideDesktopLayout
            ? Row(
                crossAxisAlignment: placement.renderUpward
                    ? CrossAxisAlignment.end
                    : CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  mainList,
                  for (var i = 0; i < widget.subDirPanels.length; i++) ...[
                    const SizedBox(width: flexGap),
                    buildSubDirPanel(i, widget.subDirPanels[i]),
                  ],
                  if (detailPanel != null) ...[
                    const SizedBox(width: flexGap),
                    detailPanel,
                  ],
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (placement.renderUpward && detailPanel != null) ...[
                    detailPanel,
                    const SizedBox(height: flexGap),
                  ],
                  if (focusedSubDir)
                    buildSubDirPanel(
                      widget.subDirFocusLevel,
                      widget.subDirPanels[widget.subDirFocusLevel],
                      narrow: true,
                    )
                  else
                    mainList,
                  if (!placement.renderUpward && detailPanel != null) ...[
                    const SizedBox(height: flexGap),
                    detailPanel,
                  ],
                ],
              ),
      ),
    );
  }
}

class _SourceBadge extends StatelessWidget {
  const _SourceBadge({required this.source});
  final SuggestionSource source;

  @override
  Widget build(BuildContext context) {
    final style = _sourceStyles[source]!;
    return Container(
      width: 18,
      height: 18,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: style.color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(
        style.label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: style.color,
          height: 1,
        ),
      ),
    );
  }
}

class _FileTypeIcon extends StatelessWidget {
  const _FileTypeIcon({required this.fileType});
  final DirEntryType fileType;

  @override
  Widget build(BuildContext context) {
    final (icon, color) = switch (fileType) {
      DirEntryType.directory => (
          Icons.folder_outlined,
          const Color(0xFF38BDF8)
        ),
      DirEntryType.symlink => (Icons.link, const Color(0xFFA78BFA)),
      DirEntryType.file => (
          Icons.insert_drive_file_outlined,
          const Color(0xFF94A3B8)
        ),
    };
    return SizedBox(
      width: 18,
      height: 18,
      child: Center(child: Icon(icon, size: 14, color: color)),
    );
  }
}

class _KeyCap extends StatelessWidget {
  const _KeyCap({
    required this.label,
    required this.color,
    required this.bg,
  });

  final String label;
  final Color color;
  final Color bg;

  @override
  Widget build(BuildContext context) => Container(
        height: 16,
        constraints: const BoxConstraints(minWidth: 16),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Color.lerp(bg, color, 0.12),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: color.withValues(alpha: 0.35),
            width: 1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            height: 1,
            color: Color.lerp(bg, color, 0.80),
          ),
        ),
      );
}
