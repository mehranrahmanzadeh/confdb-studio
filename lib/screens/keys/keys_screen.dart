import 'package:flutter/material.dart';

import '../../state/app_scope.dart';
import '../../widgets/common.dart';
import '../signing_key/signing_key_panel.dart';

/// The signing keys in the host keyring and their Snap Store registration.
/// The editor's Signing key step picks from the same list.
class KeysScreen extends StatelessWidget {
  const KeysScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(32, 24, 32, 0),
            child: PageHeader(title: 'Keys'),
          ),
          Expanded(
            child: SigningKeyPanel(key: ValueKey(app.account), account: app.account),
          ),
        ],
      ),
    );
  }
}
