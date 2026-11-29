import 'package:confdb_studio/app.dart';
import 'package:confdb_studio/data/fake/fake_repository.dart';
import 'package:confdb_studio/shell/status_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('boots into Home with the rail and the status bar', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ConfdbStudioApp(
        repository: FakeConfdbRepository(scenario: const FakeScenario(latency: Duration.zero)),
      ),
    );
    await tester.pumpAndSettle();

    for (final label in ['Home', 'Schemas', 'Data', 'Snaps', 'Remote', 'Activity', 'Keys']) {
      expect(
        find.descendant(of: find.byType(NavigationRail), matching: find.text(label)),
        findsOneWidget,
        reason: label,
      );
    }
    expect(find.text('Needs attention'), findsOneWidget);
    expect(find.byType(StatusBar), findsOneWidget);
    expect(find.text(' · snapd 2.77'), findsOneWidget);
    expect(find.text('confdb on'), findsOneWidget);
  });
}
