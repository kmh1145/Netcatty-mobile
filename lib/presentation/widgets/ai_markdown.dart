import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:highlight/highlight_core.dart' as syntax;
import 'package:highlight/languages/apache.dart';
import 'package:highlight/languages/bash.dart';
import 'package:highlight/languages/cpp.dart';
import 'package:highlight/languages/css.dart';
import 'package:highlight/languages/dart.dart';
import 'package:highlight/languages/diff.dart';
import 'package:highlight/languages/dockerfile.dart';
import 'package:highlight/languages/go.dart';
import 'package:highlight/languages/ini.dart';
import 'package:highlight/languages/java.dart';
import 'package:highlight/languages/javascript.dart';
import 'package:highlight/languages/json.dart';
import 'package:highlight/languages/kotlin.dart';
import 'package:highlight/languages/lua.dart';
import 'package:highlight/languages/makefile.dart';
import 'package:highlight/languages/markdown.dart';
import 'package:highlight/languages/nginx.dart';
import 'package:highlight/languages/php.dart';
import 'package:highlight/languages/powershell.dart';
import 'package:highlight/languages/python.dart';
import 'package:highlight/languages/ruby.dart';
import 'package:highlight/languages/rust.dart';
import 'package:highlight/languages/shell.dart';
import 'package:highlight/languages/sql.dart';
import 'package:highlight/languages/swift.dart';
import 'package:highlight/languages/typescript.dart';
import 'package:highlight/languages/xml.dart';
import 'package:highlight/languages/yaml.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';

import '../localization/localized_widgets.dart';
import 'apple_controls.dart';

/// Render replies only; never evaluate HTML, code or embedded remote images.
class AiMarkdown extends StatelessWidget {
  const AiMarkdown(this.data, {super.key});
  final String data;

