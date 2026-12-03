import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/mesh/network_stats.dart';
import 'package:notoryx_pro/meshtastic/messages.dart';
import 'package:notoryx_pro/radio/radio_link.dart';

String hexOf(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// The 32-byte key 01 02 ... 20.
final countingKey = List.generate(32, (i) => i + 1);

/// A raw MeshCore packet: [route] in header bits 0-1, [payload] type in
/// bits 2-5, then a path of [hops] one-byte hashes and the [body].
Uint8List rawPacket({
  required int route,
  required int payload,
  int hops = 0,
  List<int> body = const [9, 9],
}) => Uint8List.fromList([
  (payload << 2) | route,
  if (route == 0 || route == 3) ...[1, 2, 3, 4],
  hops,
  ...List.filled(hops, 0x5c),
  ...body,
]);

const flood = 1, direct = 2, transportFlood = 0;
const advert = 4, channelText = 5, directText = 2;

void main() {
  group('scrambled node IDs', () {
    test('MeshCore: public key as lowercase hex', () {
      expect(scrambleMeshCoreKey(hexOf(countingKey)), 'da755f2f');
      expect(scrambleMeshCoreKey(hexOf(countingKey).toUpperCase()), 'da755f2f');
    });

    test('Meshtastic: ! and eight hex digits', () {
      expect(scrambleMeshtasticNode(0xa1b2c3d4), 'c3f7b35d');
      expect(scrambleNodeText('!a1b2c3d4'), 'c3f7b35d');
    });
  });

  group('MeshCore packets', () {
    test('a flooded advert gives hops and the sender', () {
      final heard = meshCoreHeard(
        rawPacket(route: flood, payload: advert, hops: 3, body: countingKey),
        snr: 6.5,
      )!;
      expect(heard.snr, 6.5);
      expect(heard.hops, 3);
      expect(heard.node, 'da755f2f');
    });

    test('a transport flood skips its four code bytes', () {
      final heard = meshCoreHeard(
        rawPacket(
          route: transportFlood,
          payload: advert,
          hops: 2,
          body: countingKey,
        ),
        snr: 1,
      )!;
      expect(heard.hops, 2);
      expect(heard.node, 'da755f2f');
    });

    test('a direct route has no known hops', () {
      final heard = meshCoreHeard(
        rawPacket(route: direct, payload: channelText, hops: 4),
        snr: -2,
      )!;
      expect(heard.hops, isNull);
      expect(heard.node, isNull);
      expect(heard.snr, -2);
    });

    test('only adverts name their sender', () {
      // An anonymous request carries a key too, but is not an advert.
      final heard = meshCoreHeard(
        rawPacket(route: flood, payload: 7, body: [0x11, ...countingKey]),
        snr: 0,
      )!;
      expect(heard.node, isNull);
      expect(heard.snr, 0, reason: '0 dB is a real MeshCore reading');
    });

    test('an unknown path length still counts, without hops', () {
      final heard = meshCoreHeard(
        Uint8List.fromList([(channelText << 2) | flood, 0xff, 1, 2]),
        snr: 3,
      )!;
      expect(heard.hops, isNull);
      expect(heard.node, isNull);
    });

    test('a packet too short to read still counts', () {
      final heard = meshCoreHeard(Uint8List.fromList([7]), snr: double.nan)!;
      expect(heard.snr, isNull);
      expect(heard.hops, isNull);
    });

    test('the radio own advert and direct traffic are left out', () {
      final own = [hexOf(countingKey).toUpperCase()];
      expect(
        meshCoreHeard(
          rawPacket(route: flood, payload: advert, hops: 1, body: countingKey),
          snr: 5,
          ownKeys: own,
        ),
        isNull,
      );
      // A direct message: destination hash, then the sender's first byte.
      expect(
        meshCoreHeard(
          rawPacket(route: flood, payload: directText, body: [0x77, 0x01, 5]),
          snr: 5,
          ownKeys: own,
        ),
        isNull,
      );
      expect(
        meshCoreHeard(
          rawPacket(route: flood, payload: directText, body: [0x77, 0x02, 5]),
          snr: 5,
          ownKeys: own,
        ),
        isNotNull,
      );
    });
  });

  group('Meshtastic packets', () {
    const me = 0xa1b2c3d4;

    test('a heard packet gives signal, hops and the sender', () {
      final heard = meshtasticHeard(
        const MeshPacket(
          from: 0x22,
          to: 0xffffffff,
          id: 1,
          rxSnr: 7.25,
          hopStart: 5,
          hopLimit: 2,
        ),
        ownNodes: {me},
      )!;
      expect(heard.snr, 7.25);
      expect(heard.hops, 3);
      expect(heard.node, scrambleNodeText('!00000022'));
    });

    test('no sender, own packets and MQTT arrivals are left out', () {
      MeshPacket from(int n, {bool mqtt = false}) =>
          MeshPacket(from: n, to: 0xffffffff, id: 1, viaMqtt: mqtt);
      expect(meshtasticHeard(from(0), ownNodes: {me}), isNull);
      expect(meshtasticHeard(from(me), ownNodes: {me}), isNull);
      expect(meshtasticHeard(from(0x22, mqtt: true), ownNodes: {me}), isNull);
      expect(meshtasticHeard(from(0x22), ownNodes: {me}), isNotNull);
    });

    test('a zero or missing signal and an unknown hop start are not sent', () {
      MeshPacket p({double? snr, int start = 0, int limit = 0}) => MeshPacket(
        from: 0x22,
        to: 0xffffffff,
        id: 1,
        rxSnr: snr,
        hopStart: start,
        hopLimit: limit,
      );
      expect(meshtasticHeard(p(snr: 0), ownNodes: {me})!.snr, isNull);
      expect(meshtasticHeard(p(), ownNodes: {me})!.snr, isNull);
      expect(
        meshtasticHeard(p(snr: double.infinity), ownNodes: {me})!.snr,
        isNull,
      );
      expect(meshtasticHeard(p(limit: 3), ownNodes: {me})!.hops, isNull);
      expect(
        meshtasticHeard(p(start: 2, limit: 3), ownNodes: {me})!.hops,
        isNull,
      );
      expect(meshtasticHeard(p(start: 3, limit: 3), ownNodes: {me})!.hops, 0);
    });
  });

  group('tally', () {
    test('keeps the best signal and the most hops', () {
      final tally = HeardTally()
        ..add(const HeardFacts(snr: -4, hops: 1))
        ..add(const HeardFacts(snr: 9.5))
        ..add(const HeardFacts(hops: 6));
      expect(tally.summary(RadioProtocol.meshcore, ['aabbccdd']), {
        'network': 'meshcore',
        'packets': 3,
        'bestSnrDb': 9.5,
        'maxHops': 6,
        'nodes': ['aabbccdd'],
      });
    });

    test('leaves out what it never learned, and names the mesh', () {
      final tally = HeardTally()..add(const HeardFacts());
      expect(tally.summary(RadioProtocol.meshtastic, const []), {
        'network': 'meshtastic',
        'packets': 1,
        'nodes': <String>[],
      });
    });

    test('stays inside what the site accepts', () {
      final tally = HeardTally();
      for (var i = 0; i < networkStatsPacketCap + 7; i++) {
        tally.add(const HeardFacts(snr: 99, hops: 200));
      }
      final sent = tally.summary(RadioProtocol.meshcore, const []);
      expect(sent['packets'], 5000);
      expect(sent['bestSnrDb'], 60);
      expect(sent['maxHops'], 64);
    });
  });
}
