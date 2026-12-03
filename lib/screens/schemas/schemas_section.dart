import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../data/models.dart';
import '../../domain/analysis.dart';
import '../../domain/drafts.dart';
import '../../state/app_controller.dart';
import '../../state/app_scope.dart';
import '../../theme/app_theme.dart';
import '../../theme/confdb_theme.dart';
import '../../util/format.dart';
import '../../widgets/app_icons.dart';
import '../../widgets/common.dart';
import '../../widgets/domain_badges.dart';
import '../../widgets/fields.dart';
import '../../widgets/status_badge.dart';
import 'assertion_dialog.dart';
import '../snaps/custodian_guide.dart';
import '../../state/account_names.dart';
import '../../widgets/account_name.dart';
import '../../domain/store_sync.dart';
import '../../state/store_controller.dart';
import '../../widgets/code_text.dart';
import '../../widgets/cli_disclosure.dart';

/// What the schemas section shows: acknowledged schemas, local drafts that
/// count as drafts (see [pendingDrafts]), and the snaps plugging them (for
/// custodians).
class SchemasData {
  const SchemasData(this.schemas, this.drafts, this.snaps);
  final List<ConfdbSchema> schemas;
  final List<ConfdbSchema> drafts;
  final List<SnapInfo> snaps;
}

/// Where a schema stands: its local draft, the revision acknowledged on this
/// device, and the Snap Store's.
class SchemaFacts {
  const SchemaFacts({
    required this.draft,
    required this.device,
    required this.store,
    required this.sync,
    required this.issues,
    required this.draftChanges,
  });
  final ConfdbSchema? draft;
  final ConfdbSchema? device;
  final ConfdbSchema? store;
  final StoreSync sync;

  /// Lint of the draft, or of the device's revision without one.
  final List<LintIssue> issues;

  /// Differences between the draft and the device's revision; 0 for a draft
  /// of a new schema.
  final int draftChanges;

  int get errors => issues.where((i) => i.isError).length;

  /// The device and the Store disagree.
  bool get outOfSync =>
      const {StoreSync.notInStore, StoreSync.storeOnly, StoreSync.storeNewer, StoreSync.deviceNewer, StoreSync.differs}.contains(sync);
}

SchemaFacts schemaFacts(ConfdbSchema s, SchemasData data, StoreController store) {
  final draft = data.drafts.where((d) => d.id == s.id).firstOrNull;
  final device = data.schemas.where((d) => d.id == s.id).firstOrNull;
  final local = draft ?? device;
  return SchemaFacts(
    draft: draft,
    device: device,
    store: store.schema(s.id),
    sync: s.builtIn ? StoreSync.unknown : store.compare(s.id, device),
    issues: local == null || local.builtIn ? const [] : lintSchema(local),
    draftChanges: draft == null || device == null ? 0 : diffSchemas(device, draft).length,
  );
}

/// Picks an assertion or JSON draft and imports it, then opens the editor.
Future<void> importSchemaFromDisk(BuildContext context) async {
  final scope = context.scope;
  final file = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(label: 'Schemas', extensions: ['assert', 'json']),
      XTypeGroup(label: 'All files'),
    ],
  );
  if (file == null) return;
  try {
    final content = await file.readAsString();
    if (!context.mounted) return;
    final confirmed = await showSchemaImportPreview(context, fileName: file.name, content: content);
    if (!confirmed || !context.mounted) return;
    final draft = await scope.repository.importSchema(file.path);
    scope.app.go(SchemaEditorRoute(draft.id));
  } catch (e) {
    if (context.mounted) showConfirmation(context, Text('Couldn’t import ${file.name}: $e'), kind: MessageKind.error);
  }
}

/// Shows the original file, including its body and signature, before importing.
Future<bool> showSchemaImportPreview(BuildContext context, {required String fileName, required String content}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Import schema'),
        content: SizedBox(
          width: 800,
          height: 560,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(fileName),
              const SizedBox(height: 12),
              const Text('Review the full file before importing it as a local draft.'),
              const SizedBox(height: 12),
              Expanded(
                child: SingleChildScrollView(child: MonoText(content, selectable: true, style: context.text.bodySmall)),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Import')),
        ],
      ),
    ) ??
    false;

