import 'package:flutter/material.dart';

import '../../data/models.dart';
import '../../data/remote/remote_models.dart';
import '../../domain/analysis.dart';
import '../../domain/attention.dart';
import '../../shell/product_tour.dart';
import '../../state/account_names.dart';
import '../../state/app_controller.dart';
import '../../state/app_scope.dart';
import '../../theme/app_theme.dart';
import '../../theme/confdb_theme.dart';
import '../../util/format.dart';
import '../../widgets/app_icons.dart';
import '../../widgets/code_text.dart';
import '../../widgets/common.dart';
import '../../widgets/status_badge.dart';
import '../activity/change_tile.dart';
import '../store/store_login_dialog.dart';

/// Home: what needs a decision (each with its fix), what to continue, and
/// snapd's latest confdb changes. The first stop after enabling confdb and
/// on every launch, so it shows the one-time confirmation and starts the
/// first-run tour.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.route = const HomeRoute()});
  final HomeRoute route;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  @override
  void initState() {
    super.initState();
    context.workspace.load();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.route.justEnabled) {
        showConfirmation(
          context,
          const Text('Confdb enabled. `experimental.confdb=true` is now set for this system.'),
          kind: MessageKind.success,
        );
      }
      ProductTour.startIfNeeded(context, 'overview', TourKeys.overview);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scope = context.scope;
    return ListenableBuilder(
      listenable: Listenable.merge([scope.workspace, scope.store, scope.remote]),
      builder: (context, _) {
        final ws = scope.workspace;
        final header = _Header();
        final requests = scope.app.remoteEnabled ? scope.remote.allRequests : const <RemoteRequest>[];
        if (ws.error != null && !ws.loaded) {
          return PageBody(
            children: [
              header,
              LoadErrorMessage(
                title: 'Couldn’t load from snapd',
                error: ws.error!,
                onRetry: ws.reload,
                command: 'systemctl status snapd.service',
              ),
            ],
          );
        }
        final store = scope.store;
        final items = ws.loaded
            ? findAttention(
                schemas: ws.schemas!,
                drafts: ws.drafts!,
                snaps: ws.snaps!,
                requests: requests,
                storeSync: store.signedIn && store.schemas != null ? store.compare : null,
                storeRevision: (id) => store.schema(id)?.revision,
                now: scope.remote.now,
              )
            : null;
        final left = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _SectionTitle('Needs attention', count: items?.length),
            const SizedBox(height: 10),
            items == null
                ? const TableSkeleton(message: 'Checking schemas and snaps…', columns: [5, 1], rows: [0.6, 0.5, 0.4])
                : _Attention(items: items),
            const SizedBox(height: 28),
            const _SectionTitle('Continue'),
            const SizedBox(height: 10),
            if (ws.loaded) _Continue(drafts: ws.drafts!, schemas: ws.schemas!, requests: requests),
          ],
        );
        final right = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _SectionTitle(
              'Recent activity',
              action: TextButton(onPressed: () => scope.app.go(const ActivityRoute()), child: const Text('View all')),
            ),
            const SizedBox(height: 10),
            _Recent(changes: ws.changes, error: ws.changesError),
          ],
        );
        return PageBody(
          children: [
            header,
            if (ws.loaded) _Summary(schemas: ws.schemas!, drafts: ws.drafts!, snaps: ws.snaps!, attention: items!),
            if (store.session case final s? when !s.signedIn) const StoreSignInBanner(),
            LayoutBuilder(
              builder: (context, box) => box.maxWidth < 900
                  ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [left, const SizedBox(height: 28), right])
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(flex: 7, child: left),
                        const SizedBox(width: 24),
                        Expanded(flex: 5, child: right),
                      ],
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final app = context.app;
    return PageHeader(
      title: 'Home',
      trailing: tourShowcase(
        context,
        key: TourKeys.newSchema,
        title: 'New schema',
        description: 'Start from a template, or import a signed assertion you already have.',
        child: PrimaryButton(label: 'New schema', icon: AppIcons.add, onPressed: () => app.go(const OnboardingRoute(choose: true))),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title, {this.count, this.action});
  final String title;
  final int? count;
  final Widget? action;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 40,
    child: Row(
      children: [
        Semantics(header: true, child: Text(title, style: context.text.titleMedium)),
        if (count != null && count! > 0) ...[
          const SizedBox(width: 8),
          Text('$count', style: context.text.bodyMedium?.copyWith(color: context.colors.onSurfaceVariant)),
        ],
        const Spacer(),
        ?action,
      ],
    ),
  );
}

