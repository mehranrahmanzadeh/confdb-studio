import 'package:confdb_studio/app.dart';
import 'package:confdb_studio/data/fake/fake_repository.dart';
import 'package:confdb_studio/data/fake/sample_data.dart';
import 'package:confdb_studio/state/app_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a signed schema with unsigned draft changes gets a badge in the untitled column', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = FakeConfdbRepository(scenario: const FakeScenario(latency: Duration.zero));
    await tester.pumpWidget(ConfdbStudioApp(repository: repo, initialRoute: const SchemasRoute()));
    await tester.pumpAndSettle();
    // The sample data has one draft: of network, which is signed.
    expect(find.text('Draft changes'), findsOneWidget);
    expect(find.byTooltip(RegExp(r'\d+ changes? not signed yet')), findsOneWidget);

    await tester.runAsync(() => repo.discardDraft(networkId));
    await tester.pumpWidget(ConfdbStudioApp(repository: repo, initialRoute: const SchemasRoute()));
    await tester.pumpAndSettle();
    expect(find.text('Draft changes'), findsNothing);

    // A saved draft that matches the signed revision isn't a draft anywhere in the list.
    await tester.runAsync(() => repo.saveDraft(networkRev4.copyWith(isDraft: true, baseRevision: networkRev4.revision)));
    await tester.pumpWidget(ConfdbStudioApp(repository: repo, initialRoute: const SchemasRoute()));
    await tester.pumpAndSettle();
    expect(find.text('Draft changes'), findsNothing);
    expect(find.text('Drafts 0'), findsOneWidget);
    await tester.tap(find.byTooltip('Actions for acme/network'));
    await tester.pumpAndSettle();
    expect(find.text('Discard draft'), findsNothing);
  });

  testWidgets('signed out, the lifecycle still ends with a Store badge', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = FakeConfdbRepository(scenario: const FakeScenario(latency: Duration.zero, storeSignedOut: true));
    await tester.pumpWidget(ConfdbStudioApp(repository: repo, initialRoute: const SchemasRoute()));
    await tester.pumpAndSettle();
    expect(find.text('Store · signed out'), findsNWidgets(2), reason: 'network and telemetry');
  });

  testWidgets('editing a draft back to the signed revision removes it', (tester) async {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = FakeConfdbRepository(scenario: const FakeScenario(latency: Duration.zero));
    await tester.runAsync(() => repo.discardDraft(networkId));
    await tester.pumpWidget(ConfdbStudioApp(repository: repo, initialRoute: const SchemaEditorRoute(networkId)));
    await tester.pumpAndSettle();
    expect(find.text('Signed rev 4 · no unsigned changes'), findsOneWidget);

    final request = find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'request').first;
    final original = tester.widget<TextField>(request).controller!.text;
    await tester.enterText(request, '${original}2');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect((await tester.runAsync(repo.listDrafts))!.map((d) => d.id), [networkId]);
    expect(find.text('Local draft · based on signed rev 4'), findsOneWidget);

    await tester.enterText(request, original);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(await tester.runAsync(repo.listDrafts), isEmpty);
    expect(find.text('Signed rev 4 · no unsigned changes'), findsOneWidget);
  });
}