/// The schemas table: search, quick filters, each schema's lifecycle (draft →
/// this device → Snap Store), and per-schema actions. Shows a skeleton while
/// [data] is null.
class SchemasSection extends StatefulWidget {
  const SchemasSection({super.key, required this.data, this.filter = SchemaFilter.all});
  final SchemasData? data;
  final SchemaFilter filter;

  @override
  State<SchemasSection> createState() => _SchemasSectionState();
}

class _SchemasSectionState extends State<SchemasSection> {
  final _search = TextEditingController();
  late SchemaFilter _filter = widget.filter;

  @override
  void didUpdateWidget(SchemasSection old) {
    super.didUpdateWidget(old);
    if (old.filter != widget.filter) _filter = widget.filter;
  }

  @override
  void initState() {
    super.initState();
    _search.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    return ListenableBuilder(
      listenable: context.store,
      builder: (context, _) => Semantics(
        container: true,
        label: 'Schemas',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _toolbar(context, data),
            const SizedBox(height: 16),
            if (data == null)
              const TableSkeleton(message: 'Loading schemas from snapd…', columns: [3, 5, 1, 2, 2], rows: [0.7, 0.55, 0.4, 0.65, 0.5])
            else ...[
              if (_storeMessage(context) case final message?) ...[message, const SizedBox(height: 16)],
              _body(context, data),
            ],
          ],
        ),
      ),
    );
  }

  Widget _toolbar(BuildContext context, SchemasData? data) {
    final c = context.colors;
    final all = data == null ? const <ConfdbSchema>[] : _merged(data);
    int count(SchemaFilter f) => data == null ? 0 : all.where((s) => _passes(f, schemaFacts(s, data, context.store))).length;
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.spaceBetween,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 300,
              child: TextField(
                controller: _search,
                enabled: data != null,
                decoration: InputDecoration(
                  hintText: 'Search schemas',
                  prefixIcon: const Icon(AppIcons.search),
                  contentPadding: const EdgeInsets.symmetric(vertical: 11),
                  filled: false,
                  border: UnderlineInputBorder(borderSide: BorderSide(color: c.outlineVariant)),
                  enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.outlineVariant)),
                  disabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.outlineVariant)),
                  focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.primary, width: 2)),
                ),
              ),
            ),
            SegmentedButton<SchemaFilter>(
              showSelectedIcon: false,
              segments: [
                for (final (f, label) in const [
                  (SchemaFilter.all, 'All'),
                  (SchemaFilter.drafts, 'Drafts'),
                  (SchemaFilter.problems, 'Problems'),
                  (SchemaFilter.outOfSync, 'Out of sync'),
                ])
                  ButtonSegment(value: f, label: Text(data == null ? label : '$label ${count(f)}')),
              ],
              selected: {_filter},
              onSelectionChanged: data == null ? null : (v) => setState(() => _filter = v.first),
            ),
          ],
        ),
        if (context.store.signedIn)
          SecondaryButton(
            label: 'Refresh Store',
            icon: AppIcons.retry,
            busy: context.store.loading,
            onPressed: context.store.reloadSchemas,
          ),
      ],
    );
  }

  static bool _passes(SchemaFilter f, SchemaFacts facts) => switch (f) {
    SchemaFilter.all => true,
    SchemaFilter.drafts => facts.draft != null,
    SchemaFilter.problems => facts.issues.isNotEmpty,
    SchemaFilter.outOfSync => facts.outOfSync,
  };

  /// Why the Store stage can't be compared: the Store failed. Being signed
  /// out is explained on Home (and by each row's Store badge).
  Widget? _storeMessage(BuildContext context) {
    final store = context.store;
    if (store.signedIn && store.error != null && store.schemas == null) {
      return InlineMessage(
        kind: MessageKind.warning,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        title: 'Couldn’t load schemas from the Snap Store',
        body: CodeText('${store.error} Schemas on this device are shown.'),
        actions: [OnContainerButton(label: 'Retry', icon: AppIcons.retry, onPressed: store.reloadSchemas)],
      );
    }
    return null;
  }

  /// Acknowledged schemas, with drafts of new schemas and schemas only in
  /// the Snap Store appended.
  List<ConfdbSchema> _merged(SchemasData d) {
    final local = [
      ...d.schemas,
      for (final draft in d.drafts)
        if (!d.schemas.any((s) => s.id == draft.id)) draft,
    ];
    return [
      ...local,
      for (final s in context.store.schemas ?? const <ConfdbSchema>[])
        if (!local.any((l) => l.id == s.id)) s,
    ];
  }

  Widget _body(BuildContext context, SchemasData data) {
    final app = context.app;
    final all = _merged(data);
    if (all.isEmpty) {
      return EmptyState(
        icon: AppIcons.schemas,
        title: 'No schemas yet',
        body: const Text(
          'A schema defines the typed settings snaps can read and write. Import a signed assertion, or create one from a template.',
        ),
        actions: [
          SecondaryButton(label: 'Import', icon: AppIcons.upload, onPressed: () => importSchemaFromDisk(context)),
          PrimaryButton(label: 'Create schema', icon: AppIcons.add, onPressed: () => app.go(const OnboardingRoute(choose: true))),
        ],
        command: 'sudo snap ack network.assert',
      );
    }
    final q = _search.text.trim().toLowerCase();
    final shown = all.where((s) {
      if (q.isNotEmpty && !s.id.path.toLowerCase().contains(q) && !s.summary.toLowerCase().contains(q)) return false;
      return _passes(_filter, schemaFacts(s, data, context.store));
    }).toList();
    if (shown.isEmpty) {
      return EmptyState(
        icon: AppIcons.search,
        title: 'No schemas match',
        body: Text('${plural(all.length, 'schema')} in total.'),
        actions: [
          SecondaryButton(
            label: 'Show all',
            onPressed: () => setState(() {
              _search.clear();
              _filter = SchemaFilter.all;
            }),
          ),
        ],
      );
    }
    final groups = <String, List<ConfdbSchema>>{};
    for (final s in shown) {
      groups.putIfAbsent(s.id.account, () => []).add(s);
    }
    return _SchemaTable(groups: groups, data: data, store: context.store);
  }
}

