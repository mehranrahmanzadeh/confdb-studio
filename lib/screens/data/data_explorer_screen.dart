import 'package:flutter/material.dart';

import '../../data/confdb_repository.dart';
import '../../data/models.dart';
import '../../shell/app_shell.dart';
import '../../state/app_controller.dart';
import '../../state/app_scope.dart';
import '../../theme/app_theme.dart';
import '../../widgets/app_icons.dart';
import '../../widgets/common.dart';
import '../../domain/access.dart';
import '../../theme/confdb_theme.dart';
import '../../util/format.dart';
import '../../widgets/account_name.dart';
import '../../widgets/loader.dart';
import '../../widgets/status_badge.dart';
import '../../widgets/code_text.dart';
import '../snaps/custodian_guide.dart';
import 'entry_detail.dart';
import 'view_values.dart';
import '../../state/account_names.dart';

/// Everything the explorer needs besides the values themselves.
class ExplorerContext {
  const ExplorerContext(this.schemas, this.snaps);
  final List<ConfdbSchema> schemas;
  final List<SnapInfo> snaps;

  List<ViewRef> get views => [
    for (final s in schemas)
      for (final v in s.views) s.id.view(v.name),
  ];

  ConfdbSchema? schema(SchemaId id) => schemas.where((s) => s.id == id).firstOrNull;

  /// First writable view of a non-built-in schema: where operators usually start.
  ViewRef? get defaultView {
    for (final s in schemas.where((s) => !s.builtIn)) {
      for (final v in s.views) {
        if (v.rules.any((r) => r.access.canWrite)) return s.id.view(v.name);
      }
    }
    return views.firstOrNull;
  }
}

Future<ExplorerContext> _loadContext(ConfdbRepository repo) async {
  final r = await Future.wait([repo.listSchemas(), repo.listSnaps()]);
  return ExplorerContext(r[0] as List<ConfdbSchema>, r[1] as List<SnapInfo>);
}

/// 7.6 Data explorer: browse and edit values through a view.
class DataExplorerScreen extends StatelessWidget {
  const DataExplorerScreen({super.key, required this.route});
  final DataRoute route;

  @override
  Widget build(BuildContext context) => Loader<ExplorerContext>(
    load: _loadContext,
    loading: (context) => const Padding(
      padding: EdgeInsets.all(24),
      child: TableSkeleton(message: 'Loading views from snapd…', columns: [3, 2, 5, 2], rows: [0.5, 0.7, 0.4, 0.6]),
    ),
    error: (context, e, retry) => Padding(
      padding: const EdgeInsets.all(24),
      child: LoadErrorMessage(title: 'Couldn’t load views', error: e, onRetry: retry, command: 'systemctl status snapd.service'),
    ),
    builder: (context, ctx, reload) => _Explorer(route: route, ctx: ctx, onReloadContext: reload),
  );
}

class _Explorer extends StatefulWidget {
  const _Explorer({required this.route, required this.ctx, required this.onReloadContext});
  final DataRoute route;
  final ExplorerContext ctx;

  /// Re-reads schemas and snaps (keeping what's on screen meanwhile).
  final VoidCallback onReloadContext;

  @override
  State<_Explorer> createState() => _ExplorerState();
}

class _ExplorerState extends State<_Explorer> {
  late final _search = TextEditingController(text: widget.route.query ?? '');

  /// Bumped to re-read values; part of the values loader's key.
  int _generation = 0;
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(onResume: _reload);

  /// Re-reads schemas and values from snapd, e.g. after a revision was
  /// acknowledged outside the app. Staged edits and the search are kept.
  void _reload() {
    widget.onReloadContext();
    setState(() => _generation++);
  }

