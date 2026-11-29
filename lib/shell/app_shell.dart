import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../state/app_controller.dart';
import '../state/app_scope.dart';
import '../state/staging_controller.dart';
import '../widgets/common.dart';
import '../util/format.dart';
import 'app_rail.dart';
import 'command_palette.dart';
import 'pending_tray.dart';
import 'screen_host.dart';
import 'status_bar.dart';

/// Below this width the rail shows icons only and screens stack their panes.
const compactBreakpoint = 1200.0;

bool isCompact(BuildContext context) => MediaQuery.sizeOf(context).width < compactBreakpoint;

/// Rail + content + pending tray, over the status bar. Ctrl+K opens the
/// command palette anywhere.
class AppShell extends StatelessWidget {
  const AppShell({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final staging = context.staging;
    return Scaffold(
      body: _PaletteShortcut(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: _body(app, staging)),
            const StatusBar(),
          ],
        ),
      ),
    );
  }

  Widget _body(AppController app, StagingController staging) {
    return ListenableBuilder(
      listenable: Listenable.merge([app, staging]),
      builder: (context, _) {
        final compact = isCompact(context);
        final route = app.route;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FocusTraversalGroup(
              child: AppRail(selected: route.destination, compact: compact, onSelected: app.goTo),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: FocusTraversalGroup(
                      child: KeyedSubtree(
                        key: ValueKey(route is AuthoringRoute ? AuthoringRoute : route.runtimeType),
                        child: buildScreen(route),
                      ),
                    ),
                  ),
                  if (!staging.isEmpty)
                    FocusTraversalGroup(
                      child: PendingTray(
                        staging: staging,
                        onReview: () => openReview(context),
                        onDiscard: () => _discard(context, staging),
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  void _discard(BuildContext context, StagingController staging) {
    final saved = staging.all;
    staging.discardAll();
    showConfirmation(
      context,
      Text('Discarded ${plural(saved.length, 'staged change')}'),
      actionLabel: 'Undo',
      onAction: () => saved.forEach(staging.stage),
    );
  }
}

/// Ctrl+K opens the command palette wherever focus is, unless a dialog
/// (including the palette) is already open.
class _PaletteShortcut extends StatefulWidget {
  const _PaletteShortcut({required this.child});
  final Widget child;

  @override
  State<_PaletteShortcut> createState() => _PaletteShortcutState();
}

class _PaletteShortcutState extends State<_PaletteShortcut> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handle);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handle);
    super.dispose();
  }

  bool _handle(KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.keyK) return false;
    if (!HardwareKeyboard.instance.isControlPressed) return false;
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    showCommandPalette(context);
    return true;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
