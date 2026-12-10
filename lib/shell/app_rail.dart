import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../state/app_controller.dart';
import '../state/app_scope.dart';
import '../theme/app_theme.dart';
import '../widgets/app_icons.dart';
import 'account_button.dart';
import 'help_button.dart';
import 'product_tour.dart';

/// The destinations: Home, Schemas, Data, Snaps, Remote (with the number of
/// requests waiting for devices), Activity and Keys. Icons only (with
/// tooltips) when compact. snapd's status lives in the status bar.
class AppRail extends StatelessWidget {
  const AppRail({super.key, required this.selected, required this.onSelected, required this.compact});

  final Destination selected;
  final ValueChanged<Destination> onSelected;
  final bool compact;

  static const _items = [
    (Destination.home, 'Home', AppIcons.home, AppIcons.homeSelected),
    (Destination.schemas, 'Schemas', AppIcons.schemas, AppIcons.schemasSelected),
    (Destination.data, 'Data', AppIcons.data, AppIcons.dataSelected),
    (Destination.snaps, 'Snaps', AppIcons.access, AppIcons.accessSelected),
    (Destination.remote, 'Remote', AppIcons.remote, AppIcons.remoteSelected),
    (Destination.activity, 'Activity', AppIcons.activity, AppIcons.activitySelected),
    (Destination.keys, 'Keys', AppIcons.key, AppIcons.keySelected),
  ];

  static const _tourCopy = {
    Destination.schemas: ('Schemas', 'Every schema you own or can see lives here, local and Snap Store alike.'),
    Destination.data: ('Data', 'Browse and edit the live confdb data behind each view.'),
    Destination.snaps: ('Snaps', 'See which snaps plug which views, connect them, and find out why one can’t reach a value.'),
    Destination.remote: ('Remote', 'Read and change confdb on your devices through the Snap Store\'s message service.'),
  };

  static final _tourKeys = {
    Destination.schemas: TourKeys.railSchema,
    Destination.data: TourKeys.railData,
    Destination.snaps: TourKeys.railSnaps,
    Destination.remote: TourKeys.railRemote,
  };

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final remote = context.app.remoteEnabled;
    final items = [
      for (final i in _items)
        if (remote || i.$1 != Destination.remote) i,
    ];
    Widget icon(Destination d, IconData i, String label) {
      Widget glyph = Icon(i);
      if (d == Destination.remote) glyph = _RemoteBadge(child: glyph);
      final plain = compact ? Tooltip(message: label, child: glyph) : glyph;
      final copy = _tourCopy[d];
      if (copy == null) return plain;
      final (title, description) = copy;
      return tourShowcase(context, key: _tourKeys[d]!, title: title, description: description, child: plain);
    }

    return Container(
      decoration: BoxDecoration(
        border: Border(right: BorderSide(color: c.outlineVariant)),
      ),
      child: _DestinationCursor(
        child: NavigationRail(
          minWidth: compact ? 72 : 88,
          groupAlignment: -1,
          trailing: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AccountButton(compact: compact),
              HelpButton(compact: compact),
              const SizedBox(height: 8),
            ],
          ),
          trailingAtBottom: true,
          labelType: compact ? NavigationRailLabelType.none : NavigationRailLabelType.all,
          selectedIndex: items.indexWhere((i) => i.$1 == selected),
          onDestinationSelected: (i) => onSelected(items[i].$1),
          selectedLabelTextStyle: context.text.labelMedium?.copyWith(fontWeight: FontWeight.w700, color: c.onSurface, letterSpacing: 0.5),
          unselectedLabelTextStyle: context.text.labelMedium?.copyWith(color: c.onSurfaceVariant, letterSpacing: 0.5),
          destinations: [
            for (final (d, label, i, sel) in items)
              NavigationRailDestination(icon: icon(d, i, label), selectedIcon: icon(d, sel, label), label: Text(label)),
          ],
        ),
      ),
    );
  }
}

/// The number of requests still waiting for a device.
class _RemoteBadge extends StatelessWidget {
  const _RemoteBadge({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final remote = context.remote;
    return ListenableBuilder(
      listenable: remote,
      builder: (context, _) {
        final n = remote.waitingCount;
        return Badge(isLabelVisible: n > 0, label: Text('$n'), child: child);
      },
    );
  }
}

/// NavigationRail's destinations keep Flutter's desktop cursor (the arrow) and
/// take no cursor of their own. This translucent layer over the rail shows the
/// hand instead while the pointer is over one: their ink responses are the only
/// regions in the rail that ask for the plain arrow.
class _DestinationCursor extends StatefulWidget {
  const _DestinationCursor({required this.child});
  final Widget child;

  @override
  State<_DestinationCursor> createState() => _DestinationCursorState();
}

class _DestinationCursorState extends State<_DestinationCursor> {
  MouseCursor _cursor = MouseCursor.defer;

  void _hover(PointerEvent event) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, event.position, View.of(context).viewId);
    final overDestination = result.path.any(
      (e) => e.target is RenderMouseRegion && (e.target as RenderMouseRegion).cursor == SystemMouseCursors.basic,
    );
    final cursor = overDestination ? SystemMouseCursors.click : MouseCursor.defer;
    if (cursor != _cursor) setState(() => _cursor = cursor);
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      widget.child,
      Positioned.fill(
        child: MouseRegion(
          hitTestBehavior: HitTestBehavior.translucent,
          cursor: _cursor,
          onHover: _hover,
          onExit: (_) => setState(() => _cursor = MouseCursor.defer),
        ),
      ),
    ],
  );
}