  static final md.ExtensionSet _extensionSet = md.ExtensionSet(
    md.ExtensionSet.gitHubFlavored.blockSyntaxes,
    <md.InlineSyntax>[
      _CalloutInlineSyntax(),
      ...md.ExtensionSet.gitHubFlavored.inlineSyntaxes,
    ],
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final bodyStyle = (theme.textTheme.bodyMedium ?? const TextStyle())
        .copyWith(fontSize: 14.5, height: 1.58, color: colors.onSurface);
    final mutedBorder =
        colors.outlineVariant.withValues(alpha: dark ? 0.45 : 0.6);

    final body = MarkdownBody(
      data: data,
      selectable: false,
      fitContent: false,
      softLineBreak: false,
      listItemCrossAxisAlignment: MarkdownListItemCrossAxisAlignment.start,
      extensionSet: _extensionSet,
      styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
        p: bodyStyle,
        pPadding: EdgeInsets.zero,
        code: TextStyle(
          fontFamily: 'monospace',
          fontSize: 13,
          color: colors.onSurface,
        ),
        h1: bodyStyle.copyWith(
          fontSize: 19.5,
          fontWeight: FontWeight.w700,
          height: 1.32,
          letterSpacing: -0.2,
        ),
        h1Padding: const EdgeInsets.only(top: 6, bottom: 2),
        h2: bodyStyle.copyWith(
          fontSize: 17,
          fontWeight: FontWeight.w700,
          height: 1.35,
          letterSpacing: -0.15,
        ),
        h2Padding: const EdgeInsets.only(top: 4, bottom: 2),
        h3: bodyStyle.copyWith(
          fontSize: 15.5,
          fontWeight: FontWeight.w600,
          height: 1.38,
        ),
        h3Padding: const EdgeInsets.only(top: 2),
        h4: bodyStyle.copyWith(
          fontSize: 14.5,
          fontWeight: FontWeight.w600,
          height: 1.42,
        ),
        h5: bodyStyle.copyWith(
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
          height: 1.45,
          color: colors.onSurfaceVariant,
        ),
        h6: bodyStyle.copyWith(
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
          height: 1.45,
          color: colors.onSurfaceVariant,
        ),
        em: const TextStyle(fontStyle: FontStyle.italic),
        strong: const TextStyle(fontWeight: FontWeight.w700),
        del: TextStyle(
          decoration: TextDecoration.lineThrough,
          color: colors.onSurfaceVariant,
        ),
        a: TextStyle(
          color: colors.primary,
          fontWeight: FontWeight.w500,
          decoration: TextDecoration.underline,
          decorationColor: colors.primary.withValues(alpha: 0.55),
        ),
        blockquote: bodyStyle.copyWith(
          color: colors.onSurface.withValues(alpha: 0.88),
        ),
        blockquotePadding: const EdgeInsets.fromLTRB(14, 9, 12, 9),
        blockquoteDecoration: _BlockquoteDecoration(
          fillColor: colors.surfaceContainerHighest
              .withValues(alpha: dark ? 0.38 : 0.5),
          accentColor: colors.primary.withValues(alpha: 0.8),
          radius: 10,
          accentWidth: 3.5,
        ),
        codeblockPadding: EdgeInsets.zero,
        codeblockDecoration: const BoxDecoration(),
        blockSpacing: 10,
        listIndent: 22,
        listBulletPadding: const EdgeInsets.only(right: 6),
        tableHeadAlign: TextAlign.left,
        tableHead: bodyStyle.copyWith(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          height: 1.38,
          color: colors.onSurface,
        ),
        tableBody: bodyStyle.copyWith(
          fontSize: 13,
          height: 1.45,
          color: colors.onSurface.withValues(alpha: 0.92),
        ),
        tableHeadCellsPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        tableCellsPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        tableHeadCellsDecoration: BoxDecoration(
          color: colors.surfaceContainerHighest
              .withValues(alpha: dark ? 0.75 : 0.85),
        ),
        tableCellsDecoration: BoxDecoration(
          color: colors.surfaceContainerHighest
              .withValues(alpha: dark ? 0.18 : 0.28),
        ),
        tableBorder: TableBorder.all(
          color: mutedBorder,
          width: 1,
          borderRadius: BorderRadius.circular(10),
        ),
        tablePadding: const EdgeInsets.symmetric(vertical: 2),
        tableColumnWidth:
            const _BoundedIntrinsicColumnWidth(minWidth: 56, maxWidth: 220),
        tableScrollbarThumbVisibility: false,
      ),
      bulletBuilder: (params) => _buildBullet(context, params, bodyStyle),
      checkboxBuilder: (checked) => SizedBox(
        height: 14.5 * 1.58,
        child: Center(
          child: Icon(
            checked
                ? Icons.check_box_rounded
                : Icons.check_box_outline_blank_rounded,
            size: 17,
            color: checked ? colors.primary : colors.onSurfaceVariant,
          ),
        ),
      ),
      builders: {
        'pre': _CodeBuilder(),
        'code': _InlineCodeBuilder(),
        'callout': _CalloutBadgeBuilder(),
        'hr': _HorizontalRuleBuilder(),
      },
      // Image URLs in model output can be tracking URLs. Do not load them.
      imageBuilder: (_, __, alt) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: mutedBorder, width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.image_not_supported_outlined,
              size: 14,
              color: colors.onSurfaceVariant,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                alt ?? '[image]',
                style:
                    TextStyle(fontSize: 12.5, color: colors.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
      onTapLink: (_, href, __) => _openLink(context, href),
    );

    if (SelectionContainer.maybeOf(context) != null) {
      return body;
    }
    return SelectionArea(child: body);
  }

  Widget _buildBullet(
    BuildContext context,
    MarkdownBulletParameters params,
    TextStyle bodyStyle,
  ) {
    final colors = Theme.of(context).colorScheme;
    final lineHeight = 14.5 * 1.58;
    if (params.style == BulletStyle.orderedList) {
      return SizedBox(
        height: lineHeight,
        child: Align(
          alignment: Alignment.centerRight,
          child: Text(
            '${params.index + 1}.',
            style: bodyStyle.copyWith(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: colors.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      );
    }
    final marker = switch (params.nestLevel % 3) {
      0 => '•',
      1 => '◦',
      _ => '▪',
    };
    return SizedBox(
      height: lineHeight,
      child: Center(
        child: Text(
          marker,
          style: TextStyle(
            fontSize: params.nestLevel % 3 == 0 ? 15 : 13,
            height: 1.0,
            color: colors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Future<void> _openLink(BuildContext context, String? href) async {
    final uri = Uri.tryParse(href ?? '');
    if (uri == null ||
        !{'https', 'http'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return;
    }
    final confirmed = await showAppleDialog<bool>(
        context: context,
        builder: (context) => AppleAlertDialog(
              title: const LText('打开链接？'),
              content: SelectableText(uri.toString()),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const LText('取消')),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const LText('打开')),
              ],
            ));
    if (confirmed != true || !context.mounted) return;
    try {
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        throw StateError('link');
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: LText('无法打开链接')));
      }
    }
  }
}

class _BoundedIntrinsicColumnWidth extends IntrinsicColumnWidth {
  const _BoundedIntrinsicColumnWidth({
    required this.minWidth,
    required this.maxWidth,
  });

  final double minWidth;
  final double maxWidth;

  @override
  double maxIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) =>
      super.maxIntrinsicWidth(cells, containerWidth).clamp(minWidth, maxWidth);

  @override
  double minIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) {
    final maxAllowed = maxIntrinsicWidth(cells, containerWidth);
    return math
        .min(super.minIntrinsicWidth(cells, containerWidth), maxAllowed)
        .clamp(minWidth, maxAllowed);
  }
}

class _BlockquoteDecoration extends Decoration {
  const _BlockquoteDecoration({
    required this.fillColor,
    required this.accentColor,
    required this.radius,
    required this.accentWidth,
  });

