import 'package:confdb_studio/app.dart';
import 'package:confdb_studio/data/fake/fake_repository.dart';
import 'package:confdb_studio/data/fake/sample_data.dart';
import 'package:confdb_studio/screens/schemas/schemas_screen.dart';
import 'package:confdb_studio/screens/playground/playground_screen.dart';
import 'package:confdb_studio/screens/schema_editor/preview_panel.dart';
import 'package:confdb_studio/screens/schema_editor/schema_editor_screen.dart';
import 'package:confdb_studio/state/app_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> open(WidgetTester tester, AppRoute route) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ConfdbStudioApp(
        repository: FakeConfdbRepository(scenario: const FakeScenario(latency: Duration.zero)),
        initialRoute: route,
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder button(String label) => find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton));

  testWidgets('review leads from the editor to preview, then signing key, and signing lands on the playground', (tester) async {
    await open(tester, const SchemaEditorRoute(networkId));
    await tester.ensureVisible(find.textContaining('Add wifi.signal'));
    await tester.tap(find.textContaining('Add wifi.signal'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(button('Sign & Acknowledge'), findsNothing, reason: 'the editor offers an assertion review');
    expect(find.bySemanticsLabel(RegExp('step 1 of 5, Schema')), findsOneWidget);

    await tester.tap(find.text('Preview assertion'));
    await tester.pumpAndSettle();
    expect(find.byType(PreviewPanel), findsOneWidget);
    expect(find.textContaining('Local draft'), findsOneWidget, reason: 'the schema context stays visible');
    expect(find.bySemanticsLabel(RegExp('step 2 of 5, Preview')), findsOneWidget);
    expect(find.text('Sign & Acknowledge'), findsNothing);
    expect(find.textContaining('"wifi"'), findsOneWidget, reason: 'the storage schema shows');

    await tester.tap(find.text('Choose signing key'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('step 3 of 5, Signing key')), findsOneWidget);
    expect(button('Sign & Acknowledge'), findsOneWidget);
    expect(tester.widget<ButtonStyleButton>(button('Sign & Acknowledge')).onPressed, isNull, reason: 'no key selected yet');

    await tester.tap(find.text('acme-release'));
    await tester.pumpAndSettle();
    await tester.tap(button('Sign & Acknowledge'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);

    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Sign and acknowledge'));
    await tester.tap(find.widgetWithText(FilledButton, 'Sign and acknowledge'));
    await tester.pumpAndSettle();

    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(PlaygroundPanel), findsOneWidget, reason: 'acknowledging lands on the playground, to try the new revision');
    expect(find.bySemanticsLabel(RegExp('step 5 of 5, Playground')), findsOneWidget);
    expect(find.textContaining('signed and acknowledged'), findsOneWidget, reason: 'confirms the sign succeeded');
    expect(find.text('Done'), findsOneWidget, reason: 'nothing left to do but leave');
    expect(find.text('Back'), findsNothing);
  });

  testWidgets('the success message names the revision actually signed, not the one guessed', (tester) async {
    final repo = FakeConfdbRepository(scenario: const FakeScenario(latency: Duration.zero, storeSignedOut: true));
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ConfdbStudioApp(repository: repo, initialRoute: const SchemaEditorRoute(networkId)));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.textContaining('Add wifi.signal'));
    await tester.tap(find.textContaining('Add wifi.signal'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Preview assertion'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose signing key'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('acme-release'));
    await tester.pumpAndSettle();
    await tester.tap(button('Sign & Acknowledge'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Signing creates revision 5'), findsOneWidget, reason: 'what the editor knows of');

    // Meanwhile revision 5 is acknowledged from elsewhere, so the backend signs 6.
    await tester.runAsync(() async => repo.signAndAcknowledge(networkRev4.copyWith(isDraft: true), (await repo.signingKeys()).first));
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Sign and acknowledge'));
    await tester.tap(find.widgetWithText(FilledButton, 'Sign and acknowledge'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('revision 6 signed and acknowledged', findRichText: true),
      findsNWidgets(2),
      reason: 'toast and playground banner',
    );
  });

  testWidgets('a signed schema no longer shows "New" badges when reopened', (tester) async {
    final repo = FakeConfdbRepository(scenario: const FakeScenario(latency: Duration.zero));
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ConfdbStudioApp(repository: repo, initialRoute: const SchemaEditorRoute(networkId)));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.textContaining('Add wifi.signal'));
    await tester.tap(find.textContaining('Add wifi.signal'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('New'), findsOneWidget, reason: 'the storage tree flags the field added in this draft');

    await tester.tap(find.text('Preview assertion'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose signing key'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('acme-release'));
    await tester.pumpAndSettle();
    await tester.tap(button('Sign & Acknowledge'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Sign and acknowledge'));
    await tester.tap(find.widgetWithText(FilledButton, 'Sign and acknowledge'));
    await tester.pumpAndSettle();
    expect(find.byType(PlaygroundPanel), findsOneWidget);

    // Leaving for the overview used to flush the stale pre-sign draft back
    // to disk, resurrecting the "New" badges the sign had just cleared.
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.byType(SchemasScreen), findsOneWidget);
    final drafts = await tester.runAsync(repo.listDrafts);
    expect(
      drafts!.where((d) => d.id == networkId).firstOrNull?.addedInDraft ?? const {},
      isEmpty,
      reason: 'nothing is pending after signing: the signed paths aren’t "new" anymore',
    );

    await tester.tap(find.text('network'));
    await tester.pumpAndSettle();
    expect(find.text('New'), findsNothing, reason: 'the just-signed revision has nothing newly added');
  });

  testWidgets('a snap with no plug for the view gets a guide to add one', (tester) async {
    await open(tester, const PlaygroundRoute(networkId, view: 'wifi-admin', snap: 'browser-proxy'));
    expect(find.text('No plug for this view'), findsWidgets);
    await tester.ensureVisible(find.text('More info'));
    await tester.tap(find.text('More info'));
    await tester.pumpAndSettle();
    expect(find.textContaining('view: network/wifi-admin'), findsOneWidget);
    expect(find.text('sudo snap connect browser-proxy:wifi-admin'), findsOneWidget);
    await tester.tap(find.text('Custodian'));
    await tester.pumpAndSettle();
    expect(find.textContaining('role: custodian'), findsOneWidget);
  });

  testWidgets('Back returns to the editor with the draft intact', (tester) async {
    await open(tester, const SchemaEditorRoute(networkId));
    await tester.ensureVisible(find.textContaining('Add wifi.signal'));
    await tester.tap(find.textContaining('Add wifi.signal'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Preview assertion'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(find.byType(PreviewPanel), findsNothing);
    expect(find.textContaining('Add wifi.signal'), findsNothing, reason: 'the quick fix is still applied');
    expect(find.text('Preview assertion'), findsOneWidget);
  });
  testWidgets('Exit on the first step leaves for the overview and keeps the draft', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = FakeConfdbRepository(scenario: const FakeScenario(latency: Duration.zero));
    Future<void> openEditor() async {
      await tester.pumpWidget(ConfdbStudioApp(repository: repo, initialRoute: const SchemaEditorRoute(networkId)));
      await tester.pumpAndSettle();
    }

    await openEditor();
    await tester.ensureVisible(find.textContaining('Add wifi.signal'));
    await tester.tap(find.textContaining('Add wifi.signal'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Exit'));
    await tester.pumpAndSettle();
    expect(find.byType(SchemaEditorScreen), findsNothing);
    expect(find.byType(SchemasScreen), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await openEditor();
    expect(find.textContaining('Add wifi.signal'), findsNothing, reason: 'the draft kept the quick fix');

    expect(find.text('Test in playground'), findsNothing);
    expect(find.text('Exit'), findsOneWidget);
  });
}
