import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/l10n/app_localizations.dart';
import 'package:notoryx_pro/mesh/mesh_health.dart';
import 'package:notoryx_pro/ui/mesh_health_screen.dart';

Widget _app(MeshHealth health) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: MeshHealthView(health: health)),
);

void main() {
  testWidgets('no score yet explains what to do', (tester) async {
    await tester.pumpWidget(_app(const MeshHealth(score: null, findings: [])));
    expect(find.textContaining('Not enough to go on yet'), findsOneWidget);
  });

  testWidgets('shows the score, each finding and advice for the bad ones', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _app(
        const MeshHealth(
          score: 45,
          findings: [
            HealthFinding(
              HealthTopic.delivery,
              HealthLevel.problem,
              count: 4,
              value: 25,
            ),
            HealthFinding(
              HealthTopic.repeaters,
              HealthLevel.note,
              count: 1,
              names: ['Peak'],
            ),
            HealthFinding(HealthTopic.reach, HealthLevel.good, count: 6),
          ],
        ),
      ),
    );
    expect(find.bySemanticsLabel('45 out of 100, Struggling'), findsOneWidget);
    expect(find.text('Direct messages confirmed: 25% of 4'), findsOneWidget);
    expect(find.textContaining('Open a failed message'), findsOneWidget);
    expect(find.text('Repeaters in direct range: 1'), findsOneWidget);
    expect(find.text('Peak'), findsOneWidget);
    expect(find.text('Nodes heard in the last day: 6'), findsOneWidget);
    // Good findings carry no advice.
    expect(find.textContaining('Check the antenna'), findsNothing);
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    handle.dispose();
  });

  testWidgets('grades follow the score', (tester) async {
    await tester.pumpWidget(_app(const MeshHealth(score: 92, findings: [])));
    expect(find.text('Healthy'), findsOneWidget);
    await tester.pumpWidget(_app(const MeshHealth(score: 60, findings: [])));
    expect(find.text('Needs attention'), findsOneWidget);
  });
}
