import 'package:flutter/material.dart';

import '../../data/models.dart';
import '../../state/app_controller.dart';
import '../../state/app_scope.dart';
import '../../theme/app_theme.dart';
import '../../util/format.dart';
import '../../widgets/app_icons.dart';
import '../../widgets/common.dart';
import 'change_tile.dart';

enum _Filter { all, writes, connections, failed }

/// snapd's confdb changes, newest first, grouped by day. A row opens to its
/// steps: hooks that ran, what they printed, and rollbacks.
class ActivityScreen extends StatefulWidget {
  const ActivityScreen({super.key, this.route = const ActivityRoute()});
  final ActivityRoute route;

  @override
  State<ActivityScreen> createState() => _ActivityScreenState();
}

class _ActivityScreenState extends State<ActivityScreen> {
  var _filter = _Filter.all;
  late final _expanded = <int>{?widget.route.change};

  static bool _passes(_Filter f, ConfdbChange ch) => switch (f) {
    _Filter.all => true,
    _Filter.writes => ch.kind.contains('confdb'),
    _Filter.connections => ch.kind.contains('connect'),
    _Filter.failed => ch.status == ChangeStatus.error || ch.status == ChangeStatus.undone,
  };

  @override
  Widget build(BuildContext context) {
    final ws = context.workspace;
    return ListenableBuilder(
      listenable: ws,
      builder: (context, _) {
        final changes = ws.changes;
        return PageBody(
          children: [
            PageHeader(
              title: 'Activity',
              subtitle: const Text('Values set through views and confdb plugs connected, as snapd recorded them.'),
              trailing: Wrap(
                spacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SegmentedButton<_Filter>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: _Filter.all, label: Text('All')),
                      ButtonSegment(value: _Filter.writes, label: Text('Values')),
                      ButtonSegment(value: _Filter.connections, label: Text('Connections')),
                      ButtonSegment(value: _Filter.failed, label: Text('Failed')),
                    ],
                    selected: {_filter},
                    onSelectionChanged: (v) => setState(() => _filter = v.first),
                  ),
                  IconButton(tooltip: 'Refresh', icon: const Icon(AppIcons.retry), onPressed: ws.reload),
                ],
              ),
            ),
            if (changes == null && ws.changesError != null)
              LoadErrorMessage(title: 'Couldn’t list snapd’s changes', error: ws.changesError!, onRetry: ws.reload, command: 'snap changes')
            else if (changes == null)
              const TableSkeleton(message: 'Loading changes from snapd…', columns: [1, 5, 1])
            else
              _list(context, changes.where((c) => _passes(_filter, c)).toList(), changes.length),
          ],
        );
      },
    );
  }

  Widget _list(BuildContext context, List<ConfdbChange> shown, int total) {
    final c = context.colors;
    if (shown.isEmpty) {
      return EmptyState(
        icon: AppIcons.activity,
        title: total == 0 ? 'No confdb changes yet' : 'No changes match',
        body: Text(
          total == 0
              ? 'Setting values through a view, or connecting a confdb plug, shows up here.'
              : '${plural(total, 'change')} in total.',
        ),
        actions: [if (total > 0) SecondaryButton(label: 'Show all', onPressed: () => setState(() => _filter = _Filter.all))],
        command: 'snap changes',
      );
    }
    final groups = <String, List<ConfdbChange>>{};
    for (final ch in shown) {
      groups.putIfAbsent(dayGroup(ch.spawnTime), () => []).add(ch);
    }
    return Semantics(
      container: true,
      label: 'Changes',
      child: SectionCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final g in groups.entries) ...[
              GroupHeaderRow(
                child: Text(
                  g.key,
                  style: context.text.labelMedium?.copyWith(fontWeight: FontWeight.w600, color: c.onSurfaceVariant),
                ),
              ),
              for (final ch in g.value)
                DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: c.outlineVariant)),
                  ),
                  child: ChangeTile(
                    change: ch,
                    expanded: _expanded.contains(ch.id),
                    onTap: () => setState(() {
                      if (!_expanded.add(ch.id)) _expanded.remove(ch.id);
                    }),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