  @override
  void initState() {
    super.initState();
    _lifecycle; // reload when the window comes back to the foreground
    _search.addListener(() => setState(() {}));
    final r = widget.route;
    if (r.view == null) {
      final v = widget.ctx.defaultView;
      if (v != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) context.app.replace(DataRoute(view: v, query: r.query));
        });
      }
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final route = widget.route;
    final view = route.view ?? widget.ctx.defaultView;
    final compact = isCompact(context);
    final query = _search.text.trim();

    final tree = _ViewTree(ctx: widget.ctx, view: view, search: _search, query: route.query);

    Widget body;
    if (view == null) {
      body = Padding(
        padding: const EdgeInsets.all(24),
        child: EmptyState(
          icon: AppIcons.data,
          title: 'No views on this device',
          body: const Text('Acknowledge a schema to read and write values through its views.'),
          actions: [SecondaryButton(label: 'Go to schemas', onPressed: () => app.go(const SchemasRoute()))],
        ),
      );
    } else {
      body = Loader<ViewSnapshot>(
        key: ValueKey('view:${view.path}:$_generation'),
        load: (repo) => repo.readView(view),
        loading: (context) =>
            _split(compact, const TableSkeleton(message: 'Reading values…', columns: [3, 2, 5, 2], rows: [0.5, 0.7, 0.4, 0.6]), null),
        error: (context, e, retry) => _split(
          compact,
          isNoCustodian(e)
              ? _NoCustodian(view: view, error: e, ctx: widget.ctx, onRetry: retry)
              : LoadErrorMessage(title: 'Couldn’t read ${view.path}', error: e, onRetry: retry, command: 'snap get ${view.path}'),
          null,
        ),
        builder: (context, snap, reload) {
          final selected =
              snap.entries.where((e) => e.key == route.key).firstOrNull ??
              (query.isEmpty ? null : snap.entries.where((e) => matchesQuery(e, query)).firstOrNull) ??
              snap.entries.firstOrNull;
          return ListenableBuilder(
            listenable: context.staging,
            builder: (context, _) => _split(
              compact,
              ViewValues(
                snapshot: snap,
                selected: selected?.key,
                query: query,
                compact: compact,
                ctx: widget.ctx,
                onSelect: (key) => app.replace(DataRoute(view: view, key: key, query: route.query)),
                onReload: reload,
                onEditSibling: (ref) => app.go(DataRoute(view: ref)),
              ),
              snap.isEmpty || selected == null
                  ? null
                  : EntryDetail(key: ValueKey('${view.path}/${selected.key}'), snapshot: snap, entry: selected, ctx: widget.ctx),
            ),
          );
        },
      );
    }

    final c = context.colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          width: compact ? 220 : 260,
          decoration: BoxDecoration(
            border: Border(right: BorderSide(color: c.outlineVariant)),
          ),
          child: tree,
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (view != null) _ViewHeader(ctx: widget.ctx, view: view, onReload: _reload),
              Expanded(child: body),
            ],
          ),
        ),
      ],
    );
  }

  /// Values on the left with the detail panel on the right, or stacked when compact.
  Widget _split(bool compact, Widget values, Widget? detail) {
    final c = context.colors;
    final valuesPad = Padding(padding: const EdgeInsets.fromLTRB(24, 16, 24, 24), child: values);
    if (compact) {
      return SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            valuesPad,
            if (detail != null)
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: c.surfaceContainerLow,
                  border: Border(top: BorderSide(color: c.outlineVariant)),
                ),
                child: detail,
              ),
          ],
        ),
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: SingleChildScrollView(child: valuesPad)),
        if (detail != null)
          Container(
            width: 380,
            decoration: BoxDecoration(
              color: c.surfaceContainerLow,
              border: Border(left: BorderSide(color: c.outlineVariant)),
            ),
            child: SingleChildScrollView(padding: const EdgeInsets.all(20), child: detail),
          ),
      ],
    );
  }
}

/// Matches keys and storage paths, case-insensitively.
bool matchesQuery(ViewEntry e, String q) {
  final l = q.toLowerCase();
  return e.key.toLowerCase().contains(l) || e.rule.storage.toLowerCase().contains(l);
}

/// Every view on the device, by schema, with a key search across all of
/// them: each view shows how many of its keys match.
class _ViewTree extends StatelessWidget {
  const _ViewTree({required this.ctx, required this.view, required this.search, required this.query});

  final ExplorerContext ctx;
  final ViewRef? view;
  final TextEditingController search;
  final String? query;

