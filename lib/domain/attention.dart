import '../data/models.dart';
import '../data/remote/remote_models.dart';
import 'analysis.dart';
import 'store_sync.dart';

/// Something on this machine that needs a decision, with the fix it offers.
sealed class Attention {
  const Attention();

  /// Errors first, then warnings, then information.
  AttentionLevel get level;
}

enum AttentionLevel { error, warning, info }

/// A schema whose draft (or, without one, acknowledged revision) has lint
/// problems. Errors block signing.
class LintAttention extends Attention {
  const LintAttention({required this.schema, required this.issues, required this.isDraft});
  final SchemaId schema;
  final List<LintIssue> issues;
  final bool isDraft;

  int get errors => issues.where((i) => i.severity == LintSeverity.error).length;
  int get warnings => issues.length - errors;

  @override
  AttentionLevel get level => errors > 0 ? AttentionLevel.error : AttentionLevel.warning;
}

/// A confdb plug declared by a snap but not connected.
class PlugAttention extends Attention {
  const PlugAttention(this.plug);
  final ConfdbPlug plug;

  @override
  AttentionLevel get level => AttentionLevel.warning;
}

/// Devices that refused or failed a remote request.
class RemoteAttention extends Attention {
  const RemoteAttention({required this.request, required this.failed});
  final RemoteRequest request;

  /// Device ID → how it failed.
  final Map<String, DeviceRequestState> failed;

  @override
  AttentionLevel get level => AttentionLevel.error;
}

/// The Snap Store and this device disagree about a schema.
class StoreAttention extends Attention {
  const StoreAttention({required this.schema, required this.sync, this.deviceRevision, this.storeRevision});
  final SchemaId schema;
  final StoreSync sync;
  final int? deviceRevision;
  final int? storeRevision;

  /// Pushing this device's revision would fix it; otherwise installing the
  /// Store's would.
  bool get push => sync == StoreSync.notInStore || sync == StoreSync.deviceNewer;

  @override
  AttentionLevel get level => AttentionLevel.info;
}

/// What the Home page lists under "Needs attention", most severe first.
///
/// [storeSync] compares a device schema with the Store; pass null when signed
/// out, so the Store isn't reported on. Remote requests count only while
/// [since] is recent, so old failures stop nagging.
List<Attention> findAttention({
  required List<ConfdbSchema> schemas,
  required List<ConfdbSchema> drafts,
  required List<SnapInfo> snaps,
  List<RemoteRequest> requests = const [],
  StoreSync Function(SchemaId id, ConfdbSchema? device)? storeSync,
  int? Function(SchemaId id)? storeRevision,
  required DateTime now,
  Duration recent = const Duration(days: 1),
}) {
  final items = <Attention>[];
  final ids = {for (final s in schemas) s.id, for (final d in drafts) d.id};
  for (final id in ids) {
    final draft = drafts.where((d) => d.id == id).firstOrNull;
    final device = schemas.where((s) => s.id == id).firstOrNull;
    final linted = draft ?? device!;
    if (linted.builtIn) continue;
    final issues = lintSchema(linted);
    if (issues.isNotEmpty) items.add(LintAttention(schema: id, issues: issues, isDraft: draft != null));
  }
  for (final s in snaps) {
    for (final p in s.plugs) {
      if (p.state == ConnState.notConnected) items.add(PlugAttention(p));
    }
  }
  for (final r in requests) {
    if (now.difference(r.created) > recent) continue;
    final failed = {
      for (final d in r.devices)
        if (r.stateOf(d, now) case final st when st.isFailure && st != DeviceRequestState.expired) d: st,
    };
    if (failed.isNotEmpty) items.add(RemoteAttention(request: r, failed: failed));
  }
  if (storeSync != null) {
    for (final s in schemas) {
      if (s.builtIn) continue;
      final sync = storeSync(s.id, s);
      if (const {StoreSync.notInStore, StoreSync.deviceNewer, StoreSync.storeNewer}.contains(sync)) {
        items.add(StoreAttention(schema: s.id, sync: sync, deviceRevision: s.revision, storeRevision: storeRevision?.call(s.id)));
      }
    }
  }
  items.sort((a, b) => a.level.index.compareTo(b.level.index));
  return items;
}

/// Lint errors and warnings across every schema, for the status bar.
({int errors, int warnings}) countProblems(List<Attention> items) {
  var errors = 0, warnings = 0;
  for (final i in items.whereType<LintAttention>()) {
    errors += i.errors;
    warnings += i.warnings;
  }
  return (errors: errors, warnings: warnings);
}
