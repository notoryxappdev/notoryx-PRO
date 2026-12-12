import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../meshcore/raw_packet.dart';
import '../meshtastic/messages.dart';
import '../radio/radio_link.dart';
import 'model.dart';

/// Where the opt-in network summaries are posted.
const networkStatsEndpoint =
    'https://sentinel.meshmayhem.org/_api/public/telemetry';

/// The most packets one summary may claim; the site refuses more.
const networkStatsPacketCap = 5000;

/// The most node IDs one summary may carry; the site refuses more.
const networkStatsNodeCap = 200;

/// The scrambled form a node is counted under on the site: the first 8 hex
/// digits of SHA-256 over [nodeText], the node's ID written as text.
String scrambleNodeText(String nodeText) =>
    sha256.convert(utf8.encode(nodeText)).toString().substring(0, 8);

/// A MeshCore node's scrambled ID, from its public key as 64 hex digits.
String scrambleMeshCoreKey(String publicKeyHex) =>
    scrambleNodeText(publicKeyHex.toLowerCase());

/// A Meshtastic node's scrambled ID, from its node number.
String scrambleMeshtasticNode(int nodeNum) =>
    scrambleNodeText(meshtasticNodeId(nodeNum));

/// The parts of one heard packet that count toward a summary. Nothing in it
/// says what the packet carried or who it was for.
class HeardFacts {
  const HeardFacts({this.snr, this.hops, this.node});

  /// Signal to noise in dB, when the radio gave a usable one.
  final double? snr;

  /// Repeaters the packet had passed, when that can be told.
  final int? hops;

  /// The sender's scrambled ID, when the packet names its sender.
  final String? node;
}

/// What counts from a raw packet a MeshCore radio heard at [snr] dB, or null
/// when it came from one of the radios in [ownKeys] (public keys as hex).
///
/// Every packet counts, even one too short to read. Hops are known only for
/// flooded packets, whose path grows at each repeater; a direct packet's
/// path is the way still ahead. Only adverts name their sender in the clear.
HeardFacts? meshCoreHeard(
  Uint8List raw, {
  required double snr,
  Iterable<String> ownKeys = const [],
}) {
  final signal = snr.isFinite ? snr : null;
  final info = MeshCorePacketInfo.parse(raw);
  if (info == null) return HeardFacts(snr: signal);
  final own = {for (final k in ownKeys) k.toLowerCase()};
  final key = info.payload == MeshCorePayload.advert ? info.originKeyHex : null;
  if (key != null && own.contains(key)) return null;
  // Requests, replies, direct messages and returned paths show the first
  // byte of their sender's key. Another node can share that byte; leaving
  // such a packet out errs toward saying less about the person's own radio.
  final from = info.originHash;
  if (from != null && own.any((k) => k.startsWith(from))) return null;
  return HeardFacts(
    snr: signal,
    hops: info.isFlood ? info.hops : null,
    node: key == null ? null : scrambleMeshCoreKey(key),
  );
}

/// What counts from a mesh packet a Meshtastic radio passed on, or null when
/// it has no sender, came from one of the radios in [ownNodes], or reached
/// the radio over MQTT instead of over the air.
HeardFacts? meshtasticHeard(MeshPacket packet, {required Set<int> ownNodes}) {
  if (packet.from == 0 || packet.viaMqtt || ownNodes.contains(packet.from)) {
    return null;
  }
  final snr = packet.rxSnr;
  return HeardFacts(
    snr: snr != null && snr != 0 && snr.isFinite ? snr : null,
    hops: packet.hopsTaken,
    node: scrambleMeshtasticNode(packet.from),
  );
}

/// A running total of what one mesh's radios heard since the last summary.
class HeardTally {
  int _packets = 0;
  double? _bestSnr;
  int? _mostHops;

  int get packets => _packets;
  bool get isEmpty => _packets == 0;

  void add(HeardFacts heard) {
    _packets++;
    final snr = heard.snr;
    if (snr != null && snr > (_bestSnr ?? double.negativeInfinity)) {
      _bestSnr = snr;
    }
    final hops = heard.hops;
    if (hops != null && hops > (_mostHops ?? -1)) _mostHops = hops;
  }

  /// The summary to post for [network], carrying [nodes] (scrambled IDs).
  Map<String, Object?> summary(RadioProtocol network, List<String> nodes) => {
    'network': network.name,
    'packets': _packets.clamp(1, networkStatsPacketCap),
    'bestSnrDb': ?_bestSnr?.clamp(-60, 60),
    'maxHops': ?_mostHops?.clamp(0, 64),
    'nodes': nodes,
  };
}
