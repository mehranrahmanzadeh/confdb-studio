import '../../domain/drafts.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/confdb_repository.dart';
import '../../data/models.dart';
import '../../domain/analysis.dart';
import '../../domain/store_sync.dart';
import '../../domain/storage_edit.dart';
import '../../shell/app_shell.dart';
import '../../shell/product_tour.dart';
import '../../shell/screen_host.dart';
import '../../state/app_controller.dart';
import '../../state/app_scope.dart';
import '../../theme/app_theme.dart';
import '../../util/format.dart';
import '../../widgets/app_icons.dart';
import '../../widgets/code_text.dart';
import '../../widgets/common.dart';
import '../../widgets/copyable_text.dart';
import '../../widgets/loader.dart';
import '../../widgets/resize_handle.dart';
import '../../widgets/status_badge.dart';
import '../playground/playground_screen.dart';
import '../signing_key/signing_key_panel.dart';
import 'alias_dialog.dart';
import 'naming_conventions_dialog.dart';
import 'preview_panel.dart';
import 'rule_cards.dart';
import 'storage_node_dialog.dart';
import 'storage_pane.dart';
import 'view_parameters_dialog.dart';
import 'views_pane.dart';

/// How many views map each storage leaf.
Map<String, int> storageUsage(ConfdbSchema s) => {
  for (final (path, _) in s.storage.leaves()) path: s.views.where((v) => v.rules.any((r) => ruleExposes(r, path))).length,
};

class _EditorData {
  const _EditorData(this.schemas, this.drafts, this.snaps);
  final List<ConfdbSchema> schemas;
  final List<ConfdbSchema> drafts;
  final List<SnapInfo> snaps;
}

Future<_EditorData> _load(ConfdbRepository repo) async {
  final r = await Future.wait([repo.listSchemas(), repo.listDrafts(), repo.listSnaps()]);
  return _EditorData(r[0] as List<ConfdbSchema>, r[1] as List<ConfdbSchema>, r[2] as List<SnapInfo>);
}

/// 7.4 Schema editor (SchemaEditor.dc.html, -JSON, -Fixed), and on a
/// [PreviewRoute], [SigningKeyRoute] or [PlaygroundRoute] its later steps,
/// under the same header.
class SchemaEditorScreen extends StatelessWidget {
  const SchemaEditorScreen({super.key, required this.route});
  final AuthoringRoute route;

  @override
  Widget build(BuildContext context) => Loader<_EditorData>(
    key: ValueKey(route.id),
    load: _load,
    reloadOnChange: false,
    loading: (context) => const _EditorSkeleton(),
    error: (context, e, retry) => Padding(
      padding: const EdgeInsets.all(24),
      child: LoadErrorMessage(title: 'Couldn’t open ${route.id.path}', error: e, onRetry: retry),
    ),
    builder: (context, data, _) {
      final base = data.schemas.where((s) => s.id == route.id).firstOrNull;
      final saved = data.drafts.where((s) => s.id == route.id).firstOrNull;
      final draft = saved != null && isPendingDraft(saved, base) ? saved : null;
      if (base == null && draft == null) {
        return Padding(
          padding: const EdgeInsets.all(24),
          child: EmptyState(
            icon: AppIcons.schemas,
            title: 'No schema ${route.id.path}',
            body: const Text('It isn’t acknowledged on this device and there is no local draft.'),
            actions: [SecondaryButton(label: 'All schemas', onPressed: () => context.app.go(const SchemasRoute()))],
          ),
        );
      }
      if (base?.builtIn ?? false) {
        return Padding(
          padding: const EdgeInsets.all(24),
          child: InlineMessage(
            kind: MessageKind.info,
            title: '${route.id.path} is built into snapd',
            body: const Text('Built-in schemas are read-only. Browse their values in the Data explorer.'),
          ),
        );
      }
      return _Editor(
        route: route,
        base: base,
        snaps: data.snaps,
        initial: draft ?? base!.copyWith(isDraft: true, baseRevision: base.revision),
        hasDraftFile: saved != null,
      );
    },
  );
}

class _Editor extends StatefulWidget {
  const _Editor({required this.route, required this.base, required this.snaps, required this.initial, required this.hasDraftFile});
  final AuthoringRoute route;

  /// Installed snaps, to name the plugs a deleted view leaves behind.
  final List<SnapInfo> snaps;

  /// The acknowledged revision, if any.
  final ConfdbSchema? base;
  final ConfdbSchema initial;

  /// A draft is saved for this schema, possibly one that matches [base].
  final bool hasDraftFile;

  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final ConfdbRepository _repo;
  final _storageSearchController = TextEditingController();
  final _storageSearchFocus = FocusNode();
  late ConfdbSchema _draft = widget.initial;

  /// The revision acknowledged on this device; replaced by what's signed
  /// here, so signing again in the same session builds on it.
  late ConfdbSchema? _base = widget.base;
  late bool _hasDraftFile = widget.hasDraftFile;
  late String? _view = widget.route.view ?? widget.initial.views.firstOrNull?.name;
  late String? _focusPath = _editRoute?.focusStoragePath;
  late String? _selectedPath = _focusPath;
  String? _focusRule;
  StoragePaneTab _storageTab = StoragePaneTab.tree;
  bool _viewsCollapsed = false;
  bool _compactStorage = false;
  Timer? _save;
  _DraftSaveState _saveState = _DraftSaveState.saved;
  int _lintIndex = -1;

  /// Chosen on the signing-key step; carried along so it survives going
  /// back and forth before the sign dialog opens.
  SigningKey? _signingKey;
  bool? _signingKeyRegistered;

  SchemaId get id => _draft.id;

  SchemaEditorRoute? get _editRoute => switch (widget.route) {
    final SchemaEditorRoute r => r,
    PreviewRoute() || PlaygroundRoute() || SigningKeyRoute() => null,
  };

  PreviewRoute? get _previewRoute => switch (widget.route) {
    final PreviewRoute r => r,
    SchemaEditorRoute() || PlaygroundRoute() || SigningKeyRoute() => null,
  };

  PlaygroundRoute? get _playRoute => switch (widget.route) {
    final PlaygroundRoute r => r,
    SchemaEditorRoute() || PreviewRoute() || SigningKeyRoute() => null,
  };

  SigningKeyRoute? get _signRoute => switch (widget.route) {
    final SigningKeyRoute r => r,
    SchemaEditorRoute() || PreviewRoute() || PlaygroundRoute() => null,
  };