class _Attention extends StatelessWidget {
  const _Attention({required this.items});
  final List<Attention> items;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (items.isEmpty) {
      return SectionCard(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Row(
            children: [
              Icon(AppIcons.ok, color: context.status.success),
              const SizedBox(width: 12),
              const Expanded(child: Text('Nothing needs attention: schemas lint clean, plugs are connected and devices answered.')),
            ],
          ),
        ),
      );
    }
    return Semantics(
      container: true,
      label: 'Needs attention',
      child: SectionCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, item) in items.indexed) ...[if (i > 0) Divider(height: 1, color: c.outlineVariant), _AttentionRow(item)],
          ],
        ),
      ),
    );
  }
}

class _AttentionRow extends StatefulWidget {
  const _AttentionRow(this.item);
  final Attention item;

  @override
  State<_AttentionRow> createState() => _AttentionRowState();
}

class _AttentionRowState extends State<_AttentionRow> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final (IconData icon, StatusKind kind, String title, String body, Widget action) = switch (widget.item) {
      LintAttention(:final schema, :final issues, :final isDraft, :final errors) => (
        errors > 0 ? AppIcons.error : AppIcons.warning,
        errors > 0 ? StatusKind.error : StatusKind.warning,
        '`${schema.path}` ${isDraft ? 'draft ' : ''}has ${lintSummary(issues)}',
        issues.first.message,
        SecondaryButton(
          label: issues.first.view == null ? 'Open' : 'Go to rule',
          onPressed: () => app.go(SchemaEditorRoute(schema, view: issues.first.view)),
        ),
      ),
      PlugAttention(:final plug) => (
        AppIcons.access,
        StatusKind.warning,
        '`${plug.snap}` can’t reach `${plug.view.view}`',
        'Plug `${plug.id}` is declared but not connected.',
        PrimaryButton(label: 'Connect', icon: AppIcons.link, busy: _busy, onPressed: _busy ? null : () => _run(() => _connect(plug))),
      ),
      RemoteAttention(:final request, :final failed) => (
        AppIcons.remote,
        StatusKind.error,
        '${plural(failed.length, 'device')} refused a ${request.action.name.toUpperCase()} request',
        '${_names(context, failed)} · `${request.view}`',
        SecondaryButton(
          label: 'Show',
          onPressed: () => app.go(RemoteRoute(device: failed.keys.first)),
        ),
      ),
      StoreAttention(:final schema, :final sync, :final push, :final deviceRevision, :final storeRevision) => (
        push ? AppIcons.push : AppIcons.pull,
        StatusKind.info,
        push
            ? (storeRevision == null
                  ? '`${schema.path}` isn’t in the Snap Store'
                  : '`${schema.path}` rev $deviceRevision is newer than the Store’s rev $storeRevision')
            : '`${schema.path}` rev $storeRevision is in the Snap Store',
        push ? 'Signed on this device only.' : 'This device has rev $deviceRevision.',
        SecondaryButton(
          label: push ? 'Push rev $deviceRevision' : 'Install rev $storeRevision',
          busy: _busy,
          onPressed: _busy ? null : () => _run(() => _sync(schema, push: push, revision: push ? deviceRevision : storeRevision)),
        ),
      ),
    };
    final (bg, fg, _) = StatusBadge.colorsFor(context, kind);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
            child: Icon(icon, size: 18, color: fg),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CodeText(context.aliased(title), style: context.text.bodyMedium?.copyWith(fontWeight: FontWeight.w500)),
                CodeText(context.aliased(body), style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          action,
        ],
      ),
    );
  }

  String _names(BuildContext context, Map<String, DeviceRequestState> failed) {
    final devices = context.remote.devices;
    return failed.entries
        .map((e) {
          final name = devices.where((d) => d.id.id == e.key).firstOrNull?.name ?? e.key.split('.').first;
          return '$name: ${e.value.name}';
        })
        .join(', ');
  }

  Future<void> _connect(ConfdbPlug plug) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final change = await context.repo.connect(plug);
      showToast(
        messenger,
        CodeText(change.status == ChangeStatus.done ? 'Connected `${plug.id}`' : 'Couldn’t connect `${plug.id}`: ${change.error}'),
        kind: change.status == ChangeStatus.done ? MessageKind.success : MessageKind.error,
      );
    } catch (e) {
      showToast(messenger, CodeText('Couldn’t connect `${plug.id}`: $e'), kind: MessageKind.error);
    }
  }

  Future<void> _sync(SchemaId id, {required bool push, int? revision}) async {
    final store = context.store;
    final messenger = ScaffoldMessenger.of(context);
    final path = context.aliased(id.path);
    final ok = await confirmAction(
      context,
      title: CodeText(push ? 'Push `$path` rev $revision to the Snap Store?' : 'Install `$path` rev $revision from the Snap Store?'),
      action: push ? 'Push to Store' : 'Install',
      body: Text(
        push
            ? 'The Store registers the signed assertion acknowledged on this device. Registered revisions can’t be removed.'
            : 'snapd fetches the Store’s revision and acknowledges it, replacing this device’s revision for all connected snaps.',
      ),
    );
    if (!ok) return;
    try {
      await (push ? store.push(id) : store.install(id));
      showToast(
        messenger,
        CodeText(push ? 'Pushed `$path` to the Snap Store' : 'Installed `$path` from the Snap Store'),
        kind: MessageKind.success,
      );
    } catch (e) {
      showToast(messenger, CodeText('Couldn’t ${push ? 'push' : 'install'} `$path`: $e'), kind: MessageKind.error);
    }
  }
}

