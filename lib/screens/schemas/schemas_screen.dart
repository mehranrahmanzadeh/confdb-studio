import '../../domain/drafts.dart';

import 'package:flutter/material.dart';

import '../../data/confdb_repository.dart';
import '../../data/models.dart';
import '../../shell/product_tour.dart';
import '../../state/app_controller.dart';
import '../../state/app_scope.dart';
import '../../widgets/app_icons.dart';
import '../../widgets/common.dart';
import '../../widgets/loader.dart';
import 'schemas_section.dart';

Future<SchemasData> _load(ConfdbRepository repo) async {
  final r = await Future.wait([repo.listSchemas(), repo.listDrafts(), repo.listSnaps()]);
  final schemas = r[0] as List<ConfdbSchema>;
  return SchemasData(schemas, pendingDrafts(r[1] as List<ConfdbSchema>, schemas), r[2] as List<SnapInfo>);
}

/// Every schema: acknowledged on this device, local drafts and the Snap
/// Store's, each with where it stands between the three.
class SchemasScreen extends StatelessWidget {
  const SchemasScreen({super.key, this.route = const SchemasRoute()});
  final SchemasRoute route;

  @override
  Widget build(BuildContext context) {
    return Loader<SchemasData>(
      load: _load,
      loading: (context) => PageBody(
        children: [
          const _Header(),
          SchemasSection(data: null, filter: route.filter),
        ],
      ),
      error: (context, e, retry) => PageBody(
        children: [
          const _Header(),
          LoadErrorMessage(title: 'Couldn’t load schemas', error: e, onRetry: retry, command: 'systemctl status snapd.service'),
        ],
      ),
      builder: (context, d, _) => PageBody(
        children: [
          const _Header(),
          SchemasSection(data: d, filter: route.filter),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header();

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    return PageHeader(
      title: 'Schemas',
      subtitle: const Text('Signed confdb-schema assertions on this device and in the Snap Store, and your local drafts.'),
      trailing: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          SecondaryButton(label: 'Import', icon: AppIcons.upload, onPressed: () => importSchemaFromDisk(context)),
          tourShowcase(
            context,
            key: TourKeys.newSchema,
            title: 'New schema',
            description: 'Start from a template, or import a signed assertion you already have.',
            child: PrimaryButton(label: 'New schema', icon: AppIcons.add, onPressed: () => app.go(const OnboardingRoute(choose: true))),
          ),
        ],
      ),
    );
  }
}
