import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/app/app_controller.dart';
import 'package:notoryx_pro/app/network_stats_sharing.dart';
import 'package:notoryx_pro/app/radio_connection.dart';
import 'package:notoryx_pro/app/radio_target.dart';
import 'package:notoryx_pro/demo/demo_radio.dart';
import 'package:notoryx_pro/mesh/network_stats.dart';
import 'package:notoryx_pro/meshcore/meshcore.dart';
import 'package:notoryx_pro/meshtastic/meshtastic.dart';
import 'package:notoryx_pro/radio/radio.dart';
import 'package:notoryx_pro/store/mesh_store.dart';

import '../support/scripted_meshcore.dart';
import '../support/scripted_meshtastic.dart';

const meshcore = RadioProtocol.meshcore;
const meshtastic = RadioProtocol.meshtastic;
const myNode = 0xa1b2c3d4;

String keyOf(int seed) =>
    List.filled(32, seed.toRadixString(16).padLeft(2, '0')).join();

/// A flooded MeshCore advert from the node whose key is 32 bytes of [seed].
Uint8List advert(int seed, {int hops = 0}) => Uint8List.fromList([
  (4 << 2) | 1,
  hops,
  ...List.filled(hops, 0x5c),
  ...List.filled(32, seed),
  7,
]);

/// A flooded MeshCore channel post, which doesn't say who sent it.
Uint8List post({int hops = 0}) =>
    Uint8List.fromList([(5 << 2) | 1, hops, ...List.filled(hops, 0x5c), 7, 7]);

MeshPacket mesh(
  int from, {
  double? snr,
  int hopStart = 0,
  int hopLimit = 0,
  bool viaMqtt = false,
}) => MeshPacket(
  from: from,
  to: broadcastNode,
  id: 1,
  rxSnr: snr,
  hopStart: hopStart,
  hopLimit: hopLimit,
  viaMqtt: viaMqtt,
);

class FakeLinks extends LinkFactory {
  FakeLinks(this.byHost);
  final Map<String, RadioLink> byHost;
  @override
  RadioLink create(RadioTarget target, {ConnectionLog? log}) =>
      byHost[(target as TcpTarget).host]!;
}

