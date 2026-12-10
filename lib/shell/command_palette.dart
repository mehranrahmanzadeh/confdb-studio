import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/models.dart';
import '../data/remote/remote_models.dart';
import '../screens/schemas/schemas_section.dart';
import '../screens/store/store_login_dialog.dart';
import '../state/account_names.dart';
import '../state/app_controller.dart';
import '../state/app_scope.dart';
import '../theme/app_theme.dart';
import '../widgets/app_icons.dart';
import 'screen_host.dart';

/// One thing the palette can open or run.
class PaletteEntry {
  const PaletteEntry({required this.group, required this.label, required this.run, this.detail = '', this.icon, this.mono = false});

  /// "Go to", "Actions", "Schemas", "Views", "Keys", "Storage", "Snaps",
  /// "Devices".
  final String group;
  final String label;
  final String detail;
  final IconData? icon;

  /// The label is an identifier, shown in monospace.
  final bool mono;
  final void Function(BuildContext context) run;

  /// Every word of [query] appears in the label or detail.
  bool matches(String query) {
    final hay = '$label $detail'.toLowerCase();
    return query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).every(hay.contains);
  }
}

/// Ctrl+K: jump to any schema, view, key, storage path, snap or device, or
/// run a command.
Future<void> showCommandPalette(BuildContext context) => showDialog<void>(
  context: context,
  barrierColor: Colors.black54,
  builder: (_) => _Palette(entries: paletteEntries(context)),
);

/// What the palette offers, from the data already loaded.
List<PaletteEntry> paletteEntries(BuildContext context) {
  final scope = context.scope;
  final app = scope.app;
  final ws = scope.workspace;
  final accounts = context.accounts;
  String alias(String path) => accounts?.aliasIn(path) ?? path;
  final remote = app.remoteEnabled;
  final entries = <PaletteEntry>[
    for (final (d, label, icon) in [
      (Destination.home, 'Home', AppIcons.home),
      (Destination.schemas, 'Schemas', AppIcons.schemas),
      (Destination.data, 'Data', AppIcons.data),
      (Destination.snaps, 'Snaps', AppIcons.access),
      if (remote) (Destination.remote, 'Remote', AppIcons.remote),
      (Destination.activity, 'Activity', AppIcons.activity),
      (Destination.keys, 'Keys', AppIcons.key),
    ])
      PaletteEntry(group: 'Go to', label: label, icon: icon, run: (_) => app.goTo(d)),
    PaletteEntry(group: 'Actions', label: 'New schema', icon: AppIcons.add, run: (_) => app.go(const OnboardingRoute(choose: true))),
    PaletteEntry(group: 'Actions', label: 'Import schema…', icon: AppIcons.upload, run: importSchemaFromDisk),
    if (remote)
      PaletteEntry(
        group: 'Actions',
        label: 'New remote message…',
        icon: AppIcons.send,
        run: (_) => app.go(const RemoteRoute(compose: true)),
      ),
    if (!scope.staging.isEmpty) PaletteEntry(group: 'Actions', label: 'Review staged changes', icon: AppIcons.check, run: openReview),
    if (!scope.store.signedIn)
      PaletteEntry(group: 'Actions', label: 'Sign in to the Snap Store…', icon: AppIcons.signIn, run: showStoreLoginDialog),
  ];
  final schemas = <SchemaId, ConfdbSchema>{
    for (final s in ws.schemas ?? const <ConfdbSchema>[]) s.id: s,
    for (final d in ws.drafts ?? const <ConfdbSchema>[]) d.id: d,
  };
  for (final s in schemas.values) {
    entries.add(
      PaletteEntry(
        group: 'Schemas',
        label: alias(s.id.path),
        detail: s.summary,
        icon: AppIcons.schemas,
        mono: true,
        run: (_) => app.go(s.builtIn ? DataRoute(view: s.id.view(s.views.first.name)) : SchemaEditorRoute(s.id)),
      ),
    );
    final acknowledged = ws.schemas?.any((a) => a.id == s.id) ?? false;
    for (final v in s.views) {
      final ref = s.id.view(v.name);
      entries.add(
        PaletteEntry(
          group: 'Views',
          label: alias(ref.path),
          detail: v.summary ?? '',
          icon: AppIcons.views,
          mono: true,
          run: (_) => app.go(acknowledged ? DataRoute(view: ref) : SchemaEditorRoute(s.id, view: v.name)),
        ),
      );
      if (!acknowledged) continue;
      for (final r in v.rules) {
        entries.add(
          PaletteEntry(
            group: 'Keys',
            label: r.request,
            detail: alias(ref.path),
            icon: AppIcons.data,
            mono: true,
            run: (_) => app.go(DataRoute(view: ref, key: r.request)),
          ),
        );
      }
    }
    if (!s.builtIn) {
      for (final (_, path, node) in s.storage.walk()) {
        if (path.isEmpty) continue;
        entries.add(
          PaletteEntry(
            group: 'Storage',
            label: path,
            detail: '${node.typeLabel} · ${alias(s.id.path)}',
            icon: Icons.account_tree_outlined,
            mono: true,
            run: (_) => app.go(SchemaEditorRoute(s.id, focusStoragePath: path)),
          ),
        );
      }
    }
  }
  for (final snap in ws.snaps ?? const <SnapInfo>[]) {
    entries.add(
      PaletteEntry(
        group: 'Snaps',
        label: snap.name,
        detail: '${snap.plugs.length} confdb ${snap.plugs.length == 1 ? 'plug' : 'plugs'}',
        icon: AppIcons.snap,
        mono: true,
        run: (_) => app.go(SnapsRoute(snap: snap.name)),
      ),
    );
  }
  for (final d in remote ? scope.remote.devices : const <RemoteDevice>[]) {
    entries.add(
      PaletteEntry(
        group: 'Devices',
        label: d.name,
        detail: d.id.id,
        icon: AppIcons.remote,
        run: (_) => app.go(RemoteRoute(device: d.id.id)),
      ),
    );
  }
  return entries;
}

