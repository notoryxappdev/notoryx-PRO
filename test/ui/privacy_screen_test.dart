import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/l10n/app_localizations.dart';
import 'package:notoryx_pro/ui/privacy_screen.dart';

Future<void> show(
  WidgetTester t,
  PrivacyFacts facts, {
  Locale? locale,
  double width = 420,
  ValueChanged<bool>? onShareStats,
}) async {
  t.view.physicalSize = Size(width, 3000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: PrivacyView(facts, onShareStats: onShareStats),
    ),
  );
  await t.pumpAndSettle();
}

/// The On / Off / count text at the end of a row.
String stateOf(WidgetTester t, String key) {
  final row = find.descendant(
    of: find.byKey(Key(key)),
    matching: find.byType(ListTile),
  );
  expect(row, findsOneWidget, reason: key);
  return (t.widget<ListTile>(row).trailing! as Text).data!;
}

void main() {
  testWidgets('a fresh install shares nothing, and says so in words', (
    t,
  ) async {
    await show(t, const PrivacyFacts());
    expect(find.text('Privacy'), findsOneWidget);
    for (final k in [
      'privacy-coverage',
      'privacy-feeds',
      'privacy-bridge',
      'privacy-moderation',
      'privacy-webhooks',
      'privacy-lock',
    ]) {
      expect(stateOf(t, k), 'Off', reason: k);
    }
    expect(stateOf(t, 'privacy-tiles'), 'Always');
    // No vault: encryption isn't available on this device.
    expect(stateOf(t, 'privacy-encryption'), 'Not on this device');
    expect(
      find.text('Off: coverage readings stay on this phone.'),
      findsOneWidget,
    );
  });

  testWidgets('what is on shows as On or as a count', (t) async {
    await show(
      t,
      const PrivacyFacts(
        coverageSharing: true,
        feeds: 2,
        bridges: 1,
        moderation: true,
        webhooks: true,
        encrypted: true,
        appLock: true,
      ),
    );
    expect(stateOf(t, 'privacy-coverage'), 'On');
    expect(stateOf(t, 'privacy-feeds'), '2');
    expect(stateOf(t, 'privacy-bridge'), '1');
    expect(stateOf(t, 'privacy-moderation'), 'On');
    expect(stateOf(t, 'privacy-webhooks'), 'On');
    expect(stateOf(t, 'privacy-encryption'), 'On');
    expect(stateOf(t, 'privacy-lock'), 'On');
    expect(
      find.textContaining('upload to the NOTORYX coverage map'),
      findsOneWidget,
    );
  });

  testWidgets('network stats sharing starts off and is switched here', (
    t,
  ) async {
    final asked = <bool>[];
    await show(t, const PrivacyFacts(), onShareStats: asked.add);
    final off = t.widget<SwitchListTile>(
      find.byKey(const Key('privacy-stats')),
    );
    expect(off.value, isFalse);
    expect(find.text('Share network stats'), findsOneWidget);
    expect(find.textContaining('meshmayhem.org'), findsOneWidget);
    expect(
      find.textContaining('Never messages, names or locations'),
      findsOneWidget,
    );
    expect(find.textContaining('sees your IP address'), findsOneWidget);
    await t.tap(find.byKey(const Key('privacy-stats')));
    expect(asked, [true]);

    await show(
      t,
      const PrivacyFacts(statsSharing: true),
      onShareStats: asked.add,
    );
    final on = t.widget<SwitchListTile>(find.byKey(const Key('privacy-stats')));
    expect(on.value, isTrue);
    await t.tap(find.byKey(const Key('privacy-stats')));
    expect(asked, [true, false]);
  });

  testWidgets('where it cannot be changed the switch is greyed out', (t) async {
    await show(t, const PrivacyFacts());
    final tile = t.widget<SwitchListTile>(
      find.byKey(const Key('privacy-stats')),
    );
    expect(tile.onChanged, isNull);
  });

  testWidgets('long German text fits a narrow phone', (t) async {
    await show(
      t,
      const PrivacyFacts(encrypted: false),
      locale: const Locale('de'),
      width: 320,
    );
    expect(t.takeException(), isNull);
    expect(find.text('Datenschutz'), findsOneWidget);
    expect(stateOf(t, 'privacy-encryption'), 'Aus');
  });
}
