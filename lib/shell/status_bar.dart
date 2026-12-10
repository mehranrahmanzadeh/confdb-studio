import 'package:flutter/material.dart';

import '../domain/attention.dart';
import '../state/account_names.dart';
import '../state/app_controller.dart';
import '../state/app_scope.dart';
import '../theme/app_theme.dart';
import '../util/format.dart';
import '../widgets/app_icons.dart';
import 'command_palette.dart';
import 'snapd_status.dart';

/// The strip along the bottom of the window: snapd, the account and Store
/// login, lint problems, staged values, remote requests still waiting, and
/// the command palette. Each count opens where it's from.
class StatusBar extends StatelessWidget {
  const StatusBar({super.key});

  @override
  Widget build(BuildContext context) {
    final scope = context.scope;
    final c = context.colors;
    return ListenableBuilder(
      listenable: Listenable.merge([scope.app, scope.staging, scope.store, scope.remote, scope.workspace]),
      builder: (context, _) {
        final app = scope.app;
        final ws = scope.workspace;
        final problems = ws.loaded
            ? countProblems(findAttention(schemas: ws.schemas!, drafts: ws.drafts!, snaps: const [], now: DateTime.now()))
            : null;
        final staged = scope.staging.count;
        final waiting = app.remoteEnabled ? scope.remote.waitingCount : 0;
        final small = context.text.labelSmall?.copyWith(color: c.onSurfaceVariant, letterSpacing: 0.2);
        final account = context.accounts?.alias(app.account) ?? app.account;
        return Semantics(
          container: true,
          label: 'Status bar',
          child: Container(
            height: 28,
            decoration: BoxDecoration(
              color: c.surfaceContainerLowest,
              border: Border(top: BorderSide(color: c.outlineVariant)),
            ),
            child: Row(
              children: [
                const _Item(child: SnapdStatus()),
                _Item(
                  tooltip: scope.store.signedIn ? 'Signed in to the Snap Store' : 'Not signed in to the Snap Store',
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(app.accountKnown ? account : 'No account', style: small),
                      const SizedBox(width: 6),
                      Icon(scope.store.signedIn ? AppIcons.storeSynced : AppIcons.storeOff, size: 14, color: c.onSurfaceVariant),
                    ],
                  ),
                ),
                if (problems != null && (problems.errors > 0 || problems.warnings > 0))
                  _Item(
                    tooltip: 'Show schemas with problems',
                    onTap: () => app.go(const SchemasRoute(filter: SchemaFilter.problems)),
                    label: '${plural(problems.errors, 'error')}, ${plural(problems.warnings, 'warning')}',
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (problems.errors > 0) ...[
                          Icon(AppIcons.error, size: 14, color: c.error),
                          const SizedBox(width: 4),
                          Text('${problems.errors}', style: small?.copyWith(color: c.error)),
                          const SizedBox(width: 8),
                        ],
                        if (problems.warnings > 0) ...[
                          Icon(AppIcons.warning, size: 14, color: context.status.warning),
                          const SizedBox(width: 4),
                          Text('${problems.warnings}', style: small?.copyWith(color: context.status.warning)),
                        ],
                      ],
                    ),
                  ),
                if (staged > 0)
                  _Item(
                    tooltip: 'Review staged changes',
                    onTap: () => app.go(const DataRoute()),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(AppIcons.edit, size: 14, color: context.status.information),
                        const SizedBox(width: 4),
                        Text('$staged staged', style: small?.copyWith(color: context.status.information)),
                      ],
                    ),
                  ),
                if (waiting > 0)
                  _Item(
                    tooltip: 'Open Remote',
                    onTap: () => app.go(const RemoteRoute()),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(AppIcons.retry, size: 14, color: c.onSurfaceVariant),
                        const SizedBox(width: 4),
                        Text('${plural(waiting, 'remote request')} waiting', style: small),
                      ],
                    ),
                  ),
                const Spacer(),
                _Item(
                  tooltip: 'Search and run commands',
                  onTap: () => showCommandPalette(context),
                  border: false,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const KeyHint('Ctrl K'),
                      const SizedBox(width: 6),
                      Text('Commands', style: small),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Item extends StatelessWidget {
  const _Item({required this.child, this.onTap, this.tooltip, this.label, this.border = true});
  final Widget child;
  final VoidCallback? onTap;
  final String? tooltip;
  final String? label;
  final bool border;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Widget w = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      alignment: Alignment.center,
      decoration: border
          ? BoxDecoration(
              border: Border(right: BorderSide(color: c.outlineVariant)),
            )
          : null,
      child: child,
    );
    if (onTap != null) {
      w = Semantics(
        button: true,
        label: label ?? tooltip,
        child: InkWell(onTap: onTap, child: w),
      );
    }
    return tooltip == null ? w : Tooltip(message: tooltip, child: w);
  }
}

/// A keyboard shortcut, e.g. `Ctrl K`.
class KeyHint extends StatelessWidget {
  const KeyHint(this.keys, {super.key});
  final String keys;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: c.surfaceContainerLow,
        border: Border.all(color: c.outlineVariant),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(keys, style: context.text.labelSmall?.mono.copyWith(color: c.onSurfaceVariant, fontSize: 11)),
    );
  }
}