  @override
  void initState() {
    super.initState();
    _repo = context.repo;
    if (widget.route.view == null && _view != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) context.app.replace(SchemaEditorRoute(id, view: _view, focusStoragePath: _focusPath));
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ProductTour.startIfNeeded(context, 'editor', TourKeys.editor);
    });
  }

  @override
  void didUpdateWidget(_Editor old) {
    super.didUpdateWidget(old);
    final r = widget.route;
    if (r.view != null && r.view != _view) _view = r.view;
    if (r is SchemaEditorRoute &&
        old.route is SchemaEditorRoute &&
        r.focusStoragePath != null &&
        r.focusStoragePath != (old.route as SchemaEditorRoute).focusStoragePath) {
      _focusPath = r.focusStoragePath;
      _selectedPath = r.focusStoragePath;
    }
  }

  @override
  void dispose() {
    _storageSearchController.dispose();
    _storageSearchFocus.dispose();
    if (_save?.isActive ?? false) {
      _save!.cancel();
      unawaited(_store(_draft));
    }
    super.dispose();
  }

  void _update(ConfdbSchema next) {
    setState(() => _draft = next);
    _saveState = _DraftSaveState.unsaved;
    _save?.cancel();
    _save = Timer(const Duration(milliseconds: 400), _persistDraft);
  }

  /// Saves [draft], or, once edits bring it back to the acknowledged
  /// revision, removes the saved draft: it's no longer a draft.
  Future<void> _store(ConfdbSchema draft) async {
    if (isPendingDraft(draft, _base)) {
      await _repo.saveDraft(draft);
      _hasDraftFile = true;
    } else if (_hasDraftFile) {
      await _repo.discardDraft(draft.id);
      _hasDraftFile = false;
    }
  }

  Future<bool> _persistDraft() async {
    if (mounted) setState(() => _saveState = _DraftSaveState.saving);
    try {
      await _store(_draft);
      if (mounted) setState(() => _saveState = _DraftSaveState.saved);
      return true;
    } catch (e) {
      if (mounted) {
        setState(() => _saveState = _DraftSaveState.failed);
        showToast(ScaffoldMessenger.of(context), CodeText('Couldn’t save draft: $e'), kind: MessageKind.error);
      }
      return false;
    }
  }

  Future<bool> _flush() async {
    _save?.cancel();
    return _persistDraft();
  }

  /// After signing, the signed revision is acknowledged and its draft
  /// discarded; stop treating the draft's storage paths as newly added, so
  /// stale "New" badges don't linger when coming back to this step.
  void _onSigned(int revision) {
    _save?.cancel();
    setState(() {
      _base = ConfdbSchema(
        id: _draft.id,
        revision: revision,
        summary: _draft.summary,
        views: _draft.views,
        storage: _draft.storage,
        aliases: _draft.aliases,
        signedBy: _draft.id.account,
      );
      _draft = _draft.copyWith(baseRevision: revision, addedInDraft: const {});
      _hasDraftFile = false;
    });
  }

  void _selectView(String name, {String? rule}) {
    setState(() {
      _view = name;
      _focusRule = rule;
      final selectedRule = _draft.view(name)?.rules.where((r) => r.request == rule).firstOrNull;
      if (selectedRule != null) {
        _focusPath = selectedRule.storage;
        _selectedPath = selectedRule.storage;
      }
    });
    context.app.replace(SchemaEditorRoute(id, view: name, focusStoragePath: _focusPath));
  }

  void _selectStoragePath(String path) {
    final matches = [
      for (final v in _draft.views)
        for (final r in v.rules)
          if (ruleExposes(r, path)) (v, r),
    ];
    final match = matches.where((entry) => entry.$1.name == _view).firstOrNull ?? matches.firstOrNull;
    setState(() {
      _focusPath = path;
      _selectedPath = path;
      _focusRule = match?.$2.request;
      if (match != null) {
        _view = match.$1.name;
        _focusRule = match.$2.request;
      }
    });
    if (match != null) context.app.replace(SchemaEditorRoute(id, view: match.$1.name, focusStoragePath: path));
  }

  void _setRules(List<ViewRule> rules) {
    _update(_draft.copyWith(views: [for (final v in _draft.views) v.name == _view ? v.copyWith(rules: rules) : v]));
  }

  void _addRuleFromShortcut() {
    final selected = _view == null ? null : _draft.view(_view!);
    if (selected == null) return;
    _setRules([...selected.rules, const ViewRule(request: '', storage: '', access: RuleAccess.read)]);
  }

  void _addStorageFromShortcut() {
    String? parent = _selectedPath;
    while (parent != null && !(_draft.storage.lookup(parent)?.isMap ?? false)) {
      final separator = parent.lastIndexOf('.');
      parent = separator < 0 ? null : parent.substring(0, separator);
    }
    _addNode(parent);
  }

  void _focusStorageSearch() {
    setState(() {
      _compactStorage = true;
      _storageTab = StoragePaneTab.tree;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _storageSearchFocus.requestFocus();
    });
  }

  void _nextLintIssue() {
    final issues = lintSchema(_draft);
    if (issues.isEmpty) return;
    _lintIndex = (_lintIndex + 1) % issues.length;
    final issue = issues[_lintIndex];
    if (issue.view != null) _selectView(issue.view!, rule: issue.request);
    if (issue.storagePath != null) _showInStorage(issue.storagePath!);
  }

  void _setViewSummary(ViewDef v, String summary) {
    _update(_draft.copyWith(views: [for (final e in _draft.views) e.name == v.name ? e.copyWith(summary: summary) : e]));
  }

  void _setViewParameters(ViewDef v, Map<String, ParameterDef> parameters) {
    _update(_draft.copyWith(views: [for (final e in _draft.views) e.name == v.name ? e.copyWith(parameters: parameters) : e]));
  }

  /// Renames [v] to [name], keeping its rules/summary/parameters, and moves
  /// selection/the route along so the renamed view stays open.
  void _renameView(ViewDef v, String name) {
    final error = validateViewName(name, _draft, ignoring: v.name);
    if (error != null || name == v.name) return;
    _update(_draft.copyWith(views: [for (final e in _draft.views) e.name == v.name ? e.copyWith(name: name) : e]));
    _selectView(name);
  }

  void _addView(String name) {
    _update(
      _draft.copyWith(
        views: [
          ..._draft.views,
          ViewDef(name: name, rules: const []),
        ],
      ),
    );
    _selectView(name);
  }

  Future<void> _deleteView(ViewDef v) async {
    final ref = id.view(v.name);
    final plugs = [
      for (final s in widget.snaps)
        for (final p in s.plugs)
          if (p.view == ref) p,
    ];
    final acknowledged = _base?.view(v.name) != null;
    final ok = await confirmDestructive(
      context,
      title: CodeText('Delete view `${v.name}`?'),
      action: 'Delete view',
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            acknowledged
                ? 'It’s removed from the draft with its ${plural(v.rules.length, 'rule')}. The device keeps serving it until you sign and acknowledge the next revision. Stored values stay in storage.'
                : 'It’s removed from the draft with its ${plural(v.rules.length, 'rule')}.',
          ),
          if (acknowledged && plugs.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('After that, these plugs can no longer read or write through it:'),
            const SizedBox(height: 4),
            for (final p in plugs) Text('${p.id} · ${p.role.name}', style: context.text.bodyMedium?.mono),
          ],
        ],
      ),
    );
    if (!ok || !mounted) return;
    final rest = [
      for (final x in _draft.views)
        if (x.name != v.name) x,
    ];
    _update(_draft.copyWith(views: rest));
    final next = rest.firstOrNull?.name;
    setState(() {
      _view = next;
      _focusRule = null;
    });
    context.app.replace(SchemaEditorRoute(id, view: next));
  }

  void _quickFix(String path, StorageNode leaf) {
    _update(_draft.copyWith(storage: _draft.storage.insert(path, leaf), addedInDraft: {..._draft.addedInDraft, path}));
    setState(() {
      _focusPath = path;
      _selectedPath = path;
    });
  }

  Future<void> _addNode(String? parent) async {
    final edit = await showStorageNodeDialog(context, draft: _draft, parent: parent, snapdVersion: context.app.status?.snapdVersion);
    if (edit == null || !mounted) return;
    _update(_draft.copyWith(storage: _draft.storage.insert(edit.path, edit.node), addedInDraft: {..._draft.addedInDraft, edit.path}));
    setState(() {
      _focusPath = edit.path;
      _selectedPath = edit.path;
    });
  }

  /// Gives the empty map at [mapPath] a placeholder: any key, typed values.
  Future<void> _addPlaceholder(String mapPath) async {
    final edit = await showStorageNodeDialog(
      context,
      draft: _draft,
      placeholderOf: mapPath,
      snapdVersion: context.app.status?.snapdVersion,
    );
    if (edit == null || !mounted) return;
    _setPlaceholder(mapPath, edit);
    setState(() {
      _focusPath = edit.path;
      _selectedPath = edit.path;
    });
  }

  void _setPlaceholder(String mapPath, StorageEdit edit) {
    final map = _draft.storage.lookup(mapPath)!.withElement(edit.node).withKeys(edit.keys);
    _update(
      _draft.copyWith(
        storage: replaceAt(_draft.storage, mapPath, map),
        addedInDraft: {
          // Keys under a placeholder that stopped being a map go with it.
          for (final p in _draft.addedInDraft)
            if (edit.node.isMap || !p.startsWith('${edit.path}.')) p,
          if (_draft.storage.lookup(edit.path) == null) edit.path,
        },
      ),
    );
  }

  Future<void> _editNode(String path) async {
    final edit = await showStorageNodeDialog(context, draft: _draft, path: path, snapdVersion: context.app.status?.snapdVersion);
    if (edit == null || !mounted) return;
    if (edit.placeholder) {
      _setPlaceholder(edit.parent!, edit);
      setState(() {
        _focusPath = edit.path;
        _selectedPath = edit.path;
      });
      return;
    }
    var views = _draft.views;
    var added = _draft.addedInDraft;
    // A map that became a leaf loses its children.
    if (!edit.node.isMap) {
      added = {
        for (final p in added)
          if (!p.startsWith('$path.') && !p.startsWith('$path[')) p,
      };
    }
    if (edit.path != path) {
      views = renameStorage(views, path, edit.path);
      added = renamePaths(added, path, edit.path);
    }
    _update(_draft.copyWith(storage: replaceAt(_draft.storage, path, edit.node), views: views, addedInDraft: added));
    setState(() {
      _focusPath = edit.path;
      _selectedPath = edit.path;
    });
  }

  Future<void> _deleteNode(String path) async {
    final users = [
      for (final v in _draft.views)
        for (final r in v.rules)
          if (ruleExposes(r, path)) '${v.name} › ${r.request}',
    ];
    if (users.isNotEmpty) {
      final ok = await confirmDestructive(
        context,
        title: CodeText('Delete `$path`?'),
        action: 'Delete path',
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${plural(users.length, 'rule')} still map to it and will show lint errors until you change or remove them:'),
            const SizedBox(height: 8),
            for (final u in users) Text(u, style: context.text.bodyMedium?.mono),
          ],
        ),
      );
      if (!ok || !mounted) return;
    }
    _update(
      _draft.copyWith(
        storage: removeAt(_draft.storage, path),
        addedInDraft: {
          for (final p in _draft.addedInDraft)
            if (p != path && !p.startsWith('$path.') && !p.startsWith('$path[')) p,
        },
      ),
    );
  }

  Future<void> _addAlias() async {
    final edit = await showAliasDialog(context, draft: _draft);
    if (edit == null || !mounted) return;
    setState(() => _storageTab = StoragePaneTab.aliases);
    _update(_draft.copyWith(aliases: {..._draft.aliases, edit.name: edit.node}));
  }

  Future<void> _editAlias(String name) async {
    final edit = await showAliasDialog(context, draft: _draft, name: name);
    if (edit == null || !mounted) return;
    final aliases = {..._draft.aliases}..remove(name);
    aliases[edit.name] = edit.node;
    _update(_draft.copyWith(aliases: aliases));
  }

  Future<void> _deleteAlias(String name) async {
    final usage = aliasUsage(_draft.storage)[name] ?? 0;
    if (usage > 0) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: CodeText('Can’t delete alias `$name`'),
          content: Text('It’s used by ${plural(usage, 'storage path')}. Change those paths to another type first.'),
          actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('OK'))],
        ),
      );
      return;
    }
    final ok = await confirmDestructive(context, title: CodeText('Delete alias `$name`?'), action: 'Delete alias', body: const Text(''));
    if (!ok || !mounted) return;
    final aliases = {..._draft.aliases}..remove(name);
    _update(_draft.copyWith(aliases: aliases));
  }

  Future<void> _openPreview() async {
    final app = context.app;
    if (!await _flush()) return;
    if (_view != null) app.go(PreviewRoute(id, view: _view!));
  }

  Future<void> _openSigningKey() async {
    final app = context.app;
    if (!await _flush()) return;
    if (_view != null) app.go(SigningKeyRoute(id, view: _view!));
  }

  /// Leaves the editor for the overview; the draft is kept.
  Future<void> _exit() async {
    final app = context.app;
    if (!await _flush()) return;
    app.go(const SchemasRoute());
  }

  void _backToEditor() => context.app.go(SchemaEditorRoute(id, view: _view, focusStoragePath: _focusPath));

  void _backToPreview() {
    final view = _view;
    if (view != null) context.app.go(PreviewRoute(id, view: view));
  }

  void _showInStorage(String path) => setState(() {
    _focusPath = path;
    _selectedPath = path;
    _storageTab = StoragePaneTab.tree;
  });

  static const _minSide = 200.0, _maxViews = 480.0, _minStorage = 280.0, _maxStorage = 760.0, _minCenter = 530.0;
  static const _collapsedViewsWidth = 40.0;

  /// Views | rules | storage, with draggable dividers. The middle column
  /// keeps at least [_minCenter]; side panes stay within their limits. The
  /// views pane can also be collapsed to a narrow strip via [_viewsCollapsed].
  Widget _resizableRow(double total, Widget views, Widget center, Widget storage) {
    final app = context.app;
    final json = _storageTab == StoragePaneTab.json;
    final room = total - 2 * ResizeHandle.width - _minCenter;
    double clampViews(double w, double right) => w.clamp(_minSide, (room - right).clamp(_minSide, _maxViews));
    double clampStorage(double w, double left) => w.clamp(_minStorage, (room - left).clamp(_minStorage, _maxStorage));
    var right = clampStorage(json ? app.jsonPaneWidth : app.treePaneWidth, _viewsCollapsed ? _collapsedViewsWidth : _minSide);
    final left = _viewsCollapsed ? _collapsedViewsWidth : clampViews(app.viewsPaneWidth, right);
    right = clampStorage(right, left);
    void setRight(double w) => setState(() => json ? app.jsonPaneWidth = w : app.treePaneWidth = w);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: left,
          child: _viewsCollapsed ? _CollapsedViewsStrip(onExpand: () => setState(() => _viewsCollapsed = false)) : views,
        ),
        if (!_viewsCollapsed)
          ResizeHandle(
            label: 'Resize views panel',
            // From the stored width, not this build's: several moves can land in one frame.
            onDrag: (dx) => setState(() => app.viewsPaneWidth = clampViews(clampViews(app.viewsPaneWidth, right) + dx, right)),
            onReset: () => setState(() => app.viewsPaneWidth = AppController.defaultViewsPaneWidth),
          ),
        Expanded(child: center),
        ResizeHandle(
          label: 'Resize storage panel',
          onDrag: (dx) => setRight(clampStorage(clampStorage(json ? app.jsonPaneWidth : app.treePaneWidth, left) - dx, left)),
          onReset: () => setRight(json ? AppController.defaultJsonPaneWidth : AppController.defaultTreePaneWidth),
        ),
        SizedBox(width: right, child: storage),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final issues = lintSchema(_draft);
    final view = _view == null ? null : _draft.view(_view!);
    final compact = isCompact(context);

    final center = tourShowcase(
      context,
      key: TourKeys.editorRules,
      title: 'Views & rules',
      description: 'Pick a view, then define the rules mapping requests to storage paths.',
      child: _Center(
        draft: _draft,
        view: view,
        issues: issues,
        focusRule: _focusRule,
        selectedStoragePath: _selectedPath,
        onStoragePathSelected: (path) => setState(() {
          _focusPath = path;
          _selectedPath = path;
        }),
        onRules: _setRules,
        onQuickFix: _quickFix,
        onGoToRule: (v, r) => _selectView(v, rule: r),
        onShowInStorage: _showInStorage,
        onDeleteView: view == null ? null : () => _deleteView(view),
        onRenameView: view == null ? null : (name) => _renameView(view, name),
        onSetSummary: view == null ? null : (summary) => _setViewSummary(view, summary),
        onSetParameters: view == null ? null : (parameters) => _setViewParameters(view, parameters),
        compactViews: compact ? ViewsSelect(draft: _draft, selected: _view, issues: issues, onSelect: _selectView, onAdd: _addView) : null,
      ),
    );
    final storage = tourShowcase(
      context,
      key: TourKeys.editorStorage,
      title: 'Storage tree',
      description: 'Shape the storage tree that the views above read and write.',
      child: StoragePane(
        draft: _draft,
        issues: issues,
        focusPath: _focusPath,
        selectedPath: _selectedPath,
        onSelectPath: _selectStoragePath,
        searchController: _storageSearchController,
        searchFocusNode: _storageSearchFocus,
        tab: _storageTab,
        onTabChanged: (v) => setState(() => _storageTab = v),
        onStorage: (root, aliases) => _update(_draft.copyWith(storage: root, aliases: aliases)),
        onAdd: _addNode,
        onAddAlias: _addAlias,
        onAddPlaceholder: _addPlaceholder,
        onEdit: _editNode,
        onDelete: _deleteNode,
        onEditAlias: _editAlias,
        onDeleteAlias: _deleteAlias,
        compact: compact,
      ),
    );

    final play = _playRoute;
    final signStep = _signRoute;
    final previewStep = _previewRoute;
    final step = signStep != null
        ? _EditorStep.signingKey
        : play != null
        ? _EditorStep.playground
        : previewStep != null
        ? _EditorStep.preview
        : _EditorStep.schema;
    final onNext = switch (step) {
      _EditorStep.schema => _view == null ? null : _openPreview,
      _EditorStep.preview => _openSigningKey,
      _EditorStep.signingKey => null,
      _EditorStep.playground => null,
    };
    final onBack = switch (step) {
      _EditorStep.signingKey => _backToPreview,
      _EditorStep.preview || _EditorStep.schema || _EditorStep.playground => _backToEditor,
    };
    final canSign = _signingKey != null && _signingKeyRegistered != false;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () => _flush(),
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): _focusStorageSearch,
        const SingleActivator(LogicalKeyboardKey.keyR, control: true, shift: true): _addRuleFromShortcut,
        const SingleActivator(LogicalKeyboardKey.keyN, control: true, shift: true): _addStorageFromShortcut,
        const SingleActivator(LogicalKeyboardKey.keyL, control: true, alt: true): _nextLintIssue,
        const SingleActivator(LogicalKeyboardKey.enter, control: true): () {
          if (step == _EditorStep.schema) _openPreview();
        },
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Header(
            draft: _draft,
            base: _base,
            issues: issues,
            step: step,
            saveState: _saveState,
            onSummary: (v) => _update(_draft.copyWith(summary: v)),
            onNext: onNext,
            onBack: onBack,
            onExit: _exit,
            canSign: canSign,
            onSign: () async {
              final key = _signingKey;
              if (key == null) return;
              if (!await _flush()) return;
              if (context.mounted) {
                openSignDialog(context, _draft, _base, key, keyRegistered: _signingKeyRegistered, view: _view, onSigned: _onSigned);
              }
            },
          ),
          Expanded(
            child: signStep != null
                ? SigningKeyPanel(
                    key: ValueKey('signingKey:${signStep.view}'),
                    account: _draft.id.account,
                    selected: _signingKey,
                    onSelectionChanged: (key, registered) => setState(() {
                      _signingKey = key;
                      _signingKeyRegistered = registered;
                    }),
                  )
                : play != null
                ? PlaygroundPanel(
                    key: ValueKey('playground:${play.view}'),
                    // The acknowledged revision once there's nothing unsigned,
                    // so it's named by the revision just signed.
                    draft: _base != null && !isPendingDraft(_draft, _base) ? _base! : _draft,
                    snaps: widget.snaps,
                    route: play,
                    onView: (v) {
                      _view = v;
                      context.app.replace(PlaygroundRoute(id, view: v));
                    },
                  )
                : previewStep != null
                ? PreviewPanel(key: ValueKey('preview:${previewStep.view}'), draft: _draft, base: _base)
                : compact
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: SegmentedButton<bool>(
                          segments: const [
                            ButtonSegment(value: false, label: Text('Views & rules')),
                            ButtonSegment(value: true, label: Text('Storage')),
                          ],
                          selected: {_compactStorage},
                          onSelectionChanged: (value) => setState(() => _compactStorage = value.first),
                        ),
                      ),
                      Expanded(child: SingleChildScrollView(child: _compactStorage ? storage : center)),
                    ],
                  )
                : LayoutBuilder(
                    builder: (context, constraints) => _resizableRow(
                      constraints.maxWidth,
                      tourShowcase(
                        context,
                        key: TourKeys.editorViews,
                        title: 'Views',
                        description: 'Views are the endpoints snaps read and write confdb through; pick one to edit its rules.',
                        child: ViewsPane(
                          draft: _draft,
                          selected: _view,
                          issues: issues,
                          onSelect: _selectView,
                          onAdd: _addView,
                          onCollapse: () => setState(() => _viewsCollapsed = true),
                        ),
                      ),
                      center,
                      storage,
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// The collapsed views pane: a narrow strip with a button to expand it back.
class _CollapsedViewsStrip extends StatelessWidget {
  const _CollapsedViewsStrip({required this.onExpand});
  final VoidCallback onExpand;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      label: 'Expand views panel',
      child: Material(
        color: c.surface,
        child: InkWell(
          onTap: onExpand,
          child: Tooltip(
            message: 'Expand views panel',
            waitDuration: const Duration(milliseconds: 500),
            child: Column(
              children: [
                const SizedBox(height: 8),
                Icon(AppIcons.panelExpandRight, size: 20, color: c.onSurfaceVariant),
                const SizedBox(height: 12),
                Expanded(
                  child: RotatedBox(
                    quarterTurns: 3,
                    child: Text(
                      'Views',
                      style: context.text.labelMedium?.copyWith(color: c.onSurfaceVariant, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Which of the editor's route-backed steps the header is showing. "Sign"
/// has no step of its own — it's the dialog opened from Signing key — and
/// shows as done once Playground (reached after signing) is current.
enum _EditorStep { schema, preview, signingKey, playground }

enum _DraftSaveState { saved, unsaved, saving, failed }

class _Header extends StatelessWidget {
  const _Header({
    required this.draft,
    required this.base,
    required this.issues,
    required this.step,
    required this.saveState,
    required this.onSummary,
    required this.onNext,
    required this.onBack,
    required this.onExit,
    required this.onSign,
    required this.canSign,
  });
  final ConfdbSchema draft;
  final ConfdbSchema? base;
  final List<LintIssue> issues;
  final _EditorStep step;
  final _DraftSaveState saveState;
  final ValueChanged<String> onSummary;

  /// Schema → Preview, and Preview → Signing key.
  final VoidCallback? onNext;
  final VoidCallback onBack;

  /// On the first step and on Playground (after signing): back to the overview.
  final VoidCallback onExit;

  /// On the signing-key step: opens the sign dialog.
  final VoidCallback onSign;

  /// Whether a usable key is selected, so "Sign & acknowledge" can be enabled.
  final bool canSign;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final errors = issues.where((i) => i.isError).length;
    final current = switch (step) {
      _EditorStep.schema => _Stepper.schema,
      _EditorStep.preview => _Stepper.preview,
      _EditorStep.signingKey => _Stepper.signingKey,
      _EditorStep.playground => _Stepper.playground,
    };
    final origin = base?.revision == null
        ? 'Local draft · new schema'
        : isPendingDraft(draft, base)
        ? 'Local draft · based on signed rev ${base!.revision}'
        : 'Signed rev ${base!.revision} · no unsigned changes';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.outlineVariant)),
      ),
      child: Wrap(
        spacing: 24,
        runSpacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween,
        children: [
          Wrap(
            spacing: 24,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(draft.id.name, style: context.text.titleMedium?.mono.copyWith(fontWeight: FontWeight.w600)),
                      const NamingConventionsButton(),
                    ],
                  ),
                  _SummaryField(summary: draft.summary, onChanged: onSummary),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(origin, style: context.text.bodySmall?.copyWith(color: c.onSurfaceVariant)),
                      _StoreState(id: draft.id, device: base),
                    ],
                  ),
                ],
              ),
              _Stepper(current: current, lintClean: errors == 0),
            ],
          ),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _SaveIndicator(state: saveState),
              switch (step) {
                _EditorStep.schema => Tooltip(
                  message: 'Back to the overview. The draft is kept.',
                  child: TertiaryButton(label: 'Exit', icon: AppIcons.close, onPressed: onExit),
                ),
                // Playground is reached after signing; there's nothing left to go back to.
                _EditorStep.playground => Tooltip(
                  message: 'Finish and go back to the overview.',
                  child: TertiaryButton(label: 'Done', icon: AppIcons.check, onPressed: onExit),
                ),
                _EditorStep.preview || _EditorStep.signingKey => TertiaryButton(label: 'Back', icon: AppIcons.back, onPressed: onBack),
              },
              switch (step) {
                _EditorStep.schema => tourShowcase(
                  context,
                  key: TourKeys.editorNext,
                  title: 'Review assertion',
                  description: 'Review the exact assertion and its changes before choosing a signing key.',
                  child: Tooltip(
                    message: errors > 0 ? 'Fix the lint errors first' : 'Preview the full assertion, then sign',
                    child: PrimaryButton(label: 'Preview assertion', icon: AppIcons.next, onPressed: errors > 0 ? null : onNext),
                  ),
                ),
                _EditorStep.preview => Tooltip(
                  message: errors > 0 ? 'Fix the lint errors first' : 'Pick the key to sign with',
                  child: PrimaryButton(label: 'Choose signing key', icon: AppIcons.next, onPressed: errors > 0 ? null : onNext),
                ),
                _EditorStep.signingKey => Tooltip(
                  message: canSign ? 'Open the sign and acknowledge dialog' : 'Select a registered key first',
                  child: PrimaryButton(label: 'Sign & Acknowledge', icon: AppIcons.verified, onPressed: canSign ? onSign : null),
                ),
                // Signed and acknowledged; nothing further to do from here.
                _EditorStep.playground => const SizedBox.shrink(),
              },
            ],
          ),
        ],
      ),
    );
  }
}