  static int _matches(ViewDef? def, String q) => def?.rules.where((r) => r.request.contains(q) || r.storage.contains(q)).length ?? 0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final app = context.app;
    final q = search.text.trim();
    final schemas = [...ctx.schemas.where((s) => !s.builtIn), ...ctx.schemas.where((s) => s.builtIn)];
    final hits = q.isEmpty ? 0 : ctx.views.where((ref) => _matches(ctx.schema(ref.schemaId)?.view(ref.view), q) > 0).length;
    return Semantics(
      container: true,
      label: 'Views',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 16, 12, 8),
            child: TextField(
              controller: search,
              style: context.text.bodyMedium?.mono,
              decoration: InputDecoration(
                labelText: 'Search keys in all views',
                helperText: q.isEmpty
                    ? 'Keys and storage paths'
                    : (hits == 0 ? 'No view has a match' : 'Matches in ${plural(hits, 'view')}'),
                isDense: true,
                prefixIcon: const Icon(AppIcons.search, size: 20),
                suffixIcon: q.isEmpty
                    ? null
                    : IconButton(tooltip: 'Clear search', onPressed: search.clear, icon: const Icon(AppIcons.close)),
              ),
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 16),
              children: [
                for (final s in schemas) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Row(
                      children: [
                        Flexible(
                          child: AccountPath(
                            s.id.path,
                            style: context.text.labelLarge?.mono.copyWith(color: c.onSurfaceVariant, fontWeight: FontWeight.w600),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (s.builtIn) ...[const SizedBox(width: 6), Icon(AppIcons.lock, size: 14, color: c.onSurfaceVariant)],
                      ],
                    ),
                  ),
                  for (final v in s.views)
                    _ViewRow(
                      def: v,
                      selected: view == s.id.view(v.name),
                      matches: q.isEmpty ? null : _matches(v, q),
                      onTap: () => app.replace(DataRoute(view: s.id.view(v.name), query: query)),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ViewRow extends StatelessWidget {
  const _ViewRow({required this.def, required this.selected, required this.matches, required this.onTap});
  final ViewDef def;
  final bool selected;

  /// Keys matching the search; null without one.
  final int? matches;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final dim = matches == 0;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: Material(
        color: selected ? c.surfaceContainerHighest : Colors.transparent,
        borderRadius: BorderRadius.circular(ConfdbRadii.field),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(ConfdbRadii.field),
          child: Semantics(
            button: true,
            selected: selected,
            label: 'View ${def.name}',
            excludeSemantics: true,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 10, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      def.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.text.bodyMedium?.mono.copyWith(
                        fontWeight: selected ? FontWeight.w600 : null,
                        color: dim ? c.onSurfaceVariant : null,
                      ),
                    ),
                  ),
                  if (matches != null && matches! > 0)
                    CountPill(matches!, semanticLabel: plural(matches!, 'match', 'matches'))
                  else
                    Text(def.access.short, style: context.text.labelSmall?.mono.copyWith(color: c.onSurfaceVariant)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The selected view: its path, access, summary and custodian.
class _ViewHeader extends StatelessWidget {
  const _ViewHeader({required this.ctx, required this.view, required this.onReload});
  final ExplorerContext ctx;
  final ViewRef view;
  final VoidCallback onReload;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final def = ctx.schema(view.schemaId)?.view(view.view);
    final custodian = custodianOf(view, ctx.snaps);
    final muted = context.text.bodySmall?.copyWith(color: c.onSurfaceVariant);
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 16, 16, 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.outlineVariant)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(context.aliased(view.path), style: context.text.titleMedium?.mono.copyWith(fontWeight: FontWeight.w600)),
                    ),
                    if (def != null)
                      StatusBadge.neutral(def.access.label, icon: def.access == RuleAccess.readWrite ? AppIcons.readWrite : AppIcons.eye),
                    if (custodian != null)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(AppIcons.shield, size: 14, color: c.onSurfaceVariant),
                          const SizedBox(width: 4),
                          Text('custodian ', style: muted),
                          Text(custodian.snap, style: muted?.mono),
                          if (!custodian.state.isConnected) Text(' · not connected', style: muted?.copyWith(color: context.status.warning)),
                        ],
                      ),
                  ],
                ),
                if (def?.summary case final summary? when summary.isNotEmpty) ...[const SizedBox(height: 2), Text(summary, style: muted)],
              ],
            ),
          ),
          IconButton(tooltip: 'Reload schemas and values from snapd', onPressed: onReload, icon: const Icon(AppIcons.retry)),
        ],
      ),
    );
  }
}

/// snapd refuses to read a view while none of its custodian snaps is
/// connected (`cannot read confdb view …: no custodian snap connected`).
bool isNoCustodian(Object e) => '$e'.contains('no custodian snap connected');

/// Not a failure of the app or snapd: the view needs a custodian connected
/// before anything can be read through it.
class _NoCustodian extends StatelessWidget {
  const _NoCustodian({required this.view, required this.error, required this.ctx, required this.onRetry});
  final ViewRef view;
  final Object error;
  final ExplorerContext ctx;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final schema = ctx.schema(view.schemaId);
    return InlineMessage(
      kind: MessageKind.warning,
      large: true,
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
      title: 'Warning · No custodian snap connected',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CodeText(
            context.aliased(
              'snapd reads `${view.path}` only while a custodian snap of it is connected. '
              'Connect one, then retry.',
            ),
          ),
          const SizedBox(height: 8),
          CodeText(context.aliased('$error'), style: context.text.bodySmall?.mono),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OnContainerButton(label: 'Retry', icon: AppIcons.retry, onPressed: onRetry),
              if (schema != null && !schema.builtIn)
                OnContainerButton(
                  label: 'How to connect a custodian',
                  icon: AppIcons.help,
                  outlined: false,
                  onPressed: () => showCustodianGuide(context, schema: schema, snaps: ctx.snaps),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
