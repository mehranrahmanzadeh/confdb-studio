import 'package:flutter/material.dart';

import '../../data/models.dart';
import '../../state/account_names.dart';
import '../../theme/app_theme.dart';
import '../../util/format.dart';
import '../../widgets/app_icons.dart';
import '../../widgets/code_text.dart';
import '../../widgets/status_badge.dart';
import '../../widgets/step_icon.dart';

/// How a change ended, as a badge. A custodian's rejection reads differently
/// from a change that failed for another reason.
StatusBadge changeBadge(ConfdbChange ch) => switch (ch.status) {
  ChangeStatus.done => const StatusBadge.success('Done'),
  ChangeStatus.error when ch.rejectedBy != null => const StatusBadge.error('Rejected'),
  ChangeStatus.error => const StatusBadge.error('Error'),
  ChangeStatus.doing => const StatusBadge.running('Running'),
  ChangeStatus.undone => const StatusBadge.neutral('Undone', icon: AppIcons.undo),
  ChangeStatus.hold => const StatusBadge.neutral('On hold'),
  _ => const StatusBadge.neutral('Waiting'),
};

/// One snapd change: time, summary, the values or error, and its status.
/// [expanded] adds its steps; [onTap] toggles them.
class ChangeTile extends StatelessWidget {
  const ChangeTile({super.key, required this.change, this.expanded = false, this.onTap, this.dense = false});
  final ConfdbChange change;
  final bool expanded;
  final VoidCallback? onTap;

  /// Home's short list: no ID, no expansion.
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final ch = change;
    final muted = context.text.bodySmall?.copyWith(color: c.onSurfaceVariant);
    final failed = ch.status == ChangeStatus.error;
    final row = Padding(
      padding: EdgeInsets.symmetric(horizontal: 16, vertical: dense ? 10 : 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 72, child: Text(shortTime(ch.spawnTime), style: muted)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CodeText(context.aliased(ch.summary), style: context.text.bodyMedium),
                if (ch.detail case final detail? when detail.isNotEmpty)
                  Text(context.aliased(detail), style: muted?.mono, maxLines: 1, overflow: TextOverflow.ellipsis),
                if (failed && ch.error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: CodeText(
                      ch.rejectedBy != null ? '`${ch.rejectedBy}` rejected it: ${ch.error} · rolled back' : ch.error!,
                      style: context.text.bodySmall?.copyWith(color: c.error),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (!dense) ...[Text(ch.label, style: muted?.mono), const SizedBox(width: 12)],
          changeBadge(ch),
          if (onTap != null && !dense) ...[
            const SizedBox(width: 8),
            Icon(expanded ? AppIcons.collapse : AppIcons.expand, size: 18, color: c.onSurfaceVariant),
          ],
        ],
      ),
    );
    return Semantics(
      container: true,
      button: onTap != null,
      label: 'Change ${ch.label}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          onTap == null ? row : InkWell(onTap: onTap, child: row),
          if (expanded && ch.steps.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(104, 0, 16, 16),
              child: Timeline(
                iconColumnWidth: 28,
                gap: 12,
                items: [for (final s in ch.steps) (StepIcon(tone: _tone(s.state), size: 24, radius: 12), _StepBody(s))],
              ),
            ),
        ],
      ),
    );
  }

  static StepTone _tone(ChangeStepState s) => switch (s) {
    ChangeStepState.passed => StepTone.passed,
    ChangeStepState.failed => StepTone.failed,
    ChangeStepState.rolledBack => StepTone.warning,
    ChangeStepState.running => StepTone.running,
    ChangeStepState.pending => StepTone.pending,
    ChangeStepState.user => StepTone.info,
  };
}

class _StepBody extends StatelessWidget {
  const _StepBody(this.step);
  final ChangeStep step;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final muted = context.text.bodySmall?.copyWith(color: c.onSurfaceVariant);
    final out = step.output;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: CodeText(step.title, style: context.text.bodyMedium?.copyWith(fontWeight: FontWeight.w500)),
              ),
              if (step.meta.isNotEmpty) ...[const SizedBox(width: 8), Text(step.meta, style: muted)],
            ],
          ),
          if (step.description case final d?) CodeText(d, style: muted),
          if (out != null && (out.stdout.isNotEmpty || out.stderr.isNotEmpty))
            Container(
              margin: const EdgeInsets.only(top: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(color: c.surfaceContainerLowest, borderRadius: BorderRadius.circular(6)),
              child: MonoText(
                [out.stdout, out.stderr].where((s) => s.isNotEmpty).join('\n'),
                style: context.text.bodySmall?.copyWith(color: out.stderr.isNotEmpty ? c.error : c.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }
}
