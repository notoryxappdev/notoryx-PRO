import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/app/distress_beacon.dart';
import 'package:notoryx_pro/mesh/mecp.dart';
import 'package:notoryx_pro/mesh/model.dart';
import 'package:notoryx_pro/store/mesh_store.dart';

final meshtastic = RadioId.meshtastic(0xa1b2c3d4);
final meshcore = RadioId.meshcore('ab' * 32);

StoredMessage incoming(
  Conversation c,
  String text, {
  String? name,
  NodeKey? from,
}) => StoredMessage(
  1,
  Message(
    conversation: c,
    text: text,
    outgoing: false,
    // After every test's first beacon, so it can be an answer to it.
    sentAt: DateTime(2027),
    receivedAt: DateTime(2027),
    delivery: const Received(),
    senderName: name,
    from: from,
  ),
);

void main() {
  late List<String> sent;
  late StreamController<StoredMessage> rx;
  late List<String?> saved;
  late DateTime clock;

  setUp(() {
    sent = [];
    saved = [];
    rx = StreamController.broadcast();
    clock = DateTime(2026, 1, 1, 12);
  });

  DistressBeacon beacon(
    Conversation c, {
    Duration every = const Duration(minutes: 5),
    bool drill = false,
    String note = '',
    int maxBytes = 160,
    bool hidden = false,
  }) => DistressBeacon(
    conversation: c,
    send: (t) async => sent.add(t),
    position: () async => (45.12346, -122.5),
    incoming: rx.stream,
    every: every,
    drill: drill,
    note: note,
    maxBytes: maxBytes,
    hidden: hidden,
    save: (s) async => saved.add(s),
    now: () => clock,
  );

  DistressBeacon? restore(String? from) => DistressBeacon.restore(
    from,
    send: (t) async => sent.add(t),
    position: () async => (45.12346, -122.5),
    incoming: rx.stream,
    save: (s) async => saved.add(s),
    now: () => clock,
  );

  // The same behaviour is required on both meshes, on a channel and in a
  // direct chat.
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

  for (final MapEntry(key: mesh, value: ch) in channels.entries) {
    final dm = directs[mesh]!;

    testWidgets('$mesh: sends now and keeps going past four hours', (t) async {
      final b = beacon(ch);
      await b.start();
      expect(sent, hasLength(1));
      final m = MecpMessage.tryParse(sent.single)!;
      expect(m.severity, MecpSeverity.mayday);
      expect(m.codes, ['B01', 'P05']);
      expect(m.position, (45.1235, -122.5));
      await t.pump(const Duration(minutes: 5));
      expect(sent, hasLength(2));
      await t.pump(const Duration(hours: 12));
      expect(b.active, isTrue, reason: 'no cap: only an ack or a person');
      final soFar = sent.length;
      await t.pump(const Duration(hours: 1));
      expect(sent, hasLength(soFar + 1));
      await b.stop();
      await t.pump(const Duration(hours: 3));
      expect(sent, hasLength(soFar + 1));
      expect(saved.last, isNull, reason: 'a stopped beacon is forgotten');
    });

    testWidgets('$mesh: the gap grows, from 5 minutes up to an hour', (
      t,
    ) async {
      final b = beacon(ch);
      expect(
        [
          for (final n in [0, 1, 3, 4, 6, 7, 9, 10, 12, 13, 40]) b.gapAfter(n),
        ],
        const [
          Duration(minutes: 5),
          Duration(minutes: 5),
          Duration(minutes: 5),
          Duration(minutes: 10),
          Duration(minutes: 10),
          Duration(minutes: 20),
          Duration(minutes: 20),
          Duration(minutes: 40),
          Duration(minutes: 40),
          Duration(hours: 1),
          Duration(hours: 1),
        ],
      );
      await b.start();
      // Beacons at 0, 5, 10 and 15 minutes, then the gap doubles.
      await t.pump(const Duration(minutes: 15));
      expect(sent, hasLength(4));
      await t.pump(const Duration(minutes: 9));
      expect(sent, hasLength(4));
      await t.pump(const Duration(minutes: 1));
      expect(sent, hasLength(5));
      await b.stop();
    });

    testWidgets('$mesh: the gap cannot be set under five minutes', (t) async {
      expect(
        beacon(ch, every: const Duration(seconds: 5)).every,
        DistressBeacon.minEvery,
      );
    });

    testWidgets('$mesh channel: an MECP acknowledgement stops it and names '
        'who', (t) async {
      final b = beacon(ch);
      await b.start();
      // Chatter and an unrelated MECP message prove nothing.
      rx.add(incoming(ch, 'anyone seen my gloves?', name: 'Walker'));
      rx.add(incoming(ch, 'MECP/2/T01', name: 'Walker'));
      // Nor does an acknowledgement somewhere else.
      rx.add(incoming(dm, 'MECP/3/B02', name: 'Elsewhere'));
      await t.pump();
      expect((b.active, b.acknowledged), (true, false));
      rx.add(incoming(ch, 'MECP/3/B02', name: 'Base Camp'));
      await t.pump();
      expect((b.active, b.acknowledged, b.done), (false, true, false));
      expect(b.acknowledgedBy, 'Base Camp');
      await t.pump(const Duration(hours: 2));
      expect(sent, hasLength(1), reason: 'no more beacons once acknowledged');
      // Still saved, so the banner comes back after a restart.
      expect(saved.last, contains('Base Camp'));
      await b.stop();
      expect(saved.last, isNull);
    });

    testWidgets('$mesh channel: "help coming" also acknowledges', (t) async {
      final b = beacon(ch);
      await b.start();
      rx.add(incoming(ch, 'MECP/1/R02 20min', name: 'Ranger'));
      await t.pump();
      expect(b.acknowledgedBy, 'Ranger');
      await b.stop();
    });

    testWidgets('$mesh direct: any reply acknowledges, looked up by name', (
      t,
    ) async {
      final b = DistressBeacon(
        conversation: dm,
        send: (x) async => sent.add(x),
        position: () async => null,
        incoming: rx.stream,
        maxBytes: 160,
        nameOf: (m) async => 'Trailhead',
      );
      await b.start();
      rx.add(incoming(dm, 'on my way', from: dm.node));
      await t.pump();
      expect((b.active, b.acknowledgedBy), (false, 'Trailhead'));
      await b.stop();
    });

    testWidgets('$mesh direct: their own beacon is not an acknowledgement', (
      t,
    ) async {
      final b = beacon(dm);
      await b.start();
      rx.add(incoming(dm, 'MECP/0/B01 P05 1.0,2.0', from: dm.node));
      await t.pump();
      expect(b.active, isTrue);
      await b.stop();
    });

    testWidgets('$mesh: survives a restart and waits out the gap', (t) async {
      final a = beacon(ch, note: 'broken ankle', drill: true);
      await a.start();
      await t.pump(const Duration(minutes: 5));
      expect(sent, hasLength(2));
      final state = saved.last;
      a.pause(); // the app closes
      await t.pump(const Duration(hours: 1));
      expect(sent, hasLength(2));

      // Reopened two minutes after the last beacon: three minutes to go.
      clock = clock.add(const Duration(minutes: 2));
      final b = restore(state)!;
      expect(
        (b.conversation, b.note, b.drill, b.sent),
        (ch, 'broken ankle', true, 2),
      );
      await b.resume();
      expect(b.active, isTrue);
      await t.pump(const Duration(minutes: 2));
      expect(sent, hasLength(2));
      await t.pump(const Duration(minutes: 1));
      expect(sent, hasLength(3));
      expect(MecpMessage.tryParse(sent.last)!.isDrill, isTrue);
      await b.stop();
    });

    testWidgets('$mesh: reopened late, it sends at once', (t) async {
      final a = beacon(ch);
      await a.start();
      final state = saved.last;
      a.pause();
      clock = clock.add(const Duration(hours: 3));
      final b = restore(state)!;
      await b.resume();
      expect(sent, hasLength(2));
      await b.stop();
    });

    testWidgets('$mesh: an acknowledged beacon comes back without sending', (
      t,
    ) async {
      final a = beacon(ch);
      await a.start();
      rx.add(incoming(ch, 'MECP/3/R01', name: 'Base Camp'));
      await t.pump();
      final b = restore(saved.last)!;
      await b.resume();
      expect((b.active, b.acknowledgedBy), (false, 'Base Camp'));
      await t.pump(const Duration(hours: 1));
      expect(sent, hasLength(1));
      await b.stop();
      await a.stop();
    });

    testWidgets('$mesh: a failed send is counted, retried when asked', (
      t,
    ) async {
      var fail = true;
      final b = DistressBeacon(
        conversation: ch,
        send: (x) async {
          if (fail) throw StateError('no radio');
          sent.add(x);
        },
        position: () async => null,
        incoming: rx.stream,
        maxBytes: 160,
      );
      await b.start();
      expect((b.failed, b.lastFailed), (1, true));
      fail = false;
      // The radio came back: no waiting for the next turn.
      await b.retryNow();
      expect((sent.length, b.lastFailed), (1, false));
      await b.retryNow();
      expect(sent, hasLength(1), reason: 'only after a failure');
      await t.pump(const Duration(minutes: 5));
      expect(sent, hasLength(2));
      await b.stop();
    });

    testWidgets('$mesh: stops at once; "I am OK" also cancels on the mesh', (
      t,
    ) async {
      final a = beacon(ch);
      await a.start();
      await a.stop();
      await t.pump(const Duration(hours: 1));
      expect(sent, hasLength(1));

      final b = beacon(ch);
      await b.start();
      await b.stop(imOk: true);
      expect(MecpMessage.tryParse(sent.last)!.codes, ['B03']);
    });

    testWidgets('$mesh: a hidden beacon stays hidden across a restart', (
      t,
    ) async {
      final a = beacon(dm, hidden: true);
      await a.start();
      a.pause();
      final b = restore(saved.last)!;
      expect(b.hidden, isTrue);
      b.reveal();
      expect(b.hidden, isFalse);
      await t.pump();
      expect(restore(saved.last)!.hidden, isFalse);
    });
  }

  test('nonsense is not restored', () {
    expect(restore(null), isNull);
    expect(restore(''), isNull);
    expect(restore('{'), isNull);
    expect(restore('{"c":"nowhere","every":5,"max":100}'), isNull);
  });

  test('drills are marked, and a long note is cut to fit', () {
    final ch = channels.values.first;
    final d = beacon(ch, drill: true).textFor(null);
    expect(MecpMessage.tryParse(d)!.isDrill, isTrue);
    final long = beacon(ch, note: 'x' * 300, maxBytes: 40).textFor((1, 2));
    expect(long.length, lessThanOrEqualTo(40));
    expect(MecpMessage.tryParse(long)!.position, (1.0, 2.0));
  });
}
