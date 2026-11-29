import 'dart:convert';

import '../data/models.dart';
import 'schema_codec.dart';

/// Whether a saved draft counts as a draft: its schema isn't acknowledged on
/// this device yet ([device] is null or unsigned), or the draft's assertion
/// content (summary, views with their parameters, storage with its aliases)
/// differs from the acknowledged revision. A draft edited back to the
/// revision is not one.
bool isPendingDraft(ConfdbSchema draft, ConfdbSchema? device) => device?.revision == null || !sameAssertionContent(device!, draft);

/// Same summary, views and storage (aliases included): signing one would
/// produce the other's body.
bool sameAssertionContent(ConfdbSchema a, ConfdbSchema b) =>
    a.summary == b.summary &&
    jsonEncode(encodeViews(a.views)) == jsonEncode(encodeViews(b.views)) &&
    jsonEncode(encodeStorage(a.storage, aliases: a.aliases)) == jsonEncode(encodeStorage(b.storage, aliases: b.aliases));

/// The [drafts] that count as drafts against the acknowledged [schemas].
List<ConfdbSchema> pendingDrafts(List<ConfdbSchema> drafts, List<ConfdbSchema> schemas) => [
  for (final d in drafts)
    if (isPendingDraft(d, schemas.where((s) => s.id == d.id).firstOrNull)) d,
];
