import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/app/app_controller.dart';
import 'package:notoryx_pro/app/radio_target.dart';
import 'package:notoryx_pro/demo/demo_radio.dart';
import 'package:notoryx_pro/l10n/app_localizations.dart';
import 'package:notoryx_pro/mesh/check_in.dart';
import 'package:notoryx_pro/mesh/mesh.dart';
import 'package:notoryx_pro/store/mesh_store.dart';
import 'package:notoryx_pro/ui/beacon_sheet.dart';
import 'package:notoryx_pro/ui/safety_screen.dart';

void main() {
  final meshes = <String, (TcpTarget, String)>{
    'MeshCore': (demoTarget, 'Trailhead'),
    'Meshtastic': (demoMeshtasticTarget, 'Summit Hut'),
  };

  for (final MapEntry(key: mesh, value: (target, contact)) in meshes.entries) {
    testWidgets('$mesh demo: pick a contact, tap a status, ask everyone, and '
        'see the beacon acknowledged', (t) async {
      t.view.physicalSize = const Size(420, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final store = MeshStore.memory();
      final app = AppController(
        store: store,
        links: DemoLinks(chatter: const Duration(hours: 1), random: Random(7)),
      );
      final c = (await t.runAsync(() => app.connect(target)))!;
      await t.runAsync(app.safety.start);
      Future<void> settle([int ms = 200]) async {
        for (var i = 0; i < 8; i++) {
          await t.runAsync(
            () => Future<void>.delayed(Duration(milliseconds: ms ~/ 8)),
          );
          // The demo radio's timers follow the test clock.
          await t.pump(Duration(milliseconds: ms ~/ 8));
        }
      }

      await t.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Column(
            children: [
              BeaconBanner(app: app),
              Expanded(child: SafetyScreen(app: app)),
            ],
          ),
        ),
      );
      await settle();
      FilledButton status(CheckInStatus s) =>
          t.widget(find.byKey(Key('safety-status-${s.name}')));
      // All six statuses are there, and do nothing until there is someone
      // to send to.
      for (final s in CheckInStatus.values) {
        expect(status(s).onPressed, isNull);
      }

      await t.tap(find.byKey(const Key('safety-add')));
      await settle();
      await t.tap(find.text(contact).last);
      await settle();
      final dm = app.safety.plan.members.single;
      expect(find.byKey(Key('safety-member-${dm.key}')), findsOneWidget);

      await t.tap(find.byKey(const Key('safety-status-atCamp')));
      await settle(600);
      expect(find.byKey(const Key('safety-last')), findsOneWidget);
      final out = (await t.runAsync(
        () => store.messages(dm),
      ))!.where((m) => m.message.outgoing).toList();
      expect(
        CheckIn.tryParse(out.single.message.text)!.status,
        CheckInStatus.atCamp,
      );

      await t.tap(find.byKey(const Key('safety-ask-all')));
      await settle(600);
      expect(find.text('No answer yet'), findsOneWidget);
      // The demo contact replies within a few seconds.
      await settle(9000);
      expect(find.text('No answer yet'), findsNothing);
      expect(find.textContaining('1 of 1 answered'), findsOneWidget);

      // A beacon to the same contact: the banner says who acknowledged.
      await t.runAsync(
        () => app.startBeacon(dm, every: const Duration(minutes: 5)),
      );
      await settle();
      expect(find.textContaining('Distress beacon on'), findsOneWidget);
      await settle(9000);
      expect(
        find.text('Acknowledged by $contact. Beacon stopped.'),
        findsOneWidget,
      );
      await t.tap(find.byKey(const Key('beacon-stop')));
      await settle();
      expect(app.beacon.value, isNull);
      expect(find.byKey(const Key('beacon-stop')), findsNothing);
      expect(c.radio, isNotNull);

      await t.pumpWidget(const SizedBox());
      await t.runAsync(app.shutdown);
      final closing = store.close();
      await t.pump(const Duration(seconds: 1));
      await t.runAsync(() => closing);
    });
  }

  testWidgets('a beacon started by the duress PIN shows no banner', (t) async {
    final store = MeshStore.memory();
    final app = AppController(store: store);
    final ch = ChannelConversation(RadioId.meshtastic(1), 0);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: BeaconBanner(app: app)),
      ),
    );
    await t.runAsync(
      () =>
          app.startBeacon(ch, every: const Duration(minutes: 5), hidden: true),
    );
    await t.pump(const Duration(milliseconds: 200));
    expect(app.beacon.value, isNotNull);
    expect(find.byType(Text), findsNothing);
    // The owner's PIN brings it up.
    app.revealBeacon();
    await t.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const Key('beacon-stop')), findsOneWidget);
    await t.runAsync(() => app.beacon.value!.stop());
    await t.pumpWidget(const SizedBox());
    final closing = store.close();
    await t.pump(const Duration(seconds: 1));
    await t.runAsync(() => closing);
  });
}
