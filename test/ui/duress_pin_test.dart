import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/app/app_controller.dart';
import 'package:notoryx_pro/app/app_lock.dart';
import 'package:notoryx_pro/l10n/app_localizations.dart';
import 'package:notoryx_pro/store/mesh_store.dart';
import 'package:notoryx_pro/ui/lock_gate.dart';

class FakeAuth implements DeviceAuth {
  UnlockResult next = UnlockResult.failed;
  int asked = 0;
  @override
  Future<bool> available() async => true;
  @override
  Future<UnlockResult> unlock(String reason) async {
    asked++;
    return next;
  }
}

void main() {
  late MeshStore store;
  late FakeAuth auth;
  late int duress;
  late int real;
  final cover = find.byKey(const Key('lock-cover'));

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> savePins(WidgetTester t, {String? duressPin}) async {
    await t.runAsync(() async {
      var pins = await AppPins.create('2468', iterations: 10);
      if (duressPin != null) pins = await pins.withDuress(duressPin);
      await pins.save(store);
    });
  }

  Future<void> openLocked(WidgetTester t, {String? duressPin}) async {
    store = MeshStore.memory();
    auth = FakeAuth();
    duress = 0;
    real = 0;
    await t.runAsync(() => const LockSettings(on: true).save(store));
    await savePins(t, duressPin: duressPin);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (_, child) => LockGate(
          store: store,
          auth: auth,
          startLocked: true,
          onDuress: () => duress++,
          onRealPin: () => real++,
          child: child!,
        ),
        home: const Scaffold(body: Text('secret')),
      ),
    );
    await settle(t);
  }

  Future<void> type(WidgetTester t, String pin) async {
    await t.enterText(find.byKey(const Key('lock-pin')), pin);
    await t.tap(find.byKey(const Key('lock-pin-unlock')));
    await settle(t);
  }

  Future<void> finish(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    final closing = store.close();
    await t.pump(const Duration(seconds: 1));
    await t.runAsync(() => closing);
  }

  /// Everything a person could see, as text.
  List<String> visibleText(WidgetTester t) => [
    for (final w in t.widgetList<Text>(find.byType(Text))) w.data ?? '',
  ];

  testWidgets('with a PIN the cover asks for it and does not prompt the '
      'phone by itself', (t) async {
    await openLocked(t);
    expect(cover, findsOneWidget);
    expect(find.byKey(const Key('lock-pin')), findsOneWidget);
    expect(auth.asked, 0);
    await finish(t);
  });

  testWidgets('a wrong PIN stays locked and says so', (t) async {
    await openLocked(t, duressPin: '1357');
    await type(t, '9999');
    expect(cover, findsOneWidget);
    expect(find.text('Wrong PIN'), findsOneWidget);
    expect((duress, real), (0, 0));
    await finish(t);
  });

  testWidgets('the real PIN unlocks and reports it', (t) async {
    await openLocked(t, duressPin: '1357');
    await type(t, '2468');
    expect(cover, findsNothing);
    expect((duress, real), (0, 1));
    await finish(t);
  });

  testWidgets('the duress PIN unlocks with exactly the same screen', (t) async {
    await openLocked(t, duressPin: '1357');
    await type(t, '2468');
    final normal = visibleText(t);
    await finish(t);

    await openLocked(t, duressPin: '1357');
    await type(t, '1357');
    expect(cover, findsNothing);
    expect((duress, real), (1, 0));
    expect(visibleText(t), normal);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byType(Dialog), findsNothing);
    await finish(t);
  });

  testWidgets('the cover looks the same with and without a duress PIN', (
    t,
  ) async {
    await openLocked(t);
    final without = visibleText(t);
    await finish(t);
    await openLocked(t, duressPin: '1357');
    expect(visibleText(t), without);
    await finish(t);
  });

  testWidgets('the phone unlock still works beside the PIN', (t) async {
    await openLocked(t);
    auth.next = UnlockResult.unlocked;
    await t.tap(find.byKey(const Key('lock-unlock')));
    await settle(t);
    expect(cover, findsNothing);
    expect((auth.asked, duress, real), (1, 0, 0));
    await finish(t);
  });

  Future<void> openSettings(WidgetTester t, {String? duressPin}) async {
    store = MeshStore.memory();
    auth = FakeAuth()..next = UnlockResult.unlocked;
    await t.runAsync(() => const LockSettings(on: true).save(store));
    if (duressPin != null) await savePins(t, duressPin: duressPin);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: LockSettingsScreen(
          store: store,
          auth: auth,
          app: AppController(store: store),
        ),
      ),
    );
    await settle(t);
  }

  testWidgets('a PIN is set after the phone check, typed twice', (t) async {
    await openSettings(t);
    expect(find.byKey(const Key('pin-duress')), findsNothing);
    await t.tap(find.byKey(const Key('pin-set')));
    await settle(t);
    expect(auth.asked, 1);
    await t.enterText(find.byKey(const Key('pin-new')), '2468');
    await t.enterText(find.byKey(const Key('pin-again')), '2469');
    await t.tap(find.byKey(const Key('pin-save')));
    await settle(t);
    expect(find.text("The PINs don't match."), findsOneWidget);
    await t.enterText(find.byKey(const Key('pin-again')), '2468');
    await t.tap(find.byKey(const Key('pin-save')));
    for (var i = 0; i < 10; i++) {
      await settle(t);
    }
    final pins = (await t.runAsync(() => AppPins.load(store)))!;
    expect(pins.duress, isNull);
    expect(find.byKey(const Key('pin-duress')), findsOneWidget);
    await finish(t);
  });

  testWidgets('the duress PIN cannot open the duress settings', (t) async {
    await openSettings(t, duressPin: '1357');
    // The tile is there whether or not a duress PIN exists, and says
    // nothing about it.
    await t.tap(find.byKey(const Key('pin-duress')));
    await settle(t);
    await t.enterText(find.byKey(const Key('pin-ask')), '1357');
    await t.tap(find.byKey(const Key('pin-ask-ok')));
    await settle(t);
    expect(find.byType(DuressScreen), findsNothing);
    expect(find.text('Wrong PIN'), findsOneWidget);

    await t.tap(find.byKey(const Key('pin-duress')));
    await settle(t);
    await t.enterText(find.byKey(const Key('pin-ask')), '2468');
    await t.tap(find.byKey(const Key('pin-ask-ok')));
    await settle(t);
    expect(find.byType(DuressScreen), findsOneWidget);
    await finish(t);
  });

  testWidgets('the duress PIN must differ from the real one', (t) async {
    store = MeshStore.memory();
    await savePins(t);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: DuressScreen(
          store: store,
          app: AppController(store: store),
        ),
      ),
    );
    await settle(t);
    await t.enterText(find.byKey(const Key('duress-pin')), '2468');
    await t.tap(find.byKey(const Key('duress-save')));
    await settle(t);
    expect(find.text('Must be different from your own PIN.'), findsOneWidget);
    await t.enterText(find.byKey(const Key('duress-pin')), '1357');
    await t.tap(find.byKey(const Key('duress-save')));
    await settle(t);
    final pins = (await t.runAsync(() => AppPins.load(store)))!;
    expect(await t.runAsync(() => pins.check('1357')), PinMatch.duress);
    expect(find.byKey(const Key('duress-remove')), findsOneWidget);
    await finish(t);
  });
}