/// Lint counts, e.g. "1 error and 2 warnings".
String lintSummary(List<LintIssue> issues) {
  final errors = issues.where((i) => i.isError).length;
  final warnings = issues.length - errors;
  return [if (errors > 0) plural(errors, 'error'), if (warnings > 0) plural(warnings, 'warning')].join(' and ');
}

class _Continue extends StatelessWidget {
  const _Continue({required this.drafts, required this.schemas, required this.requests});
  final List<ConfdbSchema> drafts;
  final List<ConfdbSchema> schemas;
  final List<RemoteRequest> requests;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final c = context.colors;
    final now = context.remote.now;
    final waiting = requests.where((r) => r.isWaitingAt(now)).toList()..sort((a, b) => b.created.compareTo(a.created));
    final muted = context.text.bodySmall?.copyWith(color: c.onSurfaceVariant);
    final cards = <Widget>[
      for (final d in drafts)
        _Card(
          label: 'Draft of ${d.id.path}',
          onTap: () => app.go(SchemaEditorRoute(d.id)),
          children: [
            Text(d.baseRevision == null ? 'New schema · not signed yet' : 'Draft · based on rev ${d.baseRevision}', style: muted),
            const SizedBox(height: 4),
            Text(context.aliased(d.id.path), style: context.text.titleSmall?.mono),
            const SizedBox(height: 6),
            Text(_draftNote(d), style: muted),
          ],
        ),
      for (final r in waiting.take(2))
        _Card(
          label: 'Remote request to ${plural(r.devices.length, 'device')}',
          onTap: () => app.go(const RemoteRoute()),
          children: [
            Text('Remote request · sent ${shortTime(r.created)}', style: muted),
            const SizedBox(height: 4),
            Text('${r.action.name.toUpperCase()} ${context.aliased(r.view)}', style: context.text.titleSmall?.mono),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: r.responses.length / r.devices.length, minHeight: 4, borderRadius: BorderRadius.circular(2)),
            const SizedBox(height: 6),
            Text('${r.responses.length} of ${plural(r.devices.length, 'device')} answered', style: muted),
          ],
        ),
    ];
    if (cards.isEmpty) {
      return Text('No drafts or remote requests in progress.', style: muted);
    }
    return AutoGrid(minItemWidth: 240, children: cards);
  }

  String _draftNote(ConfdbSchema d) {
    final base = schemas.where((s) => s.id == d.id).firstOrNull;
    if (base == null) return plural(d.views.length, 'view');
    final lines = diffSchemas(base, d);
    final added = lines.where((l) => l.added).length;
    return lines.isEmpty ? 'No changes yet' : '$added added · ${lines.length - added} removed vs rev ${base.revision}';
  }
}

/// The Schemas and Snaps cards at the top: what there is, and what's off.
/// Built-in schemas aren't counted: they're snapd's, not the user's.
class _Summary extends StatelessWidget {
  const _Summary({required this.schemas, required this.drafts, required this.snaps, required this.attention});
  final List<ConfdbSchema> schemas;
  final List<ConfdbSchema> drafts;
  final List<SnapInfo> snaps;
  final List<Attention> attention;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final store = context.store;
    final s = context.status;
    final c = context.colors;

    final own = schemas.where((x) => !x.builtIn).toList();
    final newDrafts = drafts.where((d) => !own.any((x) => x.id == d.id)).length;
    final storeOnly = store.signedIn
        ? (store.schemas ?? const <ConfdbSchema>[])
              .where((x) => !schemas.any((y) => y.id == x.id) && !drafts.any((d) => d.id == x.id))
              .length
        : 0;
    final lint = attention.whereType<LintAttention>();
    final withErrors = lint.where((l) => l.errors > 0).length;
    final withWarnings = lint.length - withErrors;

    final plugs = [for (final x in snaps) ...x.plugs];
    final off = plugs.where((p) => !p.state.isConnected).length;
    final custodians = snaps.where((x) => x.isCustodian).length;