/// Where the schema stands in the Snap Store, after the draft's origin:
/// "· Store rev 4", "· not in Store". Nothing while signed out.
class _StoreState extends StatelessWidget {
  const _StoreState({required this.id, required this.device});
  final SchemaId id;
  final ConfdbSchema? device;

  @override
  Widget build(BuildContext context) {
    final store = context.store;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        if (!store.signedIn || store.schemas == null) return const SizedBox.shrink();
        final c = context.colors;
        final rev = store.schema(id)?.revision;
        final (icon, label, tip) = switch (store.compare(id, device)) {
          StoreSync.inSync => (AppIcons.storeSynced, 'Store rev $rev', 'The Snap Store has the same revision as this device'),
          StoreSync.storeNewer => (AppIcons.pull, 'Store has rev $rev', 'The Snap Store has a later revision than this device'),
          StoreSync.deviceNewer => (AppIcons.push, 'Store has rev $rev', 'This device has a later revision than the Snap Store'),
          StoreSync.differs => (AppIcons.store, 'differs from Store', 'The Snap Store’s latest revision differs from this device’s'),
          StoreSync.storeOnly => (AppIcons.store, 'in Store', 'Registered in the Snap Store, not on this device'),
          StoreSync.notInStore || StoreSync.unknown => (AppIcons.storeOff, 'not in Store', 'Not registered in the Snap Store'),
        };
        final style = context.text.bodySmall?.copyWith(color: c.onSurfaceVariant);
        return Tooltip(
          message: tip,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(' · ', style: style),
              Icon(icon, size: 14, color: c.onSurfaceVariant),
              const SizedBox(width: 4),
              Text(label, style: style),
            ],
          ),
        );
      },
    );
  }
}

