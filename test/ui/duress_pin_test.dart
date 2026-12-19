import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/app/app_controller.dart';
import 'package:notoryx_pro/app/app_lock.dart';
import 'package:notoryx_pro/l10n/app_localizations.dart';
import 'package:notoryx_pro/mesh/model.dart';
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
  late AppController app;
  var clock = DateTime(2026, 3, 1, 8);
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
          now: () => clock,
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
    app = AppController(store: store);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: LockSettingsScreen(store: store, auth: auth, app: app),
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

  Future<void> askPin(WidgetTester t, String key, String pin) async {
    await t.tap(find.byKey(Key(key)));
    await settle(t);
    await t.enterText(find.byKey(const Key('pin-ask')), pin);
    await t.tap(find.byKey(const Key('pin-ask-ok')));
    await settle(t);
  }

  Future<void> newPin(WidgetTester t, String pin) async {
    await t.enterText(find.byKey(const Key('pin-new')), pin);
    await t.enterText(find.byKey(const Key('pin-again')), pin);
    await t.tap(find.byKey(const Key('pin-save')));
    await settle(t);
    await settle(t);
  }

  Future<AppPins> stored(WidgetTester t) async =>
      (await t.runAsync(() => AppPins.load(store)))!;

  testWidgets('settings never call the duress PIN wrong: it gets in, sees a '
      'phone with no duress PIN, and changes nothing', (t) async {
    await openSettings(t, duressPin: '1357');
    await askPin(t, 'pin-duress', '1357');
    expect(find.text('Wrong PIN'), findsNothing);
    expect(find.byType(DuressScreen), findsOneWidget);
    expect(app.decoy, isTrue, reason: 'and the alarm was raised');
    // It looks as if no duress PIN had ever been set.
    expect(find.byKey(const Key('duress-remove')), findsNothing);
    // The note about what shows a hidden beacon is the same for everyone.
    expect(
      find.textContaining('Only typing your own PIN shows it'),
      findsOneWidget,
    );
    await t.enterText(find.byKey(const Key('duress-pin')), '4444');
    await t.ensureVisible(find.byKey(const Key('duress-save')));
    await t.pump();
    await t.tap(find.byKey(const Key('duress-save')));
    await settle(t);
    expect(find.text('Saved'), findsOneWidget);
    final pins = await stored(t);
    expect(await t.runAsync(() => pins.check('1357')), PinMatch.duress);
    expect(await t.runAsync(() => pins.check('4444')), PinMatch.none);
    await finish(t);
  });

  testWidgets('my own PIN opens the real duress settings', (t) async {
    await openSettings(t, duressPin: '1357');
    await askPin(t, 'pin-duress', '2468');
    expect(find.byType(DuressScreen), findsOneWidget);
    expect(app.decoy, isFalse);
    final note = t.widget<Text>(find.byKey(const Key('duress-reveal-note')));
    expect(note.data, contains('Only typing your own PIN shows it'));
    expect(note.data, contains('fingerprint, face or phone unlock'));
    await t.drag(find.byType(ListView).last, const Offset(0, -800));
    await t.pump();
    expect(find.byKey(const Key('duress-remove')), findsOneWidget);
    await finish(t);
  });

  testWidgets('"Change PIN" with the duress PIN changes only the duress PIN', (
    t,
  ) async {
    await openSettings(t, duressPin: '1357');
    await askPin(t, 'pin-set', '1357');
    expect(find.text('Wrong PIN'), findsNothing);
    await newPin(t, '5555');
    final pins = await stored(t);
    expect(await t.runAsync(() => pins.check('2468')), PinMatch.real);
    expect(await t.runAsync(() => pins.check('5555')), PinMatch.duress);
    expect(await t.runAsync(() => pins.check('1357')), PinMatch.none);
    await finish(t);
  });

  testWidgets('changing my own PIN keeps the duress PIN', (t) async {
    await openSettings(t, duressPin: '1357');
    await askPin(t, 'pin-set', '2468');
    await newPin(t, '9999');
    final pins = await stored(t);
    expect(await t.runAsync(() => pins.check('9999')), PinMatch.real);
    expect(await t.runAsync(() => pins.check('1357')), PinMatch.duress);
    await finish(t);
  });

  testWidgets('my new PIN cannot be the duress PIN, and the message does not '
      'say why', (t) async {
    await openSettings(t, duressPin: '1357');
    await askPin(t, 'pin-set', '2468');
    await newPin(t, '1357');
    expect(find.text('Choose a different PIN.'), findsOneWidget);
    final pins = await stored(t);
    expect(await t.runAsync(() => pins.check('2468')), PinMatch.real);
    expect(await t.runAsync(() => pins.check('1357')), PinMatch.duress);
    await finish(t);
  });

  testWidgets('a beacon the duress PIN started comes into view with my own '
      'PIN in settings', (t) async {
    final ch = ChannelConversation(RadioId.meshtastic(1), 0);
    Future<void> hiddenBeacon() => t.runAsync(
      () =>
          app.startBeacon(ch, every: const Duration(minutes: 5), hidden: true),
    );

    await openSettings(t, duressPin: '1357');
    await hiddenBeacon();
    expect(app.shownBeacon, isNull);
    // The duress PIN in settings leaves it hidden.
    await askPin(t, 'pin-duress', '1357');
    expect(app.shownBeacon, isNull);
    await t.pageBack();
    await settle(t);
    await t.pump(const Duration(seconds: 1));
    await askPin(t, 'pin-duress', '2468');
    expect(app.shownBeacon, isNotNull);
    await t.runAsync(() => app.beacon.value!.stop());
    await finish(t);
  });

  testWidgets('turning the lock off never shows a hidden beacon: not in the '
      'same session, not after a restart, not after a phone unlock', (t) async {
    final ch = ChannelConversation(RadioId.meshtastic(1), 0);
    Future<bool> lockOn() async =>
        (await t.runAsync(() => LockSettings.load(store)))!.on;
    await openSettings(t, duressPin: '1357');
    await t.runAsync(
      () =>
          app.startBeacon(ch, every: const Duration(minutes: 5), hidden: true),
    );
    // Path 1: the duress PIN was typed, then the lock is turned off with
    // the phone's own unlock.
    await askPin(t, 'pin-duress', '1357');
    await t.pageBack();
    await settle(t);
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.byKey(const Key('lock-on')));
    await settle(t);
    expect(await lockOn(), isFalse);
    expect(app.shownBeacon, isNull);
    // The app is killed and opened again: still hidden.
    await t.pumpWidget(const SizedBox());
    await t.runAsync(app.shutdown);
    app = AppController(store: store);
    await t.runAsync(app.restoreBeacon);
    expect(app.beacon.value!.hidden, isTrue);
    expect(app.shownBeacon, isNull);

    // Path 2: a fresh start (decoy is forgotten), the lock is on, and it is
    // turned off after the phone's own unlock.
    await t.runAsync(() => const LockSettings(on: true).save(store));
    expect(app.decoy, isFalse);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: LockSettingsScreen(store: store, auth: auth, app: app),
      ),
    );
    await settle(t);
    await t.tap(find.byKey(const Key('lock-on')));
    await settle(t);
    expect(await lockOn(), isFalse);
    expect(app.shownBeacon, isNull);
    // The PINs are still there for the owner: lock on again, real PIN.
    await t.tap(find.byKey(const Key('lock-on')));
    await settle(t);
    await askPin(t, 'pin-duress', '2468');
    expect(app.shownBeacon, isNotNull);
    await t.runAsync(() => app.beacon.value!.stop());
    await finish(t);
  });

  testWidgets('"Remove PIN" with the duress PIN only sets the PINs aside; my '
      'own PIN brings them and a hidden beacon back', (t) async {
    final ch = ChannelConversation(RadioId.meshtastic(1), 0);
    await openSettings(t, duressPin: '1357');
    await t.runAsync(
      () =>
          app.startBeacon(ch, every: const Duration(minutes: 5), hidden: true),
    );
    await askPin(t, 'pin-remove', '1357');
    await settle(t);
    // To the onlooker the PIN is gone.
    expect(await t.runAsync(() => AppPins.load(store)), isNull);
    expect(find.byKey(const Key('pin-remove')), findsNothing);
    expect(find.text('Set PIN'), findsOneWidget);
    expect(app.shownBeacon, isNull);
    // They set a new one: it only replaces the duress PIN.
    await t.tap(find.byKey(const Key('pin-set')));
    await settle(t);
    await newPin(t, '5555');
    var pins = await stored(t);
    expect(await t.runAsync(() => pins.check('5555')), PinMatch.duress);
    expect(await t.runAsync(() => pins.check('2468')), PinMatch.real);
    expect(app.shownBeacon, isNull);
    // It may have been the owner, not knowing their PIN was kept: the new
    // PIN raises no alarm. And it counted as one wrong guess at the real
    // PIN.
    expect(pins.quiet, isTrue);
    expect((await t.runAsync(() => PinThrottle.load(store)))!.fails, 1);

    // Again, and this time the owner sets their own PIN back.
    await askPin(t, 'pin-remove', '5555');
    await settle(t);
    await t.tap(find.byKey(const Key('pin-set')));
    await settle(t);
    await newPin(t, '2468');
    pins = await stored(t);
    expect(await t.runAsync(() => pins.check('2468')), PinMatch.real);
    expect(await t.runAsync(() => pins.check('5555')), PinMatch.duress);
    expect(app.shownBeacon, isNotNull);
    expect(app.decoy, isFalse);
    await t.runAsync(() => app.beacon.value!.stop());
    await finish(t);
  });

  testWidgets('with the duress PIN, "Change PIN" takes my own PIN like any '
      'other: nothing is refused, nothing is saved', (t) async {
    await openSettings(t, duressPin: '1357');
    final before = (await stored(t)).encode();
    await askPin(t, 'pin-set', '1357');
    await newPin(t, '2468');
    // Exactly what a change to any other PIN shows: the dialog closes and
    // nothing is said.
    expect(find.byKey(const Key('pin-new')), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('Choose a different PIN.'), findsNothing);
    final pins = await stored(t);
    expect(pins.encode(), before);
    expect(await t.runAsync(() => pins.check('2468')), PinMatch.real);
    expect(await t.runAsync(() => pins.check('1357')), PinMatch.duress);
    expect(app.decoy, isTrue);
    expect((await t.runAsync(() => PinThrottle.load(store)))!.fails, 0);

    // The same with a PIN that is nobody's.
    await askPin(t, 'pin-set', '1357');
    await newPin(t, '7777');
    expect(find.byKey(const Key('pin-new')), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    await finish(t);
  });

  testWidgets('with the duress PIN, every new PIN counts as a guess at my '
      'own, so guessing it there hits the same wait as the lock screen', (
    t,
  ) async {
    await openSettings(t, duressPin: '1357');
    var current = '1357';
    for (var i = 0; i < PinThrottle.free; i++) {
      await askPin(t, 'pin-set', current);
      current = '700$i';
      await newPin(t, current);
      final pins = await stored(t);
      expect(await t.runAsync(() => pins.check(current)), PinMatch.duress);
      expect(pins.quiet, isFalse, reason: 'this one still raises the alarm');
      expect((await t.runAsync(() => PinThrottle.load(store)))!.fails, i + 1);
    }
    // Now there is a wait, and no PIN gets as far as the new PIN dialog.
    await askPin(t, 'pin-set', current);
    expect(find.textContaining('Too many wrong PINs'), findsOneWidget);
    expect(find.byKey(const Key('pin-new')), findsNothing);
    final pins = await stored(t);
    expect(await t.runAsync(() => pins.check('2468')), PinMatch.real);
    await finish(t);
  });

  testWidgets('the note says how to get a removed PIN back', (t) async {
    await openSettings(t, duressPin: '1357');
    await askPin(t, 'pin-duress', '2468');
    expect(
      find.textContaining('choose Set PIN and enter your own PIN'),
      findsOneWidget,
    );
    await finish(t);
  });

  testWidgets('the phone unlock does not bring a hidden beacon into view', (
    t,
  ) async {
    await openLocked(t, duressPin: '1357');
    auth.next = UnlockResult.unlocked;
    await t.tap(find.byKey(const Key('lock-unlock')));
    await settle(t);
    expect(cover, findsNothing);
    expect(real, 0, reason: 'only the real PIN reveals it');
    await finish(t);
  });

  testWidgets('wrong PINs on the lock screen are slowed down', (t) async {
    await openLocked(t, duressPin: '1357');
    for (var i = 0; i < PinThrottle.free; i++) {
      await type(t, '0000');
    }
    expect(
      find.text('Too many wrong PINs. Try again in 30 s.'),
      findsOneWidget,
    );
    // The right PIN is not even checked during the wait.
    await type(t, '2468');
    expect(cover, findsOneWidget);
    expect(real, 0);
    // The line goes away by itself when the wait is over.
    await t.pump(const Duration(seconds: 31));
    expect(find.textContaining('Too many wrong PINs'), findsNothing);
    clock = clock.add(const Duration(seconds: 31));
    await type(t, '2468');
    expect(cover, findsNothing);
    expect(real, 1);
    await finish(t);
  });

  testWidgets('locked, the app behind the cover cannot take focus', (t) async {
    await openLocked(t);
    ExcludeFocus guard() => t.widget(
      find
          .ancestor(
            of: find.text('secret'),
            matching: find.byType(ExcludeFocus),
          )
          .first,
    );
    expect(guard().excluding, isTrue);
    await type(t, '2468');
    expect(guard().excluding, isFalse);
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
    await t.ensureVisible(find.byKey(const Key('duress-save')));
    await t.pump();
    await t.tap(find.byKey(const Key('duress-save')));
    await settle(t);
    expect(find.text('Must be different from your own PIN.'), findsOneWidget);
    await t.enterText(find.byKey(const Key('duress-pin')), '1357');
    await t.ensureVisible(find.byKey(const Key('duress-save')));
    await t.pump();
    await t.tap(find.byKey(const Key('duress-save')));
    await settle(t);
    final pins = (await t.runAsync(() => AppPins.load(store)))!;
    expect(await t.runAsync(() => pins.check('1357')), PinMatch.duress);
    await t.drag(find.byType(ListView).last, const Offset(0, -800));
    await t.pump();
    expect(find.byKey(const Key('duress-remove')), findsOneWidget);
    await finish(t);
  });

  testWidgets('long waits are shown in minutes', (t) async {
    late AppLocalizations l;
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) {
            l = AppLocalizations.of(context);
            return const SizedBox();
          },
        ),
      ),
    );
    expect(pinWaitText(l, const Duration(seconds: 30)), contains('30 s'));
    expect(pinWaitText(l, const Duration(minutes: 2)), contains('120 s'));
    expect(pinWaitText(l, const Duration(seconds: 121)), contains('3 min'));
    expect(pinWaitText(l, const Duration(minutes: 15)), contains('15 min'));
  });
}
