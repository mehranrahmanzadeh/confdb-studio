import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/models.dart';
import '../../state/account_names.dart';
import '../../state/app_scope.dart';
import '../../theme/app_theme.dart';
import '../../widgets/app_icons.dart';
import '../../widgets/cli_disclosure.dart';
import '../../widgets/code_text.dart';
import '../../widgets/common.dart';

/// Shows the signed confdb-schema assertion of [id] verbatim, with Copy:
/// the revision acknowledged on this device, or with [fromStore] the Snap
/// Store's. The text isn't aliased: it's what snapd and the Store hold.
Future<void> showSignedAssertion(BuildContext context, SchemaId id, {bool fromStore = false}) => showDialog<void>(
  context: context,
  builder: (_) => _AssertionDialog(id: id, fromStore: fromStore),
);

class _AssertionDialog extends StatefulWidget {
  const _AssertionDialog({required this.id, required this.fromStore});
  final SchemaId id;
  final bool fromStore;

  @override
  State<_AssertionDialog> createState() => _AssertionDialogState();
}

class _AssertionDialogState extends State<_AssertionDialog> {
  late Future<String?> _text = _load();

  Future<String?> _load() => context.repo.signedAssertion(widget.id, fromStore: widget.fromStore);

  String get _command =>
      'snap known ${widget.fromStore ? '--remote ' : ''}confdb-schema account-id=${widget.id.account} name=${widget.id.name}';

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) showConfirmation(context, const Text('Signed assertion copied'));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final where = widget.fromStore ? 'in the Snap Store' : 'on this device';
    return FutureBuilder<String?>(
      future: _text,
      builder: (context, snap) {
        final text = snap.data;
        final Widget body;
        if (snap.connectionState != ConnectionState.done) {
          body = const LoadingRow('Fetching the signed assertion…');
        } else if (snap.hasError) {
          body = InlineMessage(
            kind: MessageKind.error,
            title: 'Couldn’t fetch the signed assertion',
            body: CodeText('${snap.error}'),
            actions: [OnContainerButton(label: 'Retry', icon: AppIcons.retry, onPressed: () => setState(() => _text = _load()))],
          );
        } else if (text == null) {
          body = InlineMessage(
            kind: MessageKind.info,
            title: 'No signed assertion $where',
            body: CodeText(context.aliased('`${widget.id.path}` has no signed revision $where.')),
          );
        } else {
          body = Container(
            decoration: BoxDecoration(
              color: c.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.outlineVariant),
            ),
            child: Scrollbar(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: Semantics(
                  label: 'Signed assertion text',
                  child: MonoText(text.trimRight(), selectable: true, style: context.text.bodySmall),
                ),
              ),
            ),
          );
        }
        return AlertDialog(
          title: CodeText(context.aliased('Signed assertion of `${widget.id.path}`')),
          content: SizedBox(
            width: 760,
            height: 520,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  widget.fromStore
                      ? 'The Snap Store’s latest revision, as its assertion service serves it.'
                      : 'The revision acknowledged on this device, as snapd stores it.',
                  style: context.text.bodySmall?.copyWith(color: c.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
                Expanded(child: body),
                const SizedBox(height: 12),
                CliDisclosure(_command),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close')),
            FilledButton.icon(
              onPressed: text == null ? null : () => _copy(text),
              icon: const Icon(AppIcons.copy, size: 18),
              label: const Text('Copy'),
            ),
          ],
        );
      },
    );
  }
}
