import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/app/app_controller.dart';
import 'package:notoryx_pro/mesh/model.dart';
import 'package:notoryx_pro/store/mesh_store.dart';
import 'package:notoryx_pro/ui/app.dart';
import 'package:notoryx_pro/ui/nodes_screen.dart';

import 'screens_test.dart' show settle, tearDownApp;

void main() {
  testWidgets('nodes list retains all 510 contacts and scrolls', (
    tester,
  ) async {
    final app = AppController(store: MeshStore.memory());
    final radio = RadioId.meshcore('aa' * 32);
    final now = DateTime.now();
    await tester.runAsync(
      () => app.store.upsertNodes([
        for (var i = 0; i < 510; i++)
          Node(
            key: NodeKey.meshcore(i.toRadixString(16).padLeft(64, '0')),
            radioId: radio,
            name: 'Contact ${i + 1}',
            kind: NodeKind.person,
            lastHeard: now.subtract(Duration(seconds: i)),
          ),
      ]),
    );
    await tester.pumpWidget(NotoryxProApp(app: app));
    await settle(tester);
    await tester.tap(find.text('Nodes'));
    await settle(tester);

    final list = find.descendant(
      of: find.byType(NodesScreen),
      matching: find.byType(ListView),
    );
    expect(list, findsOneWidget);
    final delegate = tester.widget<ListView>(list).childrenDelegate;
    expect(delegate.estimatedChildCount, 510);
    expect(find.text('Contact 1'), findsOneWidget);
    await tester.drag(list, const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(find.text('Contact 1'), findsNothing);
    expect(tester.takeException(), isNull);
    await tearDownApp(tester, app);
  });
}