class _SaveIndicator extends StatelessWidget {
  const _SaveIndicator({required this.state});
  final _DraftSaveState state;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (label, icon, color) = switch (state) {
      _DraftSaveState.saved => ('Saved', AppIcons.check, c.tertiary),
      _DraftSaveState.unsaved => ('Unsaved changes', AppIcons.edit, c.onSurfaceVariant),
      _DraftSaveState.saving => ('Saving…', AppIcons.bolt, c.onSurfaceVariant),
      _DraftSaveState.failed => ('Save failed', AppIcons.error, c.error),
    };
    return Tooltip(
      message: [
        switch (state) {
          _DraftSaveState.saved => 'Draft saved locally',
          _DraftSaveState.unsaved => 'Changes will save automatically',
          _DraftSaveState.saving => 'Saving draft locally',
          _DraftSaveState.failed => 'Draft could not be saved; try Ctrl+S',
        },
        'Ctrl+S save · Ctrl+Shift+R add rule · Ctrl+Shift+N add storage path · Ctrl+Alt+L next issue · Alt+Up/Down reorder · Ctrl+Backspace delete rule',
      ].join('\n'),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 4),
          Text(label, style: context.text.bodySmall?.copyWith(color: color)),
        ],
      ),
    );
  }
}

/// Fixed width shared by the view name and view summary fields in the view
/// header, so their trailing edit pencils line up regardless of text length.
const double _viewFieldWidth = 240;

