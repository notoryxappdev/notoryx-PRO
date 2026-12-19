import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/app/app_lock.dart';
import 'package:notoryx_pro/mesh/model.dart';
import 'package:notoryx_pro/store/mesh_store.dart';

void main() {
  test('only 4 to 8 digits are a PIN', () {
    expect(AppPins.valid('1234'), isTrue);
    expect(AppPins.valid('12345678'), isTrue);
    expect(AppPins.valid('123'), isFalse);
    expect(AppPins.valid('123456789'), isFalse);
    expect(AppPins.valid('12a4'), isFalse);
  });

  test('the real and duress PINs are told apart; nothing else opens', () async {
    var pins = await AppPins.create('2468', random: Random(1), iterations: 10);
    expect(await pins.check('2468'), PinMatch.real);
    expect(await pins.check('1357'), PinMatch.none);
    pins = await pins.withDuress('1357');
    expect(await pins.check('2468'), PinMatch.real);
    expect(await pins.check('1357'), PinMatch.duress);
    expect(await pins.check('0000'), PinMatch.none);
    expect(await pins.check(''), PinMatch.none);
    pins = await pins.withDuress(null);
    expect(await pins.check('1357'), PinMatch.none);
  });

  test('PINs are saved as hashes and read back', () async {
    final store = MeshStore.memory();
    final pins = await (await AppPins.create(
      '2468',
      iterations: 10,
    )).withDuress('1357');
    await pins.save(store);
    final saved = (await store.preference(AppPins.prefName))!;
    expect(saved, isNot(contains('2468')));
    expect(saved, isNot(contains('1357')));
    final back = (await AppPins.load(store))!;
    expect(await back.check('1357'), PinMatch.duress);
    await AppPins.clear(store);
    expect(await AppPins.load(store), isNull);
    await store.close();
  });

  test('two installs do not share hashes', () async {
    final a = await AppPins.create('2468', iterations: 10);
    final b = await AppPins.create('2468', iterations: 10);
    expect(a.real, isNot(b.real));
  });

  test('duress settings round trip and default to doing nothing', () {
    expect(DuressSettings.decode(null).conversation, isNull);
    expect(DuressSettings.decode('{').conversation, isNull);
    final c = ChannelConversation(RadioId.meshcore('ab' * 32), 2);
    final d = DuressSettings.decode(
      DuressSettings(
        action: DuressAction.message,
        conversation: c,
        text: 'call the ranger',
      ).encode(),
    );
    expect(
      (d.action, d.conversation, d.text),
      (DuressAction.message, c, 'call the ranger'),
    );
  });

  test('changing my own PIN keeps the duress PIN, and the two must '
      'differ', () async {
    final pins = await (await AppPins.create(
      '2468',
      iterations: 10,
    )).withDuress('1357');
    final changed = (await pins.withReal('9999'))!;
    expect(await changed.check('9999'), PinMatch.real);
    expect(await changed.check('1357'), PinMatch.duress);
    expect(await changed.check('2468'), PinMatch.none);
    expect(await pins.withReal('1357'), isNull);
  });

  test('a full strength PIN is stretched off the main isolate and still '
      'checks', () async {
    expect(
      AppPins.defaultIterations,
      greaterThanOrEqualTo(AppPins.isolateFrom),
    );
    final pins = await AppPins.create('2468');
    expect(await pins.check('2468'), PinMatch.real);
    expect(await pins.check('2469'), PinMatch.none);
  });

  group('throttle', () {
    late MeshStore store;
    late AppPins pins;
    late DateTime now;
    Future<(PinMatch, Duration)> attempt(String pin) =>
        PinThrottle.attempt(store, pins, pin, now: () => now);

    setUp(() async {
      store = MeshStore.memory();
      pins = await (await AppPins.create(
        '2468',
        iterations: 10,
      )).withDuress('1357');
      now = DateTime(2026, 3, 1, 8);
    });
    tearDown(() => store.close());

    test('wrong PINs are slowed down, and the count survives a '
        'restart', () async {
      for (var i = 0; i < PinThrottle.free - 1; i++) {
        expect(await attempt('0000'), (PinMatch.none, Duration.zero));
      }
      expect(await attempt('0000'), (
        PinMatch.none,
        const Duration(seconds: 30),
      ));
      // Even the right PIN has to wait, and it isn't checked meanwhile.
      now = now.add(const Duration(seconds: 10));
      expect(await attempt('2468'), (
        PinMatch.none,
        const Duration(seconds: 20),
      ));
      // Saved: a fresh load still knows.
      expect((await PinThrottle.load(store)).fails, PinThrottle.free);
      now = now.add(const Duration(seconds: 21));
      expect(await attempt('0000'), (
        PinMatch.none,
        const Duration(minutes: 1),
      ));
      now = now.add(const Duration(minutes: 2));
      expect(await attempt('2468'), (PinMatch.real, Duration.zero));
    });

    test("neither PIN clears the count, so the duress PIN can't buy more "
        'guesses at the real one', () async {
      for (var i = 0; i < PinThrottle.free - 1; i++) {
        await attempt('0000');
      }
      expect(await attempt('1357'), (PinMatch.duress, Duration.zero));
      expect((await PinThrottle.load(store)).fails, PinThrottle.free - 1);
      expect(await attempt('0000'), (
        PinMatch.none,
        const Duration(seconds: 30),
      ));
      now = now.add(const Duration(seconds: 31));
      expect(await attempt('2468'), (PinMatch.real, Duration.zero));
      // Exactly the same after the real PIN.
      expect((await PinThrottle.load(store)).fails, PinThrottle.free);
      expect(await attempt('0000'), (
        PinMatch.none,
        const Duration(minutes: 1),
      ));
    });

    test('the count is kept for a day without a wrong PIN, not just for '
        'the longest wait', () async {
      for (var i = 0; i < PinThrottle.free - 1; i++) {
        await attempt('0000');
      }
      // Sixteen minutes on (or the clock moved that far): still counted.
      now = now.add(const Duration(minutes: 16));
      expect(await attempt('0000'), (
        PinMatch.none,
        const Duration(seconds: 30),
      ));
      now = now.add(const Duration(hours: 23));
      expect((await PinThrottle.load(store)).at(now).fails, PinThrottle.free);
      now = now.add(const Duration(hours: 2));
      for (var i = 0; i < PinThrottle.free - 1; i++) {
        expect(await attempt('0000'), (PinMatch.none, Duration.zero));
      }
    });

    test('guessing as fast as the waits allow gets about a hundred tries a '
        'day', () async {
      final end = now.add(const Duration(hours: 24));
      var tries = 0;
      while (now.isBefore(end)) {
        final (_, wait) = await attempt('0000');
        tries++;
        now = now.add(wait + const Duration(seconds: 1));
      }
      expect(tries, lessThan(110));
      // The count never started over on the way.
      expect((await PinThrottle.load(store)).fails, tries);
    });

    test('a count saved without the time of the last wrong PIN still '
        'ends', () {
      final until = DateTime(2026, 3, 1, 8);
      final old = PinThrottle(fails: 7, until: until);
      expect(old.at(until.add(const Duration(hours: 1))).fails, 7);
      expect(old.at(until.add(const Duration(hours: 25))).fails, 0);
      expect(const PinThrottle(fails: 3).at(until).fails, 0);
    });

    test('moving the clock back cannot lock the right PIN out for longer '
        'than the wait itself', () async {
      for (var i = 0; i < PinThrottle.free; i++) {
        await attempt('0000');
      }
      // The clock was a day ahead and is corrected: "until" is now far in
      // the future.
      now = now.subtract(const Duration(days: 1));
      final t = await PinThrottle.load(store);
      expect(t.until!.difference(now), greaterThan(const Duration(hours: 23)));
      expect(await attempt('2468'), (
        PinMatch.none,
        const Duration(seconds: 30),
      ));
      // Trying during a wait doesn't extend it.
      expect((await PinThrottle.load(store)).until, t.until);
    });

    test('the wait never passes 15 minutes', () {
      expect(PinThrottle.delayAfter(4), Duration.zero);
      expect(PinThrottle.delayAfter(5), const Duration(seconds: 30));
      expect(PinThrottle.delayAfter(7), const Duration(minutes: 2));
      expect(PinThrottle.delayAfter(40), PinThrottle.longest);
      final t = PinThrottle(fails: 40, until: DateTime(2030));
      expect(t.left(DateTime(2026)), PinThrottle.longest);
    });
  });

  test('a quiet duress PIN is saved as one, and setting a duress PIN again '
      'makes it loud', () async {
    final pins = await AppPins.create('2468', iterations: 10);
    final quiet = await pins.withDuress('1357', quiet: true);
    expect(quiet.quiet, isTrue);
    final back = AppPins.decode(quiet.encode())!;
    expect(back.quiet, isTrue);
    expect(await back.check('1357'), PinMatch.duress);
    expect((await back.withReal('9999'))!.quiet, isTrue);
    expect((await back.withDuress('1357')).quiet, isFalse);
    expect((await back.withDuress(null)).quiet, isFalse);
    expect(AppPins.decode(pins.encode())!.quiet, isFalse);
  });

  test('PINs set aside can be put back, and clearing removes them', () async {
    final store = MeshStore.memory();
    addTearDown(store.close);
    final pins = await (await AppPins.create(
      '2468',
      iterations: 10,
    )).withDuress('1357');
    await pins.save(store);
    await pins.setAside(store);
    expect(await AppPins.load(store), isNull);
    final aside = (await AppPins.loadAside(store))!;
    expect(await aside.check('2468'), PinMatch.real);
    await aside.restore(store);
    expect(await (await AppPins.load(store))!.check('1357'), PinMatch.duress);
    expect(await AppPins.loadAside(store), isNull);
    await pins.setAside(store);
    await AppPins.clear(store);
    expect(await AppPins.loadAside(store), isNull);
  });
}
