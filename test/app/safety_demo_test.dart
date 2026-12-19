import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/app/app_controller.dart';
import 'package:notoryx_pro/app/app_lock.dart';
import 'package:notoryx_pro/app/radio_connection.dart';
import 'package:notoryx_pro/app/radio_target.dart';
import 'package:notoryx_pro/demo/demo_radio.dart';
import 'package:notoryx_pro/mesh/check_in.dart';
import 'package:notoryx_pro/mesh/mecp.dart';
import 'package:notoryx_pro/mesh/mesh.dart';
import 'package:notoryx_pro/store/mesh_store.dart';

/// The safety features against the demo radios: the whole path from a tap
/// to a stored message and back, on each mesh. No real radio is involved.
void main() {
  const wait = Duration(seconds: 9);
  final meshes = <String, (TcpTarget, String)>{
    'MeshCore': (demoTarget, 'Trailhead'),
    'Meshtastic': (demoMeshtasticTarget, 'Summit Hut'),
  };

  for (final MapEntry(key: mesh, value: (target, contact)) in meshes.entries) {
    late MeshStore store;
    late AppController app;
    late DirectConversation dm;

    Future<AppController> open() async {
      final a = AppController(
        store: store,
        links: DemoLinks(chatter: const Duration(hours: 1), random: Random(4)),
      );
      final c = await a.connect(target);
      final nodes = await store.nodes(c.radio!.id);
      dm = DirectConversation(
        c.radio!.id,
        nodes.firstWhere((n) => n.name == contact).key,
      );
      return a;
    }

    setUp(() async {
      store = MeshStore.memory();
      app = await open();
    });
    tearDown(() async {
      await app.beacon.value?.stop();
      await app.shutdown();
      await store.close();
    });

    test(
      '$mesh demo: a status tap reaches the contact as a check-in',
      () async {
        await app.safety.start();
        await app.safety.addMember(dm);
        final done = await app.safety.checkIn(CheckInStatus.headingBack);
        expect(done.reached, 1);
        final out = (await store.messages(
          dm,
        )).where((m) => m.message.outgoing).toList();
        final c = CheckIn.tryParse(out.single.message.text)!;
        expect(c.status, CheckInStatus.headingBack);
        expect(
          out.single.message.text.length,
          lessThanOrEqualTo(app.connections.single.maxTextBytesFor(dm)),
        );
        // The demo contact confirms delivery a few seconds later.
        await Future<void>.delayed(wait);
        expect(
          (await store.message(out.single.id))!.message.delivery,
          isA<Delivered>(),
        );
      },
      timeout: const Timeout(Duration(seconds: 30)),
    );

    test('$mesh demo: the sweep shows the contact answering', () async {
      await app.safety.start();
      await app.safety.addMember(dm);
      final asked = await app.safety.askAll();
      expect(asked.reached, 1);
      expect(app.safety.answers, {dm: null});
      // The demo contact replies to direct messages a few seconds later.
      await Future<void>.delayed(wait);
      expect(app.safety.answers[dm], isNotNull);
      expect(app.safety.overdue, isEmpty);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('$mesh demo: the beacon stops when the contact replies, and says '
        'who', () async {
      await app.startBeacon(dm, every: const Duration(minutes: 5));
      final b = app.beacon.value!;
      expect((b.active, b.sent), (true, 1));
      expect(app.shownBeacon, same(b));
      final first = (await store.messages(dm)).last.message;
      expect(MecpMessage.tryParse(first.text)!.codes, contains('B01'));
      await Future<void>.delayed(wait);
      expect((b.active, b.acknowledgedBy), (false, contact));
      expect(app.beacon.value, same(b), reason: 'stays up until dismissed');
      await b.stop();
      expect(app.beacon.value, isNull);
      expect(await store.preference(AppController.beaconPref), '');
    }, timeout: const Timeout(Duration(seconds: 30)));

    test(
      '$mesh demo: a channel beacon survives a restart and a lost radio',
      () async {
        final ch = ChannelConversation(dm.radioId, 0);
        await app.startBeacon(ch, every: const Duration(minutes: 5), note: 'x');
        expect(app.beacon.value!.sent, 1);
        // The app closes without the beacon being stopped.
        await app.shutdown();
        expect(await store.preference(AppController.beaconPref), isNotEmpty);

        // It opens again with no radio connected yet.
        app = AppController(
          store: store,
          links: DemoLinks(
            chatter: const Duration(hours: 1),
            random: Random(5),
          ),
        );
        await store.setPreference(
          AppController.beaconPref,
          (await store.preference(AppController.beaconPref))!.replaceFirst(
            RegExp('"last":"[^"]*"'),
            '"last":"2020-01-01T00:00:00.000Z"',
          ),
        );
        await app.restoreBeacon();
        final b = app.beacon.value!;
        expect((b.active, b.conversation, b.note), (true, ch, 'x'));
        expect((b.sent, b.lastFailed), (1, true), reason: 'no radio yet');
        // The radio comes back: the overdue beacon goes out by itself.
        await app.connect(target);
        await Future<void>.delayed(const Duration(seconds: 2));
        expect((b.sent, b.lastFailed), (2, false));
        final out = (await store.messages(
          ch,
        )).where((m) => m.message.outgoing).toList();
        expect(out, hasLength(2));
      },
      timeout: const Timeout(Duration(seconds: 30)),
    );

    test('$mesh demo: the duress PIN starts a beacon nothing shows', () async {
      final ch = ChannelConversation(dm.radioId, 0);
      final before = (await store.messages(ch)).length;
      await DuressSettings(conversation: ch).save(store);
      await app.triggerDuress();
      final b = app.beacon.value!;
      expect((b.active, b.hidden, b.sent), (true, true, 1));
      expect(app.shownBeacon, isNull);
      // Nothing it sent is left in the conversation.
      final after = await store.messages(ch);
      expect(after.where((m) => m.message.outgoing), isEmpty);
      expect(after, hasLength(before));
      // The owner's own PIN brings it into view so it can be stopped.
      app.revealBeacon();
      expect(app.shownBeacon, same(b));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('$mesh demo: the duress PIN can send one message instead', () async {
      await DuressSettings(
        action: DuressAction.message,
        conversation: dm,
      ).save(store);
      // With no radio it waits; when the radio is back it goes out.
      await app.disconnectAll();
      await app.triggerDuress();
      expect(app.beacon.value, isNull);
      await app.connect(target);
      await Future<void>.delayed(const Duration(seconds: 2));
      final out = (await store.messages(dm)).where((m) => m.message.outgoing);
      expect(out, isEmpty, reason: 'sent, but not kept on this phone');
      // The demo contact answered it, so it did go out.
      await Future<void>.delayed(wait);
      expect(
        (await store.messages(dm)).where((m) => !m.message.outgoing),
        isNotEmpty,
      );
    }, timeout: const Timeout(Duration(seconds: 40)));

    test('$mesh demo: nothing a hidden beacon sends is ever stored, not even '
        'while it transmits', () async {
      final ch = ChannelConversation(dm.radioId, 0);
      // Everything the home list and an open conversation would show.
      final seen = <String>[];
      final subs = [
        store.watchRecentMessages().listen(
          (l) => seen.addAll(
            l.where((m) => m.message.outgoing).map((m) => m.message.text),
          ),
        ),
        store
            .watchMessages(ch)
            .listen(
              (l) => seen.addAll(
                l.where((m) => m.message.outgoing).map((m) => m.message.text),
              ),
            ),
        store.watchConversations().listen(
          (l) => seen.addAll(
            l
                .where((c) => c.conversation == ch)
                .map((c) => c.last.message.text)
                .where((t) => t.contains('B01')),
          ),
        ),
      ];
      await DuressSettings(conversation: ch).save(store);
      await app.triggerDuress();
      expect(app.beacon.value!.sent, 1);
      await Future<void>.delayed(const Duration(seconds: 1));
      for (final s in subs) {
        await s.cancel();
      }
      expect(seen, isEmpty);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('$mesh demo: a message the radio refuses is reported as failed, and '
        'an unsaved one leaves nothing behind', () async {
      final c = app.connections.single;
      final ch = ChannelConversation(dm.radioId, 0);
      final tooLong = 'x' * 600;
      await expectLater(
        c.sendTextChecked(ch, tooLong),
        throwsA(isA<SendFailed>()),
      );
      final kept = (await store.messages(
        ch,
      )).where((m) => m.message.outgoing).single;
      expect(kept.message.delivery, isA<Failed>());
      await expectLater(c.sendUnsaved(ch, tooLong), throwsA(anything));
      expect(
        (await store.messages(ch)).where((m) => m.message.outgoing),
        hasLength(1),
      );
    });

    test('$mesh demo: a duress message that could not go out is saved, '
        'survives a restart and is sent when the radio is back', () async {
      await DuressSettings(
        action: DuressAction.message,
        conversation: dm,
      ).save(store);
      await app.disconnectAll();
      await app.triggerDuress();
      final saved = (await store.preference(AppController.duressPendingPref))!;
      expect(saved, contains(dm.key));
      // A second duress unlock doesn't replace what is waiting.
      await app.triggerDuress();
      expect(await store.preference(AppController.duressPendingPref), saved);
      // The app is killed and opened again.
      await app.shutdown();
      app = await open();
      await app.restoreBeacon();
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(await store.preference(AppController.duressPendingPref), '');
      expect(
        (await store.messages(dm)).where((m) => m.message.outgoing),
        isEmpty,
      );
      // The demo contact answered it, so it did go out, once.
      await Future<void>.delayed(wait);
      expect(
        (await store.messages(dm)).where((m) => !m.message.outgoing),
        hasLength(1),
      );
    }, timeout: const Timeout(Duration(seconds: 40)));

    test(
      '$mesh demo: a duress message the radio refuses stays saved',
      () async {
        await DuressSettings(
          action: DuressAction.message,
          conversation: dm,
          text: 'x' * 600,
        ).save(store);
        await app.triggerDuress();
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(
          await store.preference(AppController.duressPendingPref),
          contains(dm.key),
        );
      },
    );

    test('$mesh demo: a restart never brings a hidden beacon into view, '
        'whatever happened to the lock or the PINs', () async {
      final ch = ChannelConversation(dm.radioId, 0);
      await const LockSettings(on: true).save(store);
      final pins = await (await AppPins.create(
        '2468',
        iterations: 10,
      )).withDuress('1357');
      await pins.save(store);
      await DuressSettings(conversation: ch).save(store);
      await app.triggerDuress();
      expect(app.decoy, isTrue);

      Future<void> restart() async {
        await app.shutdown();
        app = await open();
        await app.restoreBeacon();
      }

      await restart();
      expect(app.beacon.value!.hidden, isTrue);
      // The lock was turned off (that only takes the phone's own unlock).
      await const LockSettings().save(store);
      await restart();
      expect(app.shownBeacon, isNull);
      // The PINs were "removed" with the duress PIN.
      await pins.setAside(store);
      await restart();
      expect(app.shownBeacon, isNull);
      // Even with no PIN left at all.
      await AppPins.clear(store);
      await restart();
      expect(app.beacon.value!.hidden, isTrue);
      expect(app.shownBeacon, isNull);
      // Only this, which the real PIN alone leads to, shows it.
      app.revealBeacon();
      expect(app.shownBeacon, isNotNull);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('$mesh demo: a quiet duress PIN opens a decoy session and sends '
        'nothing', () async {
      final ch = ChannelConversation(dm.radioId, 0);
      await DuressSettings(conversation: ch).save(store);
      final pins = await AppPins.create('2468', iterations: 10);
      await (await pins.withDuress('1357', quiet: true)).save(store);
      await app.triggerDuress();
      expect(app.decoy, isTrue);
      expect(app.beacon.value, isNull);
      // The same PIN set on the duress screen raises the alarm again.
      await (await pins.withDuress('1357')).save(store);
      await app.triggerDuress();
      expect(app.beacon.value!.hidden, isTrue);
      await app.beacon.value!.stop();
    });

    test('$mesh demo: with no target the duress PIN does nothing', () async {
      await app.triggerDuress();
      expect(app.beacon.value, isNull);
    });
  }
}
