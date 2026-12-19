import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/app/distress_beacon.dart';
import 'package:notoryx_pro/mesh/check_in.dart';
import 'package:notoryx_pro/mesh/model.dart';
import 'package:notoryx_pro/store/mesh_store.dart';

/// What does and does not stop a beacon as "acknowledged", on both meshes.
void main() {
  final meshtastic = RadioId.meshtastic(0xa1b2c3d4);
  final meshcore = RadioId.meshcore('ab' * 32);
  final channels = <String, Conversation>{
    'Meshtastic': ChannelConversation(meshtastic, 0),
    'MeshCore': ChannelConversation(meshcore, 1),
  };
  final directs = <String, DirectConversation>{
    'Meshtastic': DirectConversation(
      meshtastic,
      NodeKey.meshtastic(0x11223344),
    ),
    'MeshCore': DirectConversation(meshcore, NodeKey.meshcore('cd' * 32)),
  };

  late List<String> sent;
  late StreamController<StoredMessage> rx;
  late DateTime clock;
  late bool fail;

  /// When the radio last connected; null when nothing says.
  DateTime? connected;

  setUp(() {
    connected = null;
    sent = [];
    rx = StreamController.broadcast();
    clock = DateTime(2026, 1, 1, 12);
    fail = false;
  });

  DistressBeacon beacon(Conversation c) => DistressBeacon(
    conversation: c,
    send: (t) async {
      if (fail) throw StateError('radio said no');
      sent.add(t);
    },
    position: () async => null,
    incoming: rx.stream,
    maxBytes: 160,
    myNames: () => ['Ridge Walker', 'a1b2'],
    connectedAt: () => connected,
    now: () => clock,
  );

  Future<void> hear(
    WidgetTester t,
    Conversation c,
    String text, {
    String name = 'Base Camp',
    DateTime? sentAt,
    DateTime? receivedAt,
  }) async {
    rx.add(
      StoredMessage(
        1,
        Message(
          conversation: c,
          text: text,
          outgoing: false,
          sentAt: sentAt ?? clock,
          receivedAt: receivedAt ?? clock,
          delivery: const Received(),
          senderName: name,
        ),
      ),
    );
    await t.pump();
  }

  final at = DateTime.utc(2026, 1, 1, 12);

  for (final MapEntry(key: mesh, value: ch) in channels.entries) {
    final dm = directs[mesh]!;

    testWidgets('$mesh direct: status buttons, check-ins, "Are you OK?", SOS '
        'texts and automatic replies do not stop the beacon', (t) async {
      final b = beacon(dm);
      await b.start();
      for (final text in [
        CheckIn.encode(CheckInStatus.ok.label, at, maxBytes: 160),
        CheckIn.encode(CheckInStatus.atCamp.label, at, maxBytes: 160),
        CheckIn.request(at),
        '[NOTORYX Check-in] At Camp | 2026-01-01 12:00 UTC | Battery 80%',
        sosText(at, maxBytes: 160),
        '[auto] Away from the radio until Monday',
        // Someone else's own beacon, and MECP chatter that isn't an answer.
        'MECP/0/B01 P05 45.1000,-122.2000',
        'MECP/2/L05',
      ]) {
        await hear(t, dm, text);
        expect(b.acknowledged, isFalse, reason: text);
        expect(b.active, isTrue, reason: text);
      }
      // It is still repeating.
      await t.pump(const Duration(minutes: 5));
      expect(sent, hasLength(2));
      await b.stop();
    });

    testWidgets('$mesh direct: a reply a person wrote stops it', (t) async {
      final b = beacon(dm);
      await b.start();
      await hear(t, dm, 'On my way, stay where you are');
      expect(b.acknowledgedBy, 'Base Camp');
      expect(b.active, isFalse);
      await b.stop();
    });

    testWidgets('$mesh direct: an MECP acknowledgement stops it', (t) async {
      final b = beacon(dm);
      await b.start();
      await hear(t, dm, 'MECP/1/R02 20 minutes out');
      expect(b.acknowledgedBy, 'Base Camp');
      await b.stop();
    });

    testWidgets('$mesh: nothing counts before a beacon has gone out', (
      t,
    ) async {
      fail = true;
      final b = beacon(dm);
      await b.start();
      expect((b.sent, b.failed), (0, 1));
      await hear(t, dm, 'Are you around?');
      expect(b.acknowledged, isFalse);
      await b.stop();
    });

    testWidgets('$mesh channel: an acknowledgement stops it when ours is the '
        'only beacon on the channel', (t) async {
      final b = beacon(ch);
      await b.start();
      await hear(t, ch, 'what is going on?');
      expect(b.acknowledged, isFalse, reason: 'chatter proves nothing');
      await hear(t, ch, 'MECP/1/B02');
      expect(b.acknowledgedBy, 'Base Camp');
      await b.stop();
    });

    testWidgets('$mesh channel: with someone else\'s beacon on the channel, an '
        'acknowledgement must name us', (t) async {
      final b = beacon(ch);
      await b.start();
      await hear(t, ch, 'MECP/0/B01 P05 45.1000,-122.2000', name: 'Lost One');
      expect(b.acknowledged, isFalse);
      // This could be for either beacon: ours keeps going.
      await hear(t, ch, 'MECP/1/B02');
      await hear(t, ch, 'MECP/1/R02 coming for Lost One');
      expect(b.acknowledged, isFalse);
      expect(b.active, isTrue);
      // Naming this radio settles it.
      await hear(t, ch, 'MECP/1/R01 ridge walker we hear you');
      expect(b.acknowledgedBy, 'Base Camp');
      await b.stop();
    });

    testWidgets('$mesh channel: the other beacon stops mattering once it is '
        'cancelled or two hours old', (t) async {
      var b = beacon(ch);
      await b.start();
      await hear(t, ch, 'MECP/0/B01', name: 'Lost One');
      await hear(t, ch, 'MECP/2/B03', name: 'Lost One');
      await hear(t, ch, 'MECP/1/B02');
      expect(b.acknowledged, isTrue);
      await b.stop();

      b = beacon(ch);
      await b.start();
      await hear(t, ch, 'MECP/0/B01', name: 'Lost One');
      clock = clock.add(const Duration(hours: 1, minutes: 59));
      await hear(t, ch, 'MECP/1/B02');
      expect(b.acknowledged, isFalse);
      clock = clock.add(const Duration(minutes: 2));
      await hear(t, ch, 'MECP/1/B02');
      expect(b.acknowledged, isTrue);
      await b.stop();
    });

    testWidgets('$mesh: old messages handed over after a reconnect do not '
        'stop it', (t) async {
      // No radio at first: nothing goes out for ten minutes.
      fail = true;
      final b = beacon(dm);
      await b.start();
      final written = clock;
      clock = clock.add(const Duration(minutes: 10));
      fail = false;
      connected = clock;
      await b.retryNow();
      expect(b.sent, 1);
      // The radio now hands over what it was holding. It arrives after
      // the first beacon but was written long before it.
      clock = clock.add(const Duration(seconds: 3));
      await hear(t, dm, 'see you at 6', sentAt: written);
      await hear(t, dm, 'MECP/1/R01', sentAt: written);
      expect(b.acknowledged, isFalse);
      // So does one stored before the beacon and replayed.
      await hear(t, dm, 'running late', sentAt: clock, receivedAt: written);
      expect(b.acknowledged, isFalse);
      // A sender whose clock is a little behind still counts.
      await hear(
        t,
        dm,
        'coming now',
        sentAt: clock.subtract(const Duration(minutes: 4)),
      );
      expect(b.acknowledged, isTrue);
      await b.stop();
    });

    testWidgets('$mesh: after a restart, old messages still do not stop it, '
        'and another beacon on the channel is still remembered', (t) async {
      final a = beacon(ch);
      await a.start();
      final started = clock;
      await hear(t, ch, 'MECP/0/B01', name: 'Lost One');
      final saved = a.encode();
      a.pause();
      clock = clock.add(const Duration(minutes: 20));
      final b = DistressBeacon.restore(
        saved,
        send: (x) async => sent.add(x),
        position: () async => null,
        incoming: rx.stream,
        connectedAt: () => connected,
        now: () => clock,
      )!;
      // The radio connects as the app opens.
      connected = clock;
      await b.resume();
      await hear(
        t,
        ch,
        'MECP/1/B02',
        sentAt: started.subtract(const Duration(hours: 1)),
      );
      expect(b.acknowledged, isFalse, reason: 'written before the beacon');
      await hear(t, ch, 'MECP/1/B02');
      expect(b.acknowledged, isFalse, reason: 'could be for the other one');
      await hear(t, ch, 'MECP/2/B03', name: 'Lost One');
      await hear(t, ch, 'MECP/1/B02');
      expect(b.acknowledged, isTrue);
      await b.stop();
    });

    testWidgets('$mesh: an answer from a radio whose clock is far behind '
        'still stops it, once the radio has been connected a while', (t) async {
      connected = clock.subtract(const Duration(hours: 1));
      final b = beacon(dm);
      await b.start();
      clock = clock.add(const Duration(seconds: 40));
      // The responder's clock (MeshCore), or our own node's (Meshtastic),
      // is three hours slow.
      await hear(
        t,
        dm,
        'MECP/1/R01',
        sentAt: clock.subtract(const Duration(hours: 3)),
      );
      expect(b.acknowledged, isTrue);
      await b.stop();
    });

    testWidgets('$mesh: right after a reconnect a slow clock is taken for '
        'an old message; two minutes later it counts', (t) async {
      connected = clock.subtract(const Duration(seconds: 20));
      final b = beacon(dm);
      await b.start();
      clock = clock.add(const Duration(seconds: 30));
      await hear(
        t,
        dm,
        'on my way',
        sentAt: clock.subtract(const Duration(minutes: 10)),
      );
      expect(b.acknowledged, isFalse);
      clock = clock.add(DistressBeacon.backlogWindow);
      await hear(
        t,
        dm,
        'on my way',
        sentAt: clock.subtract(const Duration(minutes: 10)),
      );
      expect(b.acknowledged, isTrue);
      await b.stop();
    });

    testWidgets('$mesh: with nothing known about the connection, a clock up '
        'to an hour slow still counts', (t) async {
      final b = beacon(dm);
      await b.start();
      clock = clock.add(const Duration(seconds: 30));
      await hear(
        t,
        dm,
        'MECP/1/R01',
        sentAt: clock.subtract(const Duration(hours: 2)),
      );
      expect(b.acknowledged, isFalse);
      await hear(
        t,
        dm,
        'MECP/1/R01',
        sentAt: clock.subtract(const Duration(minutes: 30)),
      );
      expect(b.acknowledged, isTrue);
      await b.stop();
    });

    testWidgets('$mesh: an answer that comes in while the first beacon is '
        'still being sent counts once it has gone out', (t) async {
      final gate = Completer<void>();
      final b = DistressBeacon(
        conversation: dm,
        send: (_) => gate.future,
        position: () async => null,
        incoming: rx.stream,
        maxBytes: 160,
        now: () => clock,
      );
      unawaited(b.start());
      await t.pump();
      clock = clock.add(const Duration(seconds: 1));
      await hear(t, dm, 'MECP/1/R01');
      expect(b.acknowledged, isFalse, reason: 'not known to be sent yet');
      clock = clock.add(const Duration(seconds: 1));
      gate.complete();
      await t.pump();
      await t.pump();
      expect(b.acknowledged, isTrue);
      await b.stop();
    });

    testWidgets('$mesh: an answer during a first send that fails does not '
        'count', (t) async {
      final gate = Completer<void>();
      final b = DistressBeacon(
        conversation: dm,
        send: (_) => gate.future,
        position: () async => null,
        incoming: rx.stream,
        maxBytes: 160,
        now: () => clock,
      );
      unawaited(b.start());
      await t.pump();
      await hear(t, dm, 'MECP/1/R01');
      gate.completeError(StateError('radio said no'));
      await t.pump();
      await t.pump();
      expect((b.sent, b.acknowledged), (0, false));
      await b.stop();
    });

    testWidgets('$mesh: the phone clock being set back does not make every '
        'answer look older than the beacon', (t) async {
      connected = clock.subtract(const Duration(hours: 1));
      final b = beacon(dm);
      await b.start();
      clock = clock.subtract(const Duration(hours: 1));
      await hear(t, dm, 'MECP/1/R01');
      expect(b.acknowledged, isTrue);
      await b.stop();
    });

    testWidgets('$mesh: a send the radio refuses is a failure, not a sent '
        'beacon, so the gap does not grow', (t) async {
      fail = true;
      final b = beacon(ch);
      await b.start();
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(minutes: 5));
      }
      expect((b.sent, b.failed, b.lastFailed), (0, 6, true));
      expect(b.gap, const Duration(minutes: 5));
      fail = false;
      await b.retryNow();
      expect((b.sent, b.lastFailed), (1, false));
      await b.stop();
    });

    testWidgets('$mesh: a saved time in the future cannot delay the next '
        'beacon by more than one gap', (t) async {
      final a = beacon(ch);
      await a.start();
      final saved = a.encode();
      a.pause();
      // The phone's clock was a week ahead when that was saved.
      clock = clock.subtract(const Duration(days: 7));
      final b = DistressBeacon.restore(
        saved,
        send: (x) async => sent.add(x),
        position: () async => null,
        incoming: rx.stream,
        now: () => clock,
      )!;
      await b.resume();
      expect(sent, hasLength(1));
      await t.pump(const Duration(minutes: 5));
      expect(sent, hasLength(2));
      await b.stop();
    });
  }
}
