import 'package:confdb_studio/app.dart';
import 'package:confdb_studio/data/fake/fake_repository.dart';
import 'package:confdb_studio/screens/data/data_explorer_screen.dart';
import 'package:confdb_studio/screens/schemas/schemas_screen.dart';
import 'package:confdb_studio/state/app_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> open(WidgetTester tester, AppRoute route) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = FakeConfdbRepository(scenario: const FakeScenario(latency: Duration.zero));
    await tester.pumpWidget(ConfdbStudioApp(repository: repo, initialRoute: route));
    await tester.pumpAndSettle();
  }

  testWidgets('Home connects a plug from Needs attention, and the connection shows in Activity', (tester) async {
    await open(tester, const HomeRoute());
    expect(find.textContaining('browser-proxy can’t reach proxy-state', findRichText: true), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await tester.pumpAndSettle();
    expect(find.textContaining('browser-proxy can’t reach', findRichText: true), findsNothing);
    expect(find.textContaining('Connect browser-proxy:proxy-state', findRichText: true), findsOneWidget, reason: 'recent activity');
  });

  testWidgets('the status bar’s problem count opens the schemas with problems', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester, const HomeRoute());
    await tester.tap(find.bySemanticsLabel(RegExp('^1 error, 2 warnings')));
    await tester.pumpAndSettle();
    expect(find.byType(SchemasScreen), findsOneWidget);
    expect(find.text('network'), findsOneWidget);
    expect(find.text('telemetry'), findsOneWidget);
    expect(find.text('fleet'), findsNothing, reason: 'lints clean');
    semantics.dispose();
  });

  testWidgets('Ctrl+K finds a key and opens it in Data', (tester) async {
    await open(tester, const HomeRoute());
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'band wifi-state');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(DataExplorerScreen), findsOneWidget);
    expect(find.text('acme/network/wifi-state'), findsOneWidget);
  });

  testWidgets('Snaps lists who plugs each view, and the map keeps the switches', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester, const SnapsRoute(pivot: SnapsPivot.byView));
    expect(find.bySemanticsLabel(RegExp('^Snaps by view')), findsOneWidget);
    expect(find.text('No snap plugs this view'), findsOneWidget, reason: 'telemetry-read');

    await tester.tap(find.text('Map'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('^Snap access by view')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Connect browser-proxy:proxy-state')), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('with Remote off, it’s gone from the rail, the palette and its route', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ConfdbStudioApp(
        repository: FakeConfdbRepository(scenario: const FakeScenario(latency: Duration.zero)),
        initialRoute: const RemoteRoute(),
        remoteEnabled: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Needs attention'), findsOneWidget, reason: 'the Remote route falls back to Home');
    final rail = find.byType(NavigationRail);
    expect(find.descendant(of: rail, matching: find.text('Remote')), findsNothing);
    expect(find.descendant(of: rail, matching: find.text('Activity')), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'remote');
    await tester.pumpAndSettle();
    expect(find.text('Nothing matches'), findsOneWidget);
  });

  testWidgets('Home’s summary cards count schemas and snaps, and open their pages', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester, const HomeRoute());
    final schemas = find.bySemanticsLabel(
      RegExp(r'^Schemas: 3 schemas\. 2 on this device, 1 draft, 1 only in the Store\. 1 schema with errors'),
    );
    expect(schemas, findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^Snaps: 4 snaps\..*1 plug not connected')), findsOneWidget);
    await tester.tap(schemas);
    await tester.pumpAndSettle();
    expect(find.byType(SchemasScreen), findsOneWidget);
    semantics.dispose();
  });
}