  final Color fillColor;
  final Color accentColor;
  final double radius;
  final double accentWidth;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _BlockquotePainter(this);
}

class _BlockquotePainter extends BoxPainter {
  _BlockquotePainter(this.decoration);

  final _BlockquoteDecoration decoration;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    if (size == null || size.isEmpty) return;
    final rect = offset & size;
    final rrect =
        RRect.fromRectAndRadius(rect, Radius.circular(decoration.radius));
    final fillPaint = Paint()..color = decoration.fillColor;
    canvas.drawRRect(rrect, fillPaint);

    canvas.save();
    canvas.clipRRect(rrect);
    final accentRect = Rect.fromLTWH(
      rect.left,
      rect.top,
      decoration.accentWidth,
      rect.height,
    );
    canvas.drawRect(accentRect, Paint()..color = decoration.accentColor);
    canvas.restore();
  }
}

class _CalloutInlineSyntax extends md.InlineSyntax {
  _CalloutInlineSyntax()
      : super(
          r'\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\](?:[ \t]*\n|[ \t]+|$)',
          caseSensitive: false,
        );

  @override
  bool tryMatch(md.InlineParser parser, [int? startMatchPos]) {
    final pos = startMatchPos ?? parser.pos;
    if (pos != 0) return false;
    return super.tryMatch(parser, pos);
  }

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final kind = match.group(1)!.toUpperCase();
    final hasTrailing = match.end < parser.source.length;
    final element = md.Element.text('callout', kind)
      ..attributes['trailing'] = hasTrailing ? '1' : '0';
    parser.addNode(element);
    return true;
  }
}

class _CalloutBadgeBuilder extends MarkdownElementBuilder {
  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final hasTrailing = element.attributes['trailing'] == '1';
    return Text.rich(
      TextSpan(
        children: [
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: AiCalloutBadge(kind: element.textContent),
          ),
          if (hasTrailing) const TextSpan(text: '\n'),
        ],
      ),
    );
  }
}

class AiCalloutBadge extends StatelessWidget {
  const AiCalloutBadge({super.key, required this.kind});

  final String kind;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final colors = theme.colorScheme;
    final (IconData icon, Color accent, String label) =
        switch (kind.toUpperCase()) {
      'TIP' => (
          Icons.lightbulb_outline_rounded,
          dark ? const Color(0xff56d364) : const Color(0xff1a7f37),
          '提示',
        ),
      'IMPORTANT' => (
          Icons.priority_high_rounded,
          dark ? const Color(0xffd2a8ff) : const Color(0xff8250df),
          '重要',
        ),
      'WARNING' => (
          Icons.warning_amber_rounded,
          dark ? const Color(0xffe3b341) : const Color(0xff9a6700),
          '警告',
        ),
      'CAUTION' => (
          Icons.gpp_maybe_outlined,
          colors.error,
          '危险',
        ),
      _ => (
          Icons.info_outline_rounded,
          dark ? const Color(0xff58a6ff) : const Color(0xff0969da),
          '说明',
        ),
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 2),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: dark ? 0.16 : 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: accent.withValues(alpha: dark ? 0.45 : 0.35),
          width: 0.8,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: accent),
          const SizedBox(width: 4),
          LText(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              height: 1.2,
              color: accent,
            ),
          ),
        ],
      ),
    );
  }
}

