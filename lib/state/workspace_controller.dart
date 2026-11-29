import '../domain/drafts.dart';

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/confdb_repository.dart';
import '../data/models.dart';

/// Schemas, drafts, snaps and changes, loaded once and reloaded after every
/// write, so the status bar, Home and the command palette share one copy.
class WorkspaceController extends ChangeNotifier {
  WorkspaceController(this._repo) {
    _sub = _repo.onChanged.listen((_) => reload());
  }

  final ConfdbRepository _repo;
  StreamSubscription<void>? _sub;
  bool _disposed = false;
  Future<void>? _loading;

  List<ConfdbSchema>? _schemas;
  List<ConfdbSchema>? _drafts;
  List<SnapInfo>? _snaps;
  List<ConfdbChange>? _changes;
  Object? _error;
  Object? _changesError;

  /// Acknowledged schemas; null until loaded.
  List<ConfdbSchema>? get schemas => _schemas;

  /// Drafts that count as drafts (see [isPendingDraft]): drafts of new
  /// schemas, and drafts that differ from the acknowledged revision.
  List<ConfdbSchema>? get drafts => _drafts;
  List<SnapInfo>? get snaps => _snaps;

  /// snapd's confdb changes, newest first; null until loaded or when they
  /// couldn't be listed (see [changesError]).
  List<ConfdbChange>? get changes => _changes;

  /// Why schemas, drafts or snaps couldn't be loaded.
  Object? get error => _error;

  /// Why snapd's changes couldn't be listed; the rest may still be loaded.
  Object? get changesError => _changesError;
  bool get loaded => _schemas != null;

  /// Loads unless a load is already running.
  Future<void> load() => _loading ??= _load().whenComplete(() => _loading = null);

  /// Loads again, after the running load if any.
  Future<void> reload() async {
    await _loading;
    await load();
  }

  Future<void> _load() async {
    try {
      final r = await Future.wait([_repo.listSchemas(), _repo.listDrafts(), _repo.listSnaps()]);
      _schemas = r[0] as List<ConfdbSchema>;
      _drafts = pendingDrafts(r[1] as List<ConfdbSchema>, _schemas!);
      _snaps = r[2] as List<SnapInfo>;
      _error = null;
    } catch (e) {
      _error = e;
    }
    try {
      _changes = await _repo.listChanges();
      _changesError = null;
    } catch (e) {
      _changesError = e;
    }
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _sub?.cancel();
    super.dispose();
  }
}