class _Palette extends StatefulWidget {
  const _Palette({required this.entries});
  final List<PaletteEntry> entries;

  @override
  State<_Palette> createState() => _PaletteState();
}

class _PaletteState extends State<_Palette> {
  final _query = TextEditingController();
  final _scroll = ScrollController();
  var _selected = 0;

  /// Without a query, only navigation and actions; with one, the best
  /// matches of every kind.
  List<PaletteEntry> get _shown {
    final q = _query.text.trim();
    if (q.isEmpty) return widget.entries.where((e) => e.group == 'Go to' || e.group == 'Actions').toList();
    return widget.entries.where((e) => e.matches(q)).take(60).toList();
  }

  @override
  void initState() {
    super.initState();
    _query.addListener(() => setState(() => _selected = 0));
  }

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _run(PaletteEntry e) {
    final nav = Navigator.of(context);
    final outer = nav.context;
    nav.pop();
    e.run(outer);
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final shown = _shown;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      setState(() => _selected = shown.isEmpty ? 0 : (_selected + 1) % shown.length);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      setState(() => _selected = shown.isEmpty ? 0 : (_selected - 1 + shown.length) % shown.length);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter && shown.isNotEmpty) {
      _run(shown[_selected.clamp(0, shown.length - 1)]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final shown = _shown;
    final rows = <Widget>[];
    String? group;
    for (final (i, e) in shown.indexed) {
      if (e.group != group) {
        group = e.group;
        rows.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 4),
            child: Text(group.toUpperCase(), style: context.text.labelSmall?.copyWith(color: c.onSurfaceVariant, letterSpacing: 0.8)),
          ),
        );
      }
      rows.add(_Row(entry: e, selected: i == _selected, onTap: () => _run(e), onHover: () => setState(() => _selected = i)));
    }
    return Align(
      alignment: const Alignment(0, -0.6),
      child: Material(
        color: c.surfaceContainerHigh,
        elevation: 12,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640, maxHeight: 520),
          child: Focus(
            onKeyEvent: _key,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _query,
                  autofocus: true,
                  style: context.text.titleMedium,
                  decoration: InputDecoration(
                    hintText: 'Jump to a schema, view, key, snap or device, or run a command',
                    prefixIcon: const Icon(AppIcons.search),
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(vertical: 18),
                  ),
                ),
                Divider(height: 1, color: c.outlineVariant),
                Flexible(
                  child: shown.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text('Nothing matches', style: TextStyle(color: c.onSurfaceVariant)),
                        )
                      : ListView(controller: _scroll, shrinkWrap: true, padding: const EdgeInsets.only(bottom: 8), children: rows),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.entry, required this.selected, required this.onTap, required this.onHover});
  final PaletteEntry entry;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onHover;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = context.text.bodyMedium;
    return MouseRegion(
      onEnter: (_) => onHover(),
      child: InkWell(
        onTap: onTap,
        child: Container(
          color: selected ? c.surfaceContainerHighest : null,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
          child: Row(
            children: [
              Icon(entry.icon ?? AppIcons.chevronRight, size: 18, color: c.onSurfaceVariant),
              const SizedBox(width: 12),
              Flexible(
                child: Text(entry.label, style: entry.mono ? label?.mono : label, overflow: TextOverflow.ellipsis),
              ),
              if (entry.detail.isNotEmpty) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    entry.detail,
                    style: context.text.bodySmall?.copyWith(color: c.onSurfaceVariant),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ] else
                const Spacer(),
            ],
          ),
        ),
      ),
    );
  }
}
