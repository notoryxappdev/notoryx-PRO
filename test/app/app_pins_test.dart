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
}