/// A one-line `summary` header, edited in place. Used for both the schema's
/// own summary and a view's.
class _SummaryField extends StatefulWidget {
  const _SummaryField({
    required this.summary,
    required this.onChanged,
    this.semanticLabel = 'Schema summary',
    this.hintText = 'Add a summary',
    this.width,
  });
  final String summary;
  final ValueChanged<String> onChanged;
  final String semanticLabel;
  final String hintText;

  /// Fixed width, instead of shrink-wrapping the text. Used where another
  /// field's edit pencil must line up with this one's.
  final double? width;

  @override
  State<_SummaryField> createState() => _SummaryFieldState();
}

class _SummaryFieldState extends State<_SummaryField> {
  late final _text = TextEditingController(text: widget.summary);

  @override
  void didUpdateWidget(_SummaryField old) {
    super.didUpdateWidget(old);
    if (widget.summary != _text.text.trim()) _text.text = widget.summary;
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = context.text.bodyMedium;
    final field = Semantics(
      label: widget.semanticLabel,
      child: TextField(
        controller: _text,
        style: style,
        maxLines: 1,
        onChanged: (v) => widget.onChanged(v.trim()),
        decoration: InputDecoration(
          isDense: true,
          filled: false,
          hintText: widget.hintText,
          hintStyle: style?.copyWith(color: c.onSurfaceVariant),
          contentPadding: const EdgeInsets.symmetric(vertical: 4),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.secondary)),
          suffixIcon: Tooltip(
            message: 'Summary',
            child: Icon(AppIcons.edit, size: 16, color: c.onSurfaceVariant),
          ),
          suffixIconConstraints: const BoxConstraints(minWidth: 24, minHeight: 20),
        ),
      ),
    );
    if (widget.width != null) return SizedBox(width: widget.width, child: field);
    // As wide as the text, so the pencil sits right after it.
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 160, maxWidth: 360),
      child: IntrinsicWidth(child: field),
    );
  }
}