class _HorizontalRuleBuilder extends MarkdownElementBuilder {
  @override
  bool isBlockElement() => true;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Divider(
        height: 1,
        thickness: 1,
        color: Theme.of(context)
            .colorScheme
            .outlineVariant
            .withValues(alpha: dark ? 0.45 : 0.55),
      ),
    );
  }
}

class _InlineCodeBuilder extends MarkdownElementBuilder {
  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) =>
      Text.rich(
        TextSpan(
          children: [
            WidgetSpan(
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              child: AiInlineCode(
                element.textContent,
                baseStyle: parentStyle ?? preferredStyle,
              ),
            ),
          ],
        ),
      );
}

class AiInlineCode extends StatelessWidget {
  const AiInlineCode(this.code, {super.key, this.baseStyle});

  final String code;
  final TextStyle? baseStyle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final baseFontSize =
        baseStyle?.fontSize ?? theme.textTheme.bodyMedium?.fontSize ?? 14.5;
    final fontSize = (baseFontSize * 0.86).clamp(12.0, 19.0);
    final inLink = baseStyle?.decoration == TextDecoration.underline;
    final fgColor = inLink && baseStyle?.color != null
        ? baseStyle!.color!
        : (dark ? const Color(0xffe6edf3) : const Color(0xff1f2328));
    return SelectionContainer.disabled(
      child: IntrinsicWidth(
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 1),
          padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
          decoration: BoxDecoration(
            color: colors.surfaceContainerHighest
                .withValues(alpha: dark ? 0.9 : 0.85),
            borderRadius: BorderRadius.circular(5),
            border: Border.all(
              color:
                  colors.outlineVariant.withValues(alpha: dark ? 0.45 : 0.55),
              width: 0.75,
            ),
          ),
          child: SelectableText(
            code,
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: fontSize,
              height: 1.22,
              color: fgColor,
              decoration: inLink ? TextDecoration.underline : null,
            ),
          ),
        ),
      ),
    );
  }
}

class _CodeBuilder extends MarkdownElementBuilder {
  @override
  bool isBlockElement() => true;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final code = element.children?.whereType<md.Element>().firstOrNull;
    final language =
        code?.attributes['class']?.replaceFirst('language-', '') ?? '';
    return AiCodeBlock(code: element.textContent, language: language);
  }
}

final _syntax = syntax.Highlight()
  ..registerLanguage('apache', apache)
  ..registerLanguage('bash', bash)
  ..registerLanguage('cpp', cpp)
  ..registerLanguage('css', css)
  ..registerLanguage('dart', dart)
  ..registerLanguage('diff', diff)
  ..registerLanguage('dockerfile', dockerfile)
  ..registerLanguage('go', go)
  ..registerLanguage('ini', ini..illegal = null)
  ..registerLanguage('java', java)
  ..registerLanguage('javascript', javascript)
  ..registerLanguage('json', json)
  ..registerLanguage('kotlin', kotlin)
  ..registerLanguage('lua', lua)
  ..registerLanguage('makefile', makefile)
  ..registerLanguage('markdown', markdown)
  ..registerLanguage('nginx', nginx)
  ..registerLanguage('php', php)
  ..registerLanguage('powershell', powershell)
  ..registerLanguage('python', python)
  ..registerLanguage('ruby', ruby)
  ..registerLanguage('rust', rust)
  ..registerLanguage('shell', shell)
  ..registerLanguage('sql', sql)
  ..registerLanguage('swift', swift)
  ..registerLanguage('typescript', typescript)
  ..registerLanguage('xml', xml)
  ..registerLanguage('yaml', yaml);

