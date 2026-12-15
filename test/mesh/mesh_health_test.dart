import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/mesh/mesh.dart';
import 'package:notoryx_pro/mesh/mesh_health.dart';

void main() {
  final now = DateTime.utc(2026, 12, 3, 12);
  final radio = RadioId.meshcore('ab' * 32);
  var next = 1;

  Node node(
    String name, {
    Duration ago = const Duration(hours: 1),
    NodeKind kind = NodeKind.person,
    int? hops,
    double? snr,
    bool favourite = false,
    int? battery,
  }) => Node(
    key: NodeKey.meshcore((next++).toRadixString(16).padLeft(2, '0') * 32),
    radioId: radio,
    name: name,
    kind: kind,
    lastHeard: now.subtract(ago),
    path: PathFacts(hops: hops, snr: snr),
    isFavorite: favourite,
    batteryPercent: battery,
  );

  Message dm(DeliveryState state, {Duration ago = const Duration(hours: 2)}) =>
      Message(
        conversation: DirectConversation(radio, NodeKey.meshcore('cd' * 32)),
        text: 'x',
        outgoing: true,
        sentAt: now.subtract(ago),
        receivedAt: now.subtract(ago),
        delivery: state,
      );

  HealthFinding? find(MeshHealth h, HealthTopic t) =>
      h.findings.where((f) => f.topic == t).firstOrNull;

  test('nothing known yet gives no score', () {
    final h = MeshHealth.assess(
      nodes: const [],
      messages: const [],
      samples: const [],
      now: now,
    );
    expect(h.score, isNull);
    expect(h.findings, isEmpty);
  });

  test('a healthy mesh scores 100 with only good findings', () {
    final h = MeshHealth.assess(
      nodes: [
        node('Peak', kind: NodeKind.relay, hops: 0, snr: 6),
        node('Mill', kind: NodeKind.relay, hops: 0, snr: 2),
        node('Ann'),
        node('Bob'),
      ],
      messages: [for (var i = 0; i < 5; i++) dm(const Delivered())],
      samples: [RadioSample(time: now, noiseFloor: -112)],
      now: now,
    );
    expect(h.score, 100);
    expect(h.findings.every((f) => f.level == HealthLevel.good), isTrue);
    expect(find(h, HealthTopic.repeaters)!.count, 2);
    expect(find(h, HealthTopic.repeaterSignal)!.value, 6);
  });

  test('poor delivery is the worst finding and costs the most', () {
    final h = MeshHealth.assess(
      nodes: [
        node('Peak', kind: NodeKind.relay, hops: 0, snr: 6),
        node('Mill', kind: NodeKind.relay, hops: 0, snr: 2),
        node('Ann'),
      ],
      messages: [
        dm(const Delivered()),
        for (var i = 0; i < 3; i++) dm(const Failed('no ack')),
      ],
      samples: const [],
      now: now,
    );
    expect(h.findings.first.topic, HealthTopic.delivery);
    expect(h.findings.first.level, HealthLevel.problem);
    expect(h.findings.first.value, 25);
    expect(h.findings.first.count, 4);
    expect(h.score, 65);
  });

  test('too few or too old messages say nothing about delivery', () {
    final h = MeshHealth.assess(
      nodes: [node('Ann'), node('Bob'), node('Cy')],
      messages: [
        dm(const Failed('no ack')),
        dm(const Failed('no ack')),
        for (var i = 0; i < 5; i++)
          dm(const Failed('no ack'), ago: const Duration(days: 9)),
        dm(const Sent()),
      ],
      samples: const [],
      now: now,
    );
    expect(find(h, HealthTopic.delivery), isNull);
  });

  test('hearing nobody lately is a problem', () {
    final h = MeshHealth.assess(
      nodes: [node('Ann', ago: const Duration(days: 3))],
      messages: const [],
      samples: const [],
      now: now,
    );
    final reach = find(h, HealthTopic.reach)!;
    expect(reach.level, HealthLevel.problem);
    expect(reach.count, 0);
    expect(find(h, HealthTopic.repeaters), isNull);
    expect(h.score, 60);
  });

  test('one repeater in range is a note; none is a warning', () {
    final one = MeshHealth.assess(
      nodes: [
        node('Peak', kind: NodeKind.relay, hops: 0, snr: -8),
        node('Far', kind: NodeKind.relay, hops: 2),
        node('Ann'),
      ],
      messages: const [],
      samples: const [],
      now: now,
    );
    expect(find(one, HealthTopic.repeaters)!.level, HealthLevel.note);
    expect(find(one, HealthTopic.repeaters)!.names, ['Peak']);
    expect(find(one, HealthTopic.repeaterSignal)!.level, HealthLevel.warning);

    final none = MeshHealth.assess(
      nodes: [node('Ann'), node('Bob'), node('Cy')],
      messages: const [],
      samples: const [],
      now: now,
    );
    expect(find(none, HealthTopic.repeaters)!.level, HealthLevel.warning);
    expect(find(none, HealthTopic.repeaterSignal), isNull);
  });

  test('repeaters at an unknown distance are not called out of range', () {
    final h = MeshHealth.assess(
      nodes: [
        node('Peak', kind: NodeKind.relay),
        node('Ann'),
        node('Bob'),
      ],
      messages: const [],
      samples: const [],
      now: now,
    );
    expect(find(h, HealthTopic.repeaters), isNull);
    expect(h.score, 100);
  });

  test('a node known to two radios counts once, by its nearest hearing', () {
    final peak = node('Peak', kind: NodeKind.relay, hops: 0, snr: 4);
    final viaOther = Node(
      key: peak.key,
      radioId: RadioId.meshcore('ef' * 32),
      name: 'Peak',
      kind: NodeKind.relay,
      lastHeard: now.subtract(const Duration(minutes: 5)),
      path: const PathFacts(hops: 2),
    );
    final h = MeshHealth.assess(
      nodes: [viaOther, peak, node('Ann'), node('Bob')],
      messages: const [],
      samples: const [],
      now: now,
    );
    expect(find(h, HealthTopic.reach)!.count, 3);
    expect(find(h, HealthTopic.repeaters)!.level, HealthLevel.note);
    expect(find(h, HealthTopic.repeaters)!.count, 1);
    expect(find(h, HealthTopic.repeaterSignal)!.value, 4);
  });

  test('noise and channel load take the worst connected radio', () {
    final h = MeshHealth.assess(
      nodes: [node('Ann'), node('Bob'), node('Cy')],
      messages: const [],
      samples: [
        RadioSample(time: now, noiseFloor: -110, channelUtilization: 12),
        RadioSample(time: now, noiseFloor: -90, channelUtilization: 45),
      ],
      now: now,
    );
    expect(find(h, HealthTopic.noise)!.level, HealthLevel.warning);
    expect(find(h, HealthTopic.noise)!.value, -90);
    expect(find(h, HealthTopic.channelLoad)!.level, HealthLevel.problem);
    expect(find(h, HealthTopic.channelLoad)!.value, 45);
  });

  test('low batteries and quiet favourites are named', () {
    final h = MeshHealth.assess(
      nodes: [
        node('Peak', kind: NodeKind.relay, hops: 0, battery: 12),
        node('Ann', favourite: true, battery: 80),
        node('Bob', battery: 5),
        node('Dee', favourite: true, ago: const Duration(days: 4)),
        node('Old', favourite: true, ago: const Duration(days: 30)),
      ],
      messages: const [],
      samples: const [],
      now: now,
    );
    expect(find(h, HealthTopic.battery)!.names, ['Peak']);
    expect(find(h, HealthTopic.quiet)!.names, ['Dee']);
  });

  test('the score never drops below zero', () {
    final h = MeshHealth.assess(
      nodes: [node('Ann', ago: const Duration(days: 3), favourite: true)],
      messages: [for (var i = 0; i < 4; i++) dm(const Failed('no ack'))],
      samples: [
        RadioSample(time: now, noiseFloor: -70, channelUtilization: 60),
      ],
      now: now,
    );
    expect(h.score, 0);
  });
}