Future<void> waitFor(bool Function() done) async {
  final sw = Stopwatch()..start();
  while (!done()) {
    if (sw.elapsedMilliseconds > 3000) fail('timed out');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late Map<String, String> prefs;
  late List<Map<String, Object?>> sent;
  late bool online;
  late DateTime now;
  late NetworkStatsSharing stats;

  NetworkStatsSharing make({bool allowed = true}) => NetworkStatsSharing(
    read: (name) async => prefs[name],
    write: (name, value) async => prefs[name] = value,
    allowed: allowed,
    send: (summary) async {
      if (online) sent.add(summary);
      return online;
    },
    clock: () => now,
  );

  setUp(() {
    prefs = {};
    sent = [];
    online = true;
    now = DateTime.utc(2026, 11, 28, 12);
    stats = make();
  });

  tearDown(() => stats.dispose());

  test('is off until switched on, and remembers the choice', () async {
    await stats.start();
    expect(stats.enabled, isFalse);
    await stats.setEnabled(true);
    expect(prefs[NetworkStatsSharing.prefName], 'true');

    final later = make();
    addTearDown(later.dispose);
    await later.start();
    expect(later.enabled, isTrue);

    await stats.setEnabled(false);
    expect(prefs[NetworkStatsSharing.prefName], 'false');
  });

  test('while off nothing is counted, kept or sent', () async {
    stats
      ..heardMeshCore(advert(1), snr: 4)
      ..heardMeshtastic(mesh(0x22, snr: 4), ownNodes: {myNode});
    await stats.sendNow(meshcore);
    await stats.sendNow(meshtastic);
    expect(sent, isEmpty);

    // Nothing heard before the switch went on is in the first summary.
    await stats.setEnabled(true);
    stats.heardMeshCore(post(), snr: 2);
    await stats.sendNow(meshcore);
    expect(sent.single['packets'], 1);
    expect(sent.single['nodes'], isEmpty);
  });

  test('switching off drops what was waiting', () async {
    await stats.setEnabled(true);
    stats
      ..heardMeshCore(advert(1), snr: 4)
      ..heardMeshtastic(mesh(0x22, snr: 4), ownNodes: {myNode});
    await stats.setEnabled(false);
    await stats.setEnabled(true);
    await stats.sendNow(meshcore);
    await stats.sendNow(meshtastic);
    expect(sent, isEmpty);
  });

  test(
    'a MeshCore summary: counts, best signal, most hops, advert nodes',
    () async {
      await stats.setEnabled(true);
      stats
        ..heardMeshCore(advert(1, hops: 2), snr: 4)
        ..heardMeshCore(post(hops: 5), snr: 11.5)
        ..heardMeshCore(post(), snr: -3)
        ..heardMeshCore(advert(1), snr: 1);
      await stats.sendNow(meshcore);
      expect(sent, [
        {
          'network': 'meshcore',
          'packets': 4,
          'bestSnrDb': 11.5,
          'maxHops': 5,
          'nodes': [scrambleMeshCoreKey(keyOf(1))],
        },
      ]);
    },
  );

  test('a Meshtastic summary leaves out own and MQTT packets', () async {
    await stats.setEnabled(true);
    stats
      ..heardMeshtastic(
        mesh(0x22, snr: 6.25, hopStart: 4, hopLimit: 1),
        ownNodes: {myNode},
      )
      ..heardMeshtastic(mesh(0x33), ownNodes: {myNode})
      ..heardMeshtastic(mesh(myNode, snr: 30), ownNodes: {myNode})
      ..heardMeshtastic(mesh(0x44, snr: 30, viaMqtt: true), ownNodes: {myNode})
      ..heardMeshtastic(mesh(0, snr: 30), ownNodes: {myNode});
    await stats.sendNow(meshtastic);
    expect(sent, [
      {
        'network': 'meshtastic',
        'packets': 2,
        'bestSnrDb': 6.25,
        'maxHops': 3,
        'nodes': [scrambleMeshtasticNode(0x22), scrambleMeshtasticNode(0x33)],
      },
    ]);
  });

  test('MeshCore own packets are left out', () async {
    await stats.setEnabled(true);
    stats
      ..heardMeshCore(advert(9), snr: 20, ownKeys: [keyOf(9)])
      ..heardMeshCore(advert(1), snr: 2, ownKeys: [keyOf(9)]);
    await stats.sendNow(meshcore);
    expect(sent.single['packets'], 1);
    expect(sent.single['bestSnrDb'], 2);
    expect(sent.single['nodes'], [scrambleMeshCoreKey(keyOf(1))]);
  });

  test('the two meshes never mix', () async {
    await stats.setEnabled(true);
    stats
      ..heardMeshCore(advert(1, hops: 7), snr: 9)
      ..heardMeshtastic(mesh(0x22, snr: 3), ownNodes: {myNode});
    await stats.sendNow(meshcore);
    expect(sent.single['network'], 'meshcore');
    expect(sent.single['packets'], 1);
    expect(sent.single['nodes'], [scrambleMeshCoreKey(keyOf(1))]);

    await stats.sendNow(meshtastic);
    expect(sent, hasLength(2));
    expect(sent.last, {
      'network': 'meshtastic',
      'packets': 1,
      'bestSnrDb': 3.0,
      'nodes': [scrambleMeshtasticNode(0x22)],
    });

    // A quiet mesh sends nothing just because the other one is busy.
    stats.heardMeshCore(post(), snr: 1);
    await stats.sendNow(meshtastic);
    expect(sent, hasLength(2));
  });

  test('a node is not sent again until six hours have passed', () async {
    await stats.setEnabled(true);
    stats.heardMeshCore(advert(1), snr: 1);
    await stats.sendNow(meshcore);
    expect(sent.last['nodes'], hasLength(1));

    now = now.add(const Duration(hours: 5, minutes: 59));
    stats.heardMeshCore(advert(1), snr: 1);
    await stats.sendNow(meshcore);
    expect(sent.last['packets'], 1);
    expect(sent.last['nodes'], isEmpty);

    now = now.add(const Duration(minutes: 1));
    stats.heardMeshCore(advert(1), snr: 1);
    await stats.sendNow(meshcore);
    expect(sent.last['nodes'], [scrambleMeshCoreKey(keyOf(1))]);
  });

  test('a failed send drops the counts but keeps the nodes', () async {
    await stats.setEnabled(true);
    online = false;
    stats
      ..heardMeshtastic(mesh(0x22, snr: 9), ownNodes: {myNode})
      ..heardMeshtastic(mesh(0x22, snr: 9), ownNodes: {myNode})
      ..heardMeshtastic(mesh(0x33, snr: 9), ownNodes: {myNode});
    await stats.sendNow(meshtastic);
    expect(sent, isEmpty);

    // No second try on its own: nothing goes until something new is heard.
    online = true;
    await stats.sendNow(meshtastic);
    expect(sent, isEmpty);

    stats.heardMeshtastic(mesh(0x44, snr: 1), ownNodes: {myNode});
    await stats.sendNow(meshtastic);
    expect(sent.single['packets'], 1);
    expect(sent.single['bestSnrDb'], 1.0);
    expect(sent.single['nodes'], [
      scrambleMeshtasticNode(0x22),
      scrambleMeshtasticNode(0x33),
      scrambleMeshtasticNode(0x44),
    ]);
  });

  test(
    'at most 200 nodes go in one summary; the rest go in the next',
    () async {
      await stats.setEnabled(true);
      for (var n = 1; n <= 250; n++) {
        stats.heardMeshtastic(mesh(0x1000 + n), ownNodes: {myNode});
      }
      await stats.sendNow(meshtastic);
      expect(sent.single['packets'], 250);
      expect(sent.single['nodes'], hasLength(networkStatsNodeCap));

      stats.heardMeshtastic(mesh(0x1001), ownNodes: {myNode});
      await stats.sendNow(meshtastic);
      final rest = sent.last['nodes']! as List<String>;
      expect(rest, hasLength(50));
      expect(rest, isNot(contains(scrambleMeshtasticNode(0x1001))));
      expect(rest, contains(scrambleMeshtasticNode(0x1000 + 250)));
    },
  );

  test('no more than 2000 unsent nodes are kept', () async {
    await stats.setEnabled(true);
    online = false;
    for (var n = 1; n <= 2100; n++) {
      stats.heardMeshtastic(mesh(0x2000 + n), ownNodes: {myNode});
    }
    await stats.sendNow(meshtastic);
    online = true;
    var nodes = 0;
    for (var round = 0; round < 12; round++) {
      stats.heardMeshtastic(mesh(0x2001), ownNodes: {myNode});
      await stats.sendNow(meshtastic);
      nodes += (sent.last['nodes']! as List).length;
    }
    expect(nodes, NetworkStatsSharing.maxWaitingNodes);
  });

  test('the timer starts at the first packet and sends after five minutes', () {
    fakeAsync((async) {
      final timed = make();
      timed.setEnabled(true);
      async.flushMicrotasks();

      // A quiet mesh: no timer, nothing sent.
      async.elapse(const Duration(minutes: 30));
      expect(sent, isEmpty);
      expect(async.pendingTimers, isEmpty);

      timed.heardMeshCore(advert(1, hops: 1), snr: 3);
      async.elapse(const Duration(minutes: 2));
      timed.heardMeshtastic(mesh(0x22, snr: 5), ownNodes: {myNode});
      async.elapse(const Duration(minutes: 2, seconds: 59));
      expect(sent, isEmpty);

      async.elapse(const Duration(seconds: 1));
      expect(sent.map((s) => s['network']), ['meshcore']);
      async.elapse(const Duration(minutes: 2));
      expect(sent.map((s) => s['network']), ['meshcore', 'meshtastic']);

      // Nothing more was heard, so no timer is left running.
      expect(async.pendingTimers, isEmpty);
      async.elapse(const Duration(hours: 1));
      expect(sent, hasLength(2));
      timed.dispose();
    });
  });

  test('switching off stops the timer', () {
    fakeAsync((async) {
      final timed = make();
      timed.setEnabled(true);
      async.flushMicrotasks();
      timed.heardMeshCore(post(), snr: 3);
      expect(async.pendingTimers, hasLength(1));
      timed.setEnabled(false);
      async.flushMicrotasks();
      expect(async.pendingTimers, isEmpty);
      async.elapse(const Duration(minutes: 10));
      expect(sent, isEmpty);
      timed.dispose();
    });
  });

  test('the demo can never share', () async {
    final demo = make(allowed: false);
    addTearDown(demo.dispose);
    prefs[NetworkStatsSharing.prefName] = 'true';
    await demo.start();
    await demo.setEnabled(true);
    expect(demo.enabled, isFalse);
    demo.heardMeshCore(advert(1), snr: 4);
    await demo.sendNow(meshcore);
    expect(sent, isEmpty);

    final store = MeshStore.memory();
    final app = AppController(store: store, links: DemoLinks());
    expect(app.networkStats.allowed, isFalse);
    app.dispose();
    await store.close();
  });

  group('from connected radios', () {
    late MeshStore store;
    late ScriptedMeshCoreLink coreLink;
    late ScriptedMeshtasticLink mtLink;
    late AppController app;

    Responder companion() =>
        (cmd) => switch (cmd.first) {
          Cmd.appStart => [RadioFrames.selfInfo()],
          Cmd.deviceQuery => [RadioFrames.deviceInfo()],
          Cmd.setDeviceTime => [RadioFrames.ok()],
          Cmd.getContacts => [
            RadioFrames.contactsStart(0),
            RadioFrames.endOfContacts(5),
          ],
          Cmd.getChannel => [RadioFrames.err(2)],
          Cmd.syncNextMessage => [RadioFrames.noMore()],
          _ => [RadioFrames.err(1)],
        };

    /// The push a MeshCore radio sends for a packet it heard.
    Uint8List rxLog(Uint8List raw, {int snrQuarters = 24}) =>
        Uint8List.fromList([0x88, snrQuarters & 0xff, (-101) & 0xff, ...raw]);

    setUp(() {
      store = MeshStore.memory();
      coreLink = ScriptedMeshCoreLink(responder: companion());
      mtLink = ScriptedMeshtasticLink();
      app = AppController(
        store: store,
        links: FakeLinks({'mc': coreLink, 'mt': mtLink}),
        statsSender: (summary) async {
          sent.add(summary);
          return true;
        },
      );
    });

    tearDown(() async {
      await app.shutdown();
      app.dispose();
      await store.close();
    });

    test('each mesh is counted from its own radio', () async {
      final core =
          await app.connect(
                const TcpTarget(host: 'mc', protocol: RadioProtocol.meshcore),
              )
              as MeshCoreConnection;
      final mt = await app.connect(
        const TcpTarget(host: 'mt', protocol: RadioProtocol.meshtastic),
      );

      // Off: heard packets reach the packet logs but are not counted.
      coreLink.push(rxLog(advert(1)));
      mtLink.push(NodeFrames.text(from: 0x22, to: broadcastNode, text: 'a'));
      await waitFor(
        () =>
            core.packetLog.entries.isNotEmpty &&
            mt.packetLog.entries.any((e) => e.from == '!00000022'),
      );

      await app.networkStats.setEnabled(true);
      final own = RadioFrames.key(0x10);
      coreLink
        ..push(rxLog(advert(2, hops: 3)))
        ..push(
          rxLog(
            Uint8List.fromList([(4 << 2) | 1, 0, ...own, 7]),
            snrQuarters: 80,
          ),
        );
      mtLink
        ..push(NodeFrames.text(from: 0x33, to: broadcastNode, text: 'b'))
        ..push(
          NodeFrames.text(from: mtLink.myNode, to: broadcastNode, text: 'c'),
        )
        ..push(
          NodeFrames.packet(
            from: 0x44,
            to: broadcastNode,
            portnum: PortNum.textMessage,
            payload: const [0x64],
            viaMqtt: true,
          ),
        );
      await waitFor(
        () =>
            core.packetLog.entries.length >= 3 &&
            mt.packetLog.entries.any((e) => e.from == '!00000044'),
      );

      await app.networkStats.sendNow(RadioProtocol.meshcore);
      await app.networkStats.sendNow(RadioProtocol.meshtastic);
      expect(sent, [
        {
          'network': 'meshcore',
          'packets': 1,
          'bestSnrDb': 6.0,
          'maxHops': 3,
          'nodes': [scrambleMeshCoreKey(keyOf(2))],
        },
        {
          'network': 'meshtastic',
          'packets': 1,
          'bestSnrDb': 7.5,
          'maxHops': 2,
          'nodes': [scrambleMeshtasticNode(0x33)],
        },
      ]);
    });
  });
}