/// A view's `name`, edited in place; validates the usual naming rules plus
/// uniqueness against [draft] (ignoring a no-op clash with its own name).
class _ViewNameField extends StatefulWidget {
  const _ViewNameField({required this.name, required this.draft, required this.onChanged, this.width});
  final String name;
  final ConfdbSchema draft;
  final ValueChanged<String> onChanged;

  /// Fixed width, instead of shrink-wrapping the text. Used where another
  /// field's edit pencil must line up with this one's.
  final double? width;

  @override
  State<_ViewNameField> createState() => _ViewNameFieldState();
}

class _ViewNameFieldState extends State<_ViewNameField> {
  late final _text = TextEditingController(text: widget.name);
  String? _error;

  @override
  void didUpdateWidget(_ViewNameField old) {
    super.didUpdateWidget(old);
    if (widget.name != _text.text.trim()) {
      _text.text = widget.name;
      setState(() => _error = null);
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _text.text.trim();
    if (name == widget.name) return;
    final error = validateViewName(name, widget.draft, ignoring: widget.name);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    widget.onChanged(name);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = context.text.titleSmall?.mono.copyWith(fontWeight: FontWeight.w600);
    final field = Semantics(
      label: 'View name',
      child: TextField(
        controller: _text,
        style: style,
        maxLines: 1,
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onSubmitted: (_) => _submit(),
        onTapOutside: (_) => _submit(),
        decoration: InputDecoration(
          isDense: true,
          filled: false,
          errorText: _error,
          contentPadding: const EdgeInsets.symmetric(vertical: 4),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.secondary)),
          suffixIcon: Tooltip(
            message: 'View name',
            child: Icon(AppIcons.edit, size: 16, color: c.onSurfaceVariant),
          ),
          suffixIconConstraints: const BoxConstraints(minWidth: 24, minHeight: 20),
        ),
      ),
    );
    if (widget.width != null) return SizedBox(width: widget.width, child: field);
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 120, maxWidth: 320),
      child: IntrinsicWidth(child: field),
    );
  }
}

