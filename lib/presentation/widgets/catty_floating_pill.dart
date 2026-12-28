import 'dart:async';

import 'package:flutter/material.dart';

import '../../application/catty_session_controller.dart';
import '../../infrastructure/ai/ai_agent_step.dart';
import '../localization/localized_widgets.dart';

/// Compact floating pill shown above the terminal quick-key toolbar while
/// Catty is running, awaiting approval, or has an unread reply.
class CattyFloatingPill extends StatefulWidget {
  const CattyFloatingPill({
    super.key,
    required this.controller,
    required this.onTap,
    this.isOtherSession = false,
  });

  final CattySessionRunController controller;
  final VoidCallback onTap;
  final bool isOtherSession;

  @override
  State<CattyFloatingPill> createState() => _CattyFloatingPillState();
}

class _CattyFloatingPillState extends State<CattyFloatingPill> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant CattyFloatingPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  void _syncTicker() {
    final running =
        widget.controller.sending && widget.controller.awaitingStep == null;
    if (running && _ticker == null) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!running && _ticker != null) {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final colors = Theme.of(context).colorScheme;
    final awaiting = c.awaitingStep;
    final runningStep = c.liveSteps
        .where((s) => s.status == AiAgentStepStatus.running)
        .lastOrNull;

    const okColor = Color(0xff2e9e5b);
    const warnColor = Color(0xffd9822b);

    final Color accent;
    final Widget leading;
    final String label;
    final bool showDismiss;
    final bool showActionBadge;

    if (awaiting != null) {
      accent =
          awaiting.risk == CommandRisk.dangerous ? colors.error : warnColor;
      leading = Icon(Icons.pan_tool_outlined, size: 16, color: accent);
      final statusWord = localized('Catty 待确认');
      final prefix =
          widget.isOtherSession ? '${c.host.label} · $statusWord' : statusWord;
      label = '$prefix · ${awaiting.command}';
      showDismiss = false;
      showActionBadge = true;
    } else if (c.sending) {
      accent = colors.primary;
      leading = SizedBox.square(
        dimension: 14,
        child: CircularProgressIndicator(strokeWidth: 2, color: accent),
      );
      if (runningStep != null) {
        final elapsed = runningStep.startedAt == null
            ? ''
            : ' (${DateTime.now().difference(runningStep.startedAt!).inSeconds}s)';
        final runningWord = localized('Catty 执行中');
        label = '$runningWord · ${runningStep.command}$elapsed';
      } else {
        label = localized('Catty 正在思考…');
      }
      showDismiss = false;
      showActionBadge = false;
    } else if (c.unreadIsError) {
      accent = colors.error;
      leading = Icon(Icons.error_outline, size: 16, color: accent);
      label = localized('Catty 出错了');
      showDismiss = true;
      showActionBadge = false;
    } else {
      accent = okColor;
      leading =
          const Icon(Icons.check_circle_outline, size: 16, color: okColor);
      label = localized('Catty 已完成回答');
      showDismiss = true;
      showActionBadge = false;
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Material(
            key: const ValueKey('catty-floating-pill'),
            color: colors.surfaceContainerHighest.withValues(alpha: 0.96),
            elevation: 4,
            shadowColor: Colors.black.withValues(alpha: 0.25),
            shape: StadiumBorder(
              side: BorderSide(color: accent.withValues(alpha: 0.45), width: 1),
            ),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: widget.onTap,
              child: SizedBox(
                height: 38,
                child: Padding(
                  padding: const EdgeInsets.only(left: 12, right: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: Center(child: leading),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: colors.onSurface,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      if (showActionBadge) ...[
                        const SizedBox(width: 8),
                        Container(
                          height: 24,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: accent,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: LText(
                            '处理',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: awaiting?.risk == CommandRisk.dangerous
                                  ? colors.onError
                                  : Colors.white,
                            ),
                          ),
                        ),
                      ] else if (showDismiss) ...[
                        const SizedBox(width: 4),
                        IconButton(
                          tooltip: localized('关闭'),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                            width: 24,
                            height: 24,
                          ),
                          visualDensity: VisualDensity.compact,
                          onPressed: c.dismissUnread,
                          icon: Icon(
                            Icons.close,
                            size: 15,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ] else ...[
                        const SizedBox(width: 6),
                        Icon(
                          Icons.keyboard_arrow_up_rounded,
                          size: 18,
                          color: colors.onSurfaceVariant,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