class _SchemaTable extends StatefulWidget {
  const _SchemaTable({required this.groups, required this.data, required this.store});
  final Map<String, List<ConfdbSchema>> groups;
  final SchemasData data;
  final StoreController store;

  @override
  State<_SchemaTable> createState() => _SchemaTableState();
}

class _SchemaTableState extends State<_SchemaTable> {
  final _collapsed = <String>{};

  SchemasData get data => widget.data;
  StoreController get store => widget.store;

  @override
  Widget build(BuildContext context) {
    final groups = widget.groups;
    final c = context.colors;
    final head = tableHeaderStyle(context);
    Widget cells(List<Widget> w) => Row(
      children: [
        Expanded(flex: 10, child: w[0]),
        const SizedBox(width: 16),
        Expanded(flex: 14, child: w[1]),
        const SizedBox(width: 16),
        SizedBox(width: 470, child: w[2]),
        const SizedBox(width: 16),
        Expanded(flex: 10, child: w[3]),
        SizedBox(width: 40, child: w[4]),
      ],
    );

    return Semantics(
      label: 'Schemas by account',
      container: true,
      child: SectionCard(
        child: MinWidthScroll(
          minWidth: 1100,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                constraints: const BoxConstraints(minHeight: 48),
                padding: const EdgeInsets.symmetric(horizontal: 20),
                alignment: Alignment.centerLeft,
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: c.outlineVariant)),
                ),
                child: cells([
                  for (final h in ['Name', 'Summary', 'Lifecycle', 'Custodian']) Text(h, style: head),
                  const SizedBox.shrink(),
                ]),
              ),
              for (final g in groups.entries) ...[
                InkWell(
                  onTap: () => setState(() {
                    if (!_collapsed.add(g.key)) _collapsed.remove(g.key);
                  }),
                  child: GroupHeaderRow(
                    minHeight: 40,
                    child: Row(
                      children: [
                        Semantics(
                          button: true,
                          label: '${_collapsed.contains(g.key) ? 'Expand' : 'Collapse'} ${g.key}',
                          excludeSemantics: true,
                          child: Icon(
                            _collapsed.contains(g.key) ? AppIcons.chevronRight : AppIcons.expand,
                            size: 18,
                            color: c.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 4),
                        AccountName(g.key, style: context.text.bodyMedium?.mono.copyWith(fontWeight: FontWeight.w600)),
                        const SizedBox(width: 8),
                        Text(
                          g.value.every((s) => s.builtIn)
                              ? '${plural(g.value.length, 'schema')} · built-in, read-only'
                              : plural(g.value.length, 'schema'),
                          style: context.text.bodySmall?.copyWith(color: c.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ),
                if (!_collapsed.contains(g.key))
                  for (final s in g.value) _row(context, s, cells),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, ConfdbSchema s, Widget Function(List<Widget>) cells) {
    final c = context.colors;
    final facts = schemaFacts(s, data, store);
    final draft = facts.draft;
    final device = facts.device;
    // Listed only because the Snap Store has it.
    final storeOnly = device == null && draft == null;
    final custodians = custodiansOf(s.id, data.snaps);
    final open = s.builtIn || storeOnly ? null : () => context.app.go(SchemaEditorRoute(s.id));
    final inStore = store.schema(s.id);
    final sync = store.compare(s.id, device);
    final busy = store.busy(s.id);
    final canPush =
        store.signedIn &&
        !busy &&
        device?.revision != null &&
        const {StoreSync.notInStore, StoreSync.deviceNewer, StoreSync.differs}.contains(sync);
    final canInstall = store.signedIn && !busy && const {StoreSync.storeOnly, StoreSync.storeNewer, StoreSync.differs}.contains(sync);
    final canOpenDraft = canInstall && draft == null && inStore != null;
    // The Store's assertion is worth a separate look only when it isn't the
    // one this device has.
    final storeAssertion = store.signedIn && inStore != null && (device?.revision == null || sync != StoreSync.inSync);
    final actions = <PopupMenuEntry<void>>[
      if (device?.revision != null)
        _menuItem(icon: AppIcons.verified, label: 'View signed assertion', onTap: () => showSignedAssertion(context, s.id)),
      if (storeAssertion)
        _menuItem(
          icon: AppIcons.store,
          label: 'View Store’s signed assertion',
          onTap: () => showSignedAssertion(context, s.id, fromStore: true),
        ),
      if ((device?.revision != null || storeAssertion) && (canInstall || canOpenDraft || canPush || draft != null))
        const PopupMenuDivider(),
      if (canInstall)
        _menuItem(
          icon: AppIcons.pull,
          label: inStore?.revision == null ? 'Install from Store' : 'Install rev ${inStore!.revision} from Store',
          onTap: () => _install(context, s.id, device, inStore),
        ),
      if (canOpenDraft)
        _menuItem(icon: AppIcons.edit, label: 'Open Store revision as draft', onTap: () => _openDraft(context, inStore, device)),
      if (canPush) _menuItem(icon: AppIcons.push, label: 'Push rev ${device!.revision} to Store', onTap: () => _push(context, device)),
      if (draft != null) ...[
        if (canInstall || canPush) const PopupMenuDivider(),
        PopupMenuItem(
          onTap: () => _discard(context, draft),
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(AppIcons.delete, color: c.error),
            title: Text(draft.baseRevision == null ? 'Delete draft' : 'Discard draft'),
          ),
        ),
      ],
    ];
    return Container(
      constraints: const BoxConstraints(minHeight: 52),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.outlineVariant)),
      ),
      child: cells([
        Row(
          children: [
            Flexible(
              child: Align(
                alignment: Alignment.centerLeft,
                child: open == null
                    ? Text(s.id.name, style: context.text.bodyMedium?.mono.copyWith(fontWeight: FontWeight.w500))
                    : TextButton(
                        onPressed: open,
                        style: TextButton.styleFrom(
                          foregroundColor: c.onSurface,
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(0, 40),
                          textStyle: context.text.bodyMedium?.mono.copyWith(
                            fontWeight: FontWeight.w500,
                            decoration: TextDecoration.underline,
                            decorationColor: c.outlineVariant,
                          ),
                        ),
                        child: Text(s.id.name),
                      ),
              ),
            ),
            if (facts.issues.isNotEmpty) ...[const SizedBox(width: 8), _lintMark(context, facts.issues)],
          ],
        ),
        Text(s.summary, style: context.text.bodyMedium?.copyWith(color: c.onSurfaceVariant)),
        s.builtIn
            ? const Align(
                alignment: Alignment.centerLeft,
                child: StatusBadge.neutral('Built-in · provided by snapd', icon: AppIcons.lock),
              )
            : Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                runSpacing: 4,
                children: [
                  _draftStage(facts),
                  const _StageLink(),
                  _deviceStage(facts),
                  const _StageLink(),
                  _storeCell(context, s, device, inStore, sync, onPush: canPush ? () => _push(context, device!) : null),
                ],
              ),
        if (storeOnly)
          // Custodians are snaps on this device; the schema isn't here yet.
          Tooltip(
            message: 'Not installed on this device',
            child: Text('—', style: context.text.bodyMedium?.copyWith(color: c.onSurfaceVariant)),
          )
        else if (!s.builtIn && custodians.isNotEmpty)
          Text(custodians.map((p) => p.snap).toSet().join(', '), style: context.text.bodyMedium?.mono)
        else
          Align(
            alignment: Alignment.centerLeft,
            child: CustodianBadge(schema: draft ?? s, snaps: data.snaps, short: true),
          ),
        if (actions.isEmpty)
          const SizedBox.shrink()
        else
          PopupMenuButton<void>(
            tooltip: 'Actions for ${context.aliased(s.id.path)}',
            icon: const Icon(Icons.more_vert),
            itemBuilder: (_) => actions,
          ),
      ]),
    );
  }

  /// Lint problems as one icon next to the name, the details in its tooltip.
  Widget _lintMark(BuildContext context, List<LintIssue> issues) {
    final errors = issues.where((i) => i.isError).length;
    final label = lintBadge(issues).label;
    return Tooltip(
      message: '$label\n${issues.take(3).map((i) => '• ${i.message}').join('\n')}',
      child: Semantics(
        label: label,
        excludeSemantics: true,
        child: Icon(
          errors > 0 ? AppIcons.error : AppIcons.warning,
          size: 16,
          color: errors > 0 ? context.colors.error : context.status.warning,
        ),
      ),
    );
  }

  /// The local draft's stage: unsigned changes, a new schema, or none.
  /// The draft's stage. [SchemasData.drafts] holds only drafts that count
  /// (see [isPendingDraft]), so a draft here is new or has changes.
  Widget _draftStage(SchemaFacts f) {
    final draft = f.draft;
    final lint = f.errors > 0 ? ' · ${plural(f.errors, 'error')}' : '';
    if (draft == null) {
      return const Tooltip(
        message: 'No local draft',
        child: StatusBadge.neutral('No draft', icon: AppIcons.dash),
      );
    }
    if (f.device == null) {
      return Tooltip(
        message: 'Not signed yet$lint',
        child: StatusBadge.info('Local draft', icon: AppIcons.edit),
      );
    }
    return Tooltip(
      message: '${f.draftChanges == 0 ? 'Unsigned changes' : '${plural(f.draftChanges, 'change')} not signed yet'}$lint',
      child: const StatusBadge.warning('Draft changes', icon: AppIcons.edit),
    );
  }

  /// The revision acknowledged on this device.
  Widget _deviceStage(SchemaFacts f) {
    final rev = f.device?.revision;
    if (rev == null) {
      return const Tooltip(
        message: 'Not acknowledged on this device',
        child: StatusBadge.neutral('Not on device', icon: AppIcons.dash),
      );
    }
    return Tooltip(
      message: 'Signed revision $rev is acknowledged on this device',
      child: StatusBadge.success('Device · rev $rev', icon: AppIcons.verified),
    );
  }

  PopupMenuItem<void> _menuItem({required IconData icon, required String label, required VoidCallback onTap}) => PopupMenuItem(
    onTap: onTap,
    child: ListTile(contentPadding: EdgeInsets.zero, leading: Icon(icon), title: Text(label)),
  );

  /// The Snap Store column: how this device's revision compares with the Store's.
  /// [onPush] makes "Not in Store" a button that offers to push.
  Widget _storeCell(
    BuildContext context,
    ConfdbSchema s,
    ConfdbSchema? device,
    ConfdbSchema? inStore,
    StoreSync sync, {
    VoidCallback? onPush,
  }) {
    Widget tip(String message, Widget child) => Tooltip(message: message, child: child);
    if (s.builtIn) return const SizedBox.shrink();
    // The Store stage is always a badge, so the lifecycle never ends in a bare link.
    if (!store.signedIn) {
      return tip(
        'Sign in to the Snap Store to compare with its revision',
        const StatusBadge.neutral('Store · signed out', icon: AppIcons.storeOff),
      );
    }
    if (store.busy(s.id)) return const StatusBadge.running('Store · working…');
    if (store.schemas == null) {
      return store.loading
          ? const StatusBadge.running('Store · checking…')
          : tip('${store.error ?? 'Not loaded'}', const StatusBadge.neutral('Store · unavailable', icon: AppIcons.storeOff));
    }
    final theirs = inStore?.revision;
    final ours = device?.revision;
    return switch (sync) {
      // Neither this device nor the Store has a signed revision: a new draft.
      StoreSync.unknown => tip(
        'Never signed, so not in the Snap Store',
        const StatusBadge.neutral('Not in Store', icon: AppIcons.storeOff),
      ),
      StoreSync.inSync => tip(
        'The Snap Store has the same revision as this device.',
        StatusBadge.success(theirs == null ? 'In Store' : 'In Store · rev $theirs', icon: AppIcons.storeSynced),
      ),
      StoreSync.notInStore =>
        onPush == null
            ? tip(
                'Signed on this device only. Push it to register it in the Snap Store.',
                const StatusBadge.neutral('Not in Store', icon: AppIcons.storeOff),
              )
            : tip(
                'Signed on this device only. Click to push it to the Snap Store.',
                Semantics(
                  button: true,
                  child: InkWell(
                    onTap: onPush,
                    mouseCursor: WidgetStateMouseCursor.clickable,
                    borderRadius: BorderRadius.circular(ConfdbRadii.chip),
                    child: const StatusBadge.neutral('Not in Store', icon: AppIcons.storeOff),
                  ),
                ),
              ),
      StoreSync.storeOnly => tip(
        'Registered in the Snap Store, not installed on this device.',
        const StatusBadge.info('Only in Store', icon: AppIcons.store),
      ),
      StoreSync.storeNewer => tip(
        'The Snap Store has revision $theirs; this device has revision $ours.',
        StatusBadge.info('Rev $theirs in Store', icon: AppIcons.pull),
      ),
      StoreSync.deviceNewer => tip(
        'This device has revision $ours; the Snap Store has revision $theirs. Push it to update the Store.',
        StatusBadge.warning('Store has rev $theirs', icon: AppIcons.push),
      ),
      StoreSync.differs => tip(
        'The Snap Store’s latest revision differs from the one on this device.',
        const StatusBadge.warning('Differs from Store', icon: AppIcons.store),
      ),
    };
  }

  Future<void> _push(BuildContext context, ConfdbSchema device) async {
    final messenger = ScaffoldMessenger.of(context);
    final path = context.aliased(device.id.path);
    final ok = await confirmAction(
      context,
      title: CodeText('Push `$path` rev ${device.revision} to the Snap Store?'),
      action: 'Push to Store',
      body: const Text(
        'The Store registers the signed assertion acknowledged on this device. Registered revisions can’t be removed; '
        'later changes need a new revision.',
      ),
    );
    if (!ok) return;
    try {
      await store.push(device.id);
      showToast(messenger, CodeText('Pushed `$path` rev ${device.revision} to the Snap Store'), kind: MessageKind.success);
    } catch (e) {
      if (context.mounted) await _failed(context, 'Couldn’t push `$path`', e);
    }
  }

  Future<void> _install(BuildContext context, SchemaId id, ConfdbSchema? device, ConfdbSchema? inStore) async {
    final messenger = ScaffoldMessenger.of(context);
    final path = context.aliased(id.path);
    final rev = inStore?.revision == null ? 'the Store’s latest revision' : 'revision ${inStore!.revision}';
    final ok = await confirmAction(
      context,
      title: CodeText('Install `$path` from the Snap Store?'),
      action: 'Install',
      body: Text(
        device?.revision == null
            ? 'snapd fetches $rev and acknowledges it, so snaps on this device can plug its views.'
            : 'snapd fetches $rev and acknowledges it. It replaces revision ${device!.revision} for all connected snaps.',
      ),
    );
    if (!ok) return;
    try {
      await store.install(id);
      showToast(messenger, CodeText('Installed `$path` from the Snap Store'), kind: MessageKind.success);
    } catch (e) {
      if (context.mounted) await _failed(context, 'Couldn’t install `$path`', e);
    }
  }

  /// Starts a draft from the Store's revision, to edit and sign here.
  Future<void> _openDraft(BuildContext context, ConfdbSchema inStore, ConfdbSchema? device) async {
    final app = context.app;
    await context.repo.saveDraft(
      ConfdbSchema(
        id: inStore.id,
        summary: inStore.summary,
        views: inStore.views,
        storage: inStore.storage,
        isDraft: true,
        baseRevision: device?.revision,
      ),
    );
    app.go(SchemaEditorRoute(inStore.id));
  }

  Future<void> _failed(BuildContext context, String title, Object e) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: CodeText(title),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CodeText('$e'),
            if (e case ConfdbException(:final command?)) ...[const SizedBox(height: 12), CliDisclosure(command, initiallyOpen: true)],
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close'))],
    ),
  );

  /// Drops the local draft. Signed revisions stay: snapd can't remove them.
  Future<void> _discard(BuildContext context, ConfdbSchema draft) async {
    final repo = context.repo;
    final isNew = draft.baseRevision == null;
    final ok = await confirmDestructive(
      context,
      title: Text(context.aliased(isNew ? 'Delete draft ${draft.id.path}?' : 'Discard draft of ${draft.id.path}?')),
      action: isNew ? 'Delete draft' : 'Discard draft',
      body: Text(
        isNew && store.schema(draft.id) != null
            ? 'Unsigned changes are lost. The Snap Store’s revision stays.'
            : isNew
            ? 'It was never signed, so it exists only as this local draft. This can’t be undone.'
            : 'Unsigned changes are lost. Revision ${draft.baseRevision} stays acknowledged on this device.',
      ),
    );
    if (!ok) return;
    await repo.discardDraft(draft.id);
    if (context.mounted) {
      showConfirmation(context, Text(context.aliased(isNew ? 'Deleted draft ${draft.id.path}' : 'Discarded draft of ${draft.id.path}')));
    }
  }
}

/// The short line between two lifecycle stages.
class _StageLink extends StatelessWidget {
  const _StageLink();

  @override
  Widget build(BuildContext context) =>
      Container(width: 12, height: 1, margin: const EdgeInsets.symmetric(horizontal: 4), color: context.colors.outlineVariant);
}