/// Authoring progress: Schema › Preview › Signing key › Sign › Playground.
/// "Sign" (index 3) has no route of its own — it's the dialog opened from
/// Signing key — and shows as done once Playground is reached, since the
/// `i < current` fill below marks every earlier step complete.
class _Stepper extends StatelessWidget {
  const _Stepper({required this.current, required this.lintClean});
  final int current;

  /// The editor sits on Schema; once its lint is clean the step shows a check.
  final bool lintClean;

  static const schema = 0, preview = 1, signingKey = 2, playground = 4;
  static const _labels = ['Schema', 'Preview', 'Signing key', 'Sign', 'Playground'];

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      label: 'Authoring progress: step ${current + 1} of ${_labels.length}, ${_labels[current]}',
      excludeSemantics: true,
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (var i = 0; i < _labels.length; i++) ...[
            if (i == schema && !lintClean && i < current)
              // Reached the playground with lint errors: Lint isn't done.
              Container(
                width: 24,
                height: 24,
                alignment: Alignment.center,
                decoration: BoxDecoration(shape: BoxShape.circle, color: c.errorContainer),
                child: Icon(AppIcons.error, size: 16, color: c.onErrorContainer),
              )
            else
              Container(
                width: 24,
                height: 24,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i < current ? c.secondaryContainer : (i == current ? c.primary : Colors.transparent),
                  border: i > current ? Border.all(color: c.outline) : null,
                ),
                child: i < current || (i == schema && lintClean)
                    ? Icon(AppIcons.check, size: 16, color: i == current ? c.onPrimary : c.onSecondaryContainer)
                    : Text(
                        '${i + 1}',
                        style: context.text.labelMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: i == current ? c.onPrimary : c.onSurfaceVariant,
                        ),
                      ),
              ),
            Text(
              _labels[i],
              style: context.text.bodyMedium?.copyWith(
                fontWeight: i == current ? FontWeight.w600 : FontWeight.w500,
                color: i <= current ? c.onSurface : c.onSurfaceVariant,
              ),
            ),
            if (i < _labels.length - 1) Container(width: 20, height: 1, color: c.outline),
          ],
        ],
      ),
    );
  }
}

class _Center extends StatelessWidget {
  const _Center({
    required this.draft,
    required this.view,
    required this.issues,
    required this.focusRule,
    required this.selectedStoragePath,
    required this.onStoragePathSelected,
    required this.onRules,
    required this.onQuickFix,
    required this.onGoToRule,
    required this.onShowInStorage,
    required this.onDeleteView,
    required this.onRenameView,
    required this.onSetSummary,
    required this.onSetParameters,
    required this.compactViews,
  });

  final ConfdbSchema draft;
  final ViewDef? view;
  final List<LintIssue> issues;
  final String? focusRule;
  final String? selectedStoragePath;
  final ValueChanged<String> onStoragePathSelected;
  final ValueChanged<List<ViewRule>> onRules;
  final void Function(String path, StorageNode leaf) onQuickFix;
  final void Function(String view, String? rule) onGoToRule;
  final ValueChanged<String> onShowInStorage;
  final VoidCallback? onDeleteView;
  final ValueChanged<String>? onRenameView;
  final ValueChanged<String>? onSetSummary;
  final ValueChanged<Map<String, ParameterDef>>? onSetParameters;
  final Widget? compactViews;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final v = view;
    final top = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (compactViews != null) ...[compactViews!, const SizedBox(height: 16)],
        if (v == null)
          EmptyState(icon: AppIcons.views, title: 'No views yet', body: const Text('Add a view to map request paths to storage.'))
        else ...[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.start,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _ViewNameField(name: v.name, draft: draft, onChanged: onRenameView ?? (_) {}, width: _viewFieldWidth),
                    const SizedBox(height: 4),
                    _SummaryField(
                      summary: v.summary ?? '',
                      onChanged: onSetSummary ?? (_) {},
                      semanticLabel: 'View summary',
                      hintText: 'Add a view summary',
                      width: _viewFieldWidth,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Each rule maps a request path, which snaps and users see, to a storage path, where the data lives.',
                      style: context.text.bodySmall?.copyWith(color: c.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CopyableText(
                    draft.id.view(v.name).path,
                    what: 'view path',
                    style: context.text.bodySmall?.copyWith(color: c.onSurfaceVariant),
                  ),
                  const SizedBox(width: 12),
                  IconButton(
                    tooltip: 'Manage parameters of ${v.name}',
                    onPressed: onSetParameters == null
                        ? null
                        : () async {
                            final result = await showViewParametersDialog(context, view: v);
                            if (result != null) onSetParameters!(result);
                          },
                    icon: const Icon(AppIcons.tune),
                  ),
                  IconButton(tooltip: 'Delete view ${v.name}', onPressed: onDeleteView, icon: const Icon(AppIcons.delete)),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          RuleCards(
            key: ValueKey('rules:${v.name}'),
            view: v,
            storage: draft.storage,
            usage: storageUsage(draft),
            issues: issues.where((i) => i.view == v.name).toList(),
            focusRule: focusRule,
            selectedStoragePath: selectedStoragePath,
            onStoragePathSelected: onStoragePathSelected,
            onChanged: onRules,
            onQuickFix: onQuickFix,
          ),
        ],
        const SizedBox(height: 24),
      ],
    );
    final lint = issues.isEmpty
        ? null
        : _ProblemsPanel(issues: issues, onGoToRule: onGoToRule, onShowInStorage: onShowInStorage, onQuickFix: onQuickFix);
    final padding = const EdgeInsets.fromLTRB(24, 20, 24, 20);
    if (compactViews != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(padding: padding, child: top),
          ?lint,
        ],
      );
    }
    // The rules scroll; problems, if any, stay docked below them.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(padding: padding, child: top),
        ),
        ?lint,
      ],
    );
  }
}