    return LayoutBuilder(
      builder: (context, box) {
        final cards = [
          _SummaryCard(
            icon: AppIcons.schemas,
            title: 'Schemas',
            count: own.length + newDrafts + storeOnly,
            noun: 'schema',
            details: [
              ('${own.length} on this device', null),
              if (drafts.isNotEmpty) ('${plural(drafts.length, 'draft')}${newDrafts > 0 ? ' · $newDrafts new' : ''}', s.information),
              if (storeOnly > 0) ('$storeOnly only in the Store', null),
            ],
            issue: withErrors > 0
                ? ('${plural(withErrors, 'schema')} with errors', c.error)
                : withWarnings > 0
                ? ('${plural(withWarnings, 'schema')} with warnings', s.warning)
                : ('Lint clean', s.success),
            onTap: () => app.go(SchemasRoute(filter: lint.isEmpty ? SchemaFilter.all : SchemaFilter.problems)),
          ),
          _SummaryCard(
            icon: AppIcons.access,
            title: 'Snaps',
            count: snaps.length,
            noun: 'snap',
            details: [
              (plural(plugs.length, 'confdb plug'), null),
              (plural(custodians, 'custodian'), null),
              (plural(snaps.length - custodians, 'observer'), null),
            ],
            issue: off > 0 ? ('${plural(off, 'plug')} not connected', s.warning) : ('All plugs connected', s.success),
            onTap: () => app.go(const SnapsRoute()),
          ),
        ];
        if (box.maxWidth < 640) {
          return Column(children: [cards[0], const SizedBox(height: 12), cards[1]]);
        }
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: cards[0]),
              const SizedBox(width: 16),
              Expanded(child: cards[1]),
            ],
          ),
        );
      },
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.icon,
    required this.title,
    required this.count,
    required this.noun,
    required this.details,
    required this.issue,
    required this.onTap,
  });
  final IconData icon;
  final String title;
  final int count;
  final String noun;

  /// Short facts, each with an optional color.
  final List<(String, Color?)> details;

  /// The one line that may need acting on, in its status color.
  final (String, Color) issue;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final muted = context.text.bodySmall?.copyWith(color: c.onSurfaceVariant);
    final (issueText, issueColor) = issue;
    return Semantics(
      button: true,
      label: '$title: ${plural(count, noun)}. ${[for (final d in details) d.$1].join(', ')}. $issueText',
      excludeSemantics: true,
      child: Material(
        color: c.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(ConfdbRadii.card),
          side: BorderSide(color: c.outlineVariant),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(ConfdbRadii.card),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(color: c.surfaceContainerHighest, borderRadius: BorderRadius.circular(12)),
                  child: Icon(icon, color: c.onSurfaceVariant),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: context.text.labelLarge?.copyWith(color: c.onSurfaceVariant)),
                      const SizedBox(height: 2),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Text('$count', style: context.text.headlineMedium?.copyWith(fontWeight: FontWeight.w600)),
                          const SizedBox(width: 6),
                          Text(count == 1 ? noun : '${noun}s', style: context.text.bodyMedium?.copyWith(color: c.onSurfaceVariant)),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text.rich(
                        TextSpan(
                          children: [
                            for (final (i, (text, color)) in details.indexed) ...[
                              if (i > 0) const TextSpan(text: ' · '),
                              TextSpan(
                                text: text,
                                style: color == null ? null : TextStyle(color: color),
                              ),
                            ],
                          ],
                        ),
                        style: muted,
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(color: issueColor, shape: BoxShape.circle),
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(issueText, style: context.text.bodySmall?.copyWith(color: issueColor)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Icon(AppIcons.chevronRight, color: c.onSurfaceVariant),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.children, required this.onTap, required this.label});
  final List<Widget> children;
  final VoidCallback onTap;
  final String label;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    child: Material(
      color: context.colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(ConfdbRadii.card),
        side: BorderSide(color: context.colors.outlineVariant),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(ConfdbRadii.card),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
        ),
      ),
    ),
  );
}

class _Recent extends StatelessWidget {
  const _Recent({required this.changes, required this.error});
  final List<ConfdbChange>? changes;
  final Object? error;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final list = changes;
    if (list == null) {
      if (error != null) {
        return InlineMessage(kind: MessageKind.warning, title: 'Couldn’t list snapd’s changes', body: CodeText('$error'));
      }
      return const TableSkeleton(message: 'Loading changes…', columns: [1, 4], rows: [0.6, 0.5, 0.7]);
    }
    if (list.isEmpty) {
      return Text('No confdb changes yet.', style: context.text.bodyMedium?.copyWith(color: c.onSurfaceVariant));
    }
    final app = context.app;
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, ch) in list.take(6).indexed) ...[
            if (i > 0) Divider(height: 1, color: c.outlineVariant),
            ChangeTile(
              change: ch,
              dense: true,
              onTap: () => app.go(ActivityRoute(change: ch.id)),
            ),
          ],
        ],
      ),
    );
  }
}