/// Bound syntax work and preserve exact source for selection/copy on fallback.
TextSpan aiCodeSpan(String code, String language, {required bool dark}) {
  final normalized = language.toLowerCase().trim();
  final name = const {
        'sh': 'bash',
        'shell': 'bash',
        'zsh': 'bash',
        'console': 'bash',
        'terminal': 'bash',
        'js': 'javascript',
        'ts': 'typescript',
        'py': 'python',
        'yml': 'yaml',
        'html': 'xml',
        'conf': 'nginx',
        'vhost': 'nginx',
        'service': 'ini',
        'systemd': 'ini',
        'env': 'ini',
        'dotenv': 'ini',
        'cfg': 'ini',
        'toml': 'ini',
        'properties': 'ini',
        'patch': 'diff',
        'c': 'cpp',
        'h': 'cpp',
        'hpp': 'cpp',
        'cc': 'cpp',
        'cxx': 'cpp',
        'docker': 'dockerfile',
        'md': 'markdown',
        'mk': 'makefile',
        'rb': 'ruby',
        'kt': 'kotlin',
        'jsonc': 'json',
        'ps1': 'powershell',
        'rs': 'rust',
      }[normalized] ??
      normalized;
  if (code.length > 20000 || name.isEmpty) {
    return TextSpan(text: code);
  }
  try {
    TextSpan span(syntax.Node node) => TextSpan(
          text: node.value,
          style: TextStyle(
            color: switch (node.className) {
              'comment' =>
                dark ? const Color(0xff8b949e) : const Color(0xff59636e),
              'string' ||
              'attr' ||
              'addition' =>
                dark ? const Color(0xff7ee787) : const Color(0xff116329),
              'deletion' =>
                dark ? const Color(0xffffa198) : const Color(0xffcf222e),
              'number' ||
              'literal' =>
                dark ? const Color(0xfff2cc60) : const Color(0xff945500),
              'keyword' ||
              'built_in' ||
              'type' =>
                dark ? const Color(0xff79c0ff) : const Color(0xff0550ae),
              'variable' ||
              'title' ||
              'function' ||
              'name' ||
              'section' =>
                dark ? const Color(0xffd2a8ff) : const Color(0xff8250df),
              _ => null,
            },
          ),
          children: node.children?.map(span).toList(),
        );
    final result = TextSpan(
      children: _syntax.parse(code, language: name).nodes?.map(span).toList(),
    );
    // Never risk copying altered commands if a grammar loses any characters.
    return result.toPlainText() == code ? result : TextSpan(text: code);
  } catch (_) {
    return TextSpan(text: code);
  }
}

class AiCodeBlock extends StatefulWidget {
  const AiCodeBlock({
    super.key,
    required this.code,
    this.language = '',
    this.showHeader = true,
  });

  final String code;
  final String language;
  final bool showHeader;

  @override
  State<AiCodeBlock> createState() => _AiCodeBlockState();
}

class _AiCodeBlockState extends State<AiCodeBlock> {
  String? _source;
  String? _language;
  bool? _dark;
  TextSpan? _span;
  bool _copied = false;
  Timer? _copiedTimer;

  String get _displayCode => widget.code.endsWith('\n')
      ? widget.code.substring(0, widget.code.length - 1)
      : widget.code;

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _displayCode));
    if (!mounted) return;
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final displayCode = _displayCode;
    if (_source != displayCode ||
        _language != widget.language ||
        _dark != dark) {
      _source = displayCode;
      _language = widget.language;
      _dark = dark;
      _span = aiCodeSpan(displayCode, widget.language, dark: dark);
    }

    final codeBg = dark
        ? const Color(0xff161b22)
        : colors.surfaceContainerHighest.withValues(alpha: 0.65);
    final borderColor = colors.outlineVariant.withValues(
      alpha: dark ? 0.4 : 0.55,
    );
    final codeFg = dark ? const Color(0xffe6edf3) : colors.onSurface;
    final codeBody = Padding(
      padding: EdgeInsets.all(widget.showHeader ? 12 : 10),
      child: SelectionContainer.disabled(
        child: SelectableText.rich(
          _span!,
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 12.8,
            height: 1.48,
            color: codeFg,
          ),
        ),
      ),
    );

    if (!widget.showHeader) {
      return Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: codeBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: borderColor, width: 0.8),
        ),
        child: codeBody,
      );
    }

    final label = widget.language.trim().isEmpty
        ? 'code'
        : widget.language.trim().toLowerCase();
    final headerBg = dark
        ? Colors.white.withValues(alpha: 0.04)
        : colors.surfaceContainerHighest.withValues(alpha: 0.85);
    return Container(
      width: double.infinity,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: codeBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: headerBg,
              border: Border(
                bottom: BorderSide(color: borderColor, width: 0.8),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
                InkWell(
                  key: const ValueKey('ai-codeblock-copy'),
                  borderRadius: BorderRadius.circular(6),
                  onTap: _copy,
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _copied
                              ? Icons.check_rounded
                              : Icons.content_copy_rounded,
                          size: 13,
                          color: _copied
                              ? colors.primary
                              : colors.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        LText(
                          _copied ? '已复制' : '复制',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: _copied
                                ? colors.primary
                                : colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          codeBody,
        ],
      ),
    );
  }
}