/// Lint issues docked under the rules, like an IDE's problems panel: a
/// header with the counts that folds the list away, and each issue with its
/// fix. The list scrolls past a few rows.
class _ProblemsPanel extends StatefulWidget {
  const _ProblemsPanel({required this.issues, required this.onGoToRule, required this.onShowInStorage, required this.onQuickFix});
  final List<LintIssue> issues;
  final void Function(String view, String? rule) onGoToRule;
  final ValueChanged<String> onShowInStorage;
  final void Function(String path, StorageNode leaf) onQuickFix;

  @override
  State<_ProblemsPanel> createState() => _ProblemsPanelState();
}

class _ProblemsPanelState extends State<_ProblemsPanel> {
  /// Three rows; more issues scroll.
  static const _maxListHeight = 108.0;
  bool _open = true;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final issues = widget.issues;
    final errors = issues.where((i) => i.isError).length;
    final warnings = issues.length - errors;
    final note = errors > 0 ? 'errors block signing' : 'warnings don’t block signing';
    final linkStyle = TextButton.styleFrom(
      minimumSize: const Size(0, 28),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      visualDensity: VisualDensity.compact,
    );
    return Container(
      decoration: BoxDecoration(
        color: c.surfaceContainerLowest,
        border: Border(top: BorderSide(color: c.outlineVariant)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _open = !_open),
            child: Semantics(
              button: true,
              expanded: _open,
              label: '${_open ? 'Hide' : 'Show'} problems',
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 6, 12, 6),
                child: Row(
                  children: [
                    Tooltip(
                      message: 'Next issue · Ctrl+Alt+L',
                      child: Semantics(header: true, child: Text('Problems', style: context.text.labelLarge)),
                    ),
                    const SizedBox(width: 10),
                    if (errors > 0) ...[StatusBadge.error(plural(errors, 'error')), const SizedBox(width: 6)],
                    if (warnings > 0) ...[StatusBadge.warning(plural(warnings, 'warning')), const SizedBox(width: 6)],
                    Expanded(
                      child: Text(
                        note,
                        style: context.text.bodySmall?.copyWith(color: c.onSurfaceVariant),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Icon(_open ? AppIcons.expand : AppIcons.collapse, size: 18, color: c.onSurfaceVariant),
                  ],
                ),
              ),
            ),
          ),
          if (_open)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: _maxListHeight),
              child: Scrollbar(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(20, 0, 12, 6),
                  children: [
                    for (final i in issues)
                      ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 34),
                        child: Row(
                          children: [
                            i.isError ? const StatusBadge.error('Error') : const StatusBadge.warning('Warning'),
                            const SizedBox(width: 12),
                            Expanded(child: CodeText(i.message, style: context.text.bodyMedium)),
                            if (i.storagePath != null && i.suggestedLeaf != null)
                              TextButton(
                                style: linkStyle,
                                onPressed: () => widget.onQuickFix(i.storagePath!, i.suggestedLeaf!),
                                child: const Text('Add to storage'),
                              ),
                            if (i.view != null)
                              TextButton(
                                style: linkStyle,
                                onPressed: () => widget.onGoToRule(i.view!, i.request),
                                child: const Text('Go to rule'),
                              )
                            else if (i.storagePath != null)
                              TextButton(
                                style: linkStyle,
                                onPressed: () => widget.onShowInStorage(i.storagePath!),
                                child: const Text('Show in storage'),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Loading state in the editor's own layout, so the page keeps its shape.
class _EditorSkeleton extends StatelessWidget {
  const _EditorSkeleton();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final app = context.app;
    Widget pane(double width, List<(double, double)> rows) => Container(
      width: width,
      color: c.surfaceContainerLow,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SkeletonBar(width: 64, height: 14, strong: true),
          const SizedBox(height: 20),
          for (final (indent, w) in rows) ...[
            Padding(
              padding: EdgeInsets.only(left: indent),
              child: SkeletonBar(width: w),
            ),
            const SizedBox(height: 22),
          ],
        ],
      ),
    );
    const center = Padding(
      padding: EdgeInsets.fromLTRB(24, 20, 24, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(alignment: Alignment.centerLeft, child: SkeletonBar(width: 260, height: 18, strong: true)),
          SizedBox(height: 12),
          Align(alignment: Alignment.centerLeft, child: SkeletonBar(width: 420)),
          SizedBox(height: 24),
          TableSkeleton(message: 'Loading schema from snapd…', columns: [3, 5, 2], rows: [0.5, 0.7, 0.4, 0.6, 0.55]),
        ],
      ),
    );
    return Semantics(
      label: 'Loading schema',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const LinearProgressIndicator(minHeight: 3),
          Container(
            padding: const EdgeInsets.fromLTRB(24, 14, 24, 14),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: c.outlineVariant)),
            ),
            child: const Row(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [SkeletonBar(width: 110, height: 14, strong: true), SizedBox(height: 8), SkeletonBar(width: 170, height: 10)],
                ),
                SizedBox(width: 32),
                SkeletonBar(width: 360, height: 14),
              ],
            ),
          ),
          Expanded(
            child: isCompact(context)
                ? const SingleChildScrollView(child: center)
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      pane(app.viewsPaneWidth, const [(0, 150), (16, 110), (16, 90), (16, 120), (0, 140), (0, 130)]),
                      VerticalDivider(width: ResizeHandle.width, color: c.outlineVariant),
                      const Expanded(child: SingleChildScrollView(child: center)),
                      VerticalDivider(width: ResizeHandle.width, color: c.outlineVariant),
                      pane(app.treePaneWidth, const [(0, 90), (20, 160), (20, 130), (20, 150), (20, 170), (0, 100), (20, 140), (20, 120)]),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
