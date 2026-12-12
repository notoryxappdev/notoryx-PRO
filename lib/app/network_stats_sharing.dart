import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../mesh/network_stats.dart';
import '../meshtastic/messages.dart';
import '../radio/radio_link.dart';

/// Posts one summary; true when the site accepted it.
typedef StatsSender = Future<bool> Function(Map<String, Object?> summary);

Future<bool> _postSummary(Map<String, Object?> summary) async {
  try {
    final answer = await http
        .post(
          Uri.parse(networkStatsEndpoint),
          headers: const {'content-type': 'application/json'},
          body: jsonEncode(summary),
        )
        .timeout(const Duration(seconds: 10));
    return answer.statusCode == 204;
  } on Object {
    return false;
  }
}

/// One mesh's share of what is waiting to go out.
class _Waiting {
  HeardTally tally = HeardTally();

  /// Scrambled node IDs not sent yet, oldest first.
  final Set<String> nodes = {};

  /// When each scrambled node ID last went out.
  final Map<String, DateTime> sentAt = {};
  Timer? timer;

  void drop() {
    timer?.cancel();
    timer = null;
    tally = HeardTally();
    nodes.clear();
    sentAt.clear();
  }
}

/// Opt-in sharing of how busy the mesh is, for the live network numbers on
/// meshmayhem.org. Off until the person turns it on.
///
/// While on, it adds up what the connected radios hear, MeshCore and
/// Meshtastic apart, and posts each mesh's summary [every] five minutes:
/// how many packets, the best signal, the most hops and short scrambled
/// node IDs. Message text, names, keys and locations are never part of it,
/// and neither are the person's own radios. While off, nothing is counted;
/// turning it off forgets whatever was waiting.
class NetworkStatsSharing extends ChangeNotifier {
  NetworkStatsSharing({
    required Future<String?> Function(String name) read,
    required Future<void> Function(String name, String value) write,
    this.allowed = true,
    StatsSender? send,
    DateTime Function()? clock,
    this.every = const Duration(minutes: 5),
  }) : _read = read,
       _write = write,
       _send = send ?? _postSummary,
       _clock = clock ?? DateTime.now;

  static const prefName = 'network_stats.sharing';

  /// A node that went out in a summary is left out of later ones for this
  /// long, so a busy mesh doesn't repeat every node every five minutes.
  static const resendAfter = Duration(hours: 6);

  /// Unsent node IDs kept per mesh while summaries can't get through.
  static const maxWaitingNodes = 2000;

  /// False for the demo, whose radios are made up: it can never be on.
  final bool allowed;
  final Duration every;
  final Future<String?> Function(String name) _read;
  final Future<void> Function(String name, String value) _write;
  final StatsSender _send;
  final DateTime Function() _clock;

  final Map<RadioProtocol, _Waiting> _meshes = {
    for (final mesh in RadioProtocol.values) mesh: _Waiting(),
  };
  bool _on = false;
  bool _disposed = false;

  /// Goes up each time everything waiting is dropped, so a summary that was
  /// in flight then doesn't put anything back.
  int _round = 0;

  bool get enabled => allowed && _on;

  /// Reads the saved choice.
  Future<void> start() async {
    String? saved;
    try {
      saved = await _read(prefName);
    } on Object {
      // Storage unavailable: stay off.
    }
    if (_disposed) return;
    _on = saved == 'true';
    notifyListeners();
  }

  /// Turns sharing on or off and remembers the choice.
  Future<void> setEnabled(bool on) async {
    if (!allowed || on == _on) return;
    _on = on;
    if (!on) _dropAll();
    notifyListeners();
    try {
      await _write(prefName, on ? 'true' : 'false');
    } on Object {
      // Storage unavailable: the choice lasts until the app closes.
    }
  }

  /// A raw packet a MeshCore radio heard at [snr] dB. [ownKeys] are the
  /// public keys (hex) of the person's connected MeshCore radios.
  void heardMeshCore(
    Uint8List raw, {
    required double snr,
    Iterable<String> ownKeys = const [],
  }) {
    if (!enabled) return;
    _count(
      RadioProtocol.meshcore,
      meshCoreHeard(raw, snr: snr, ownKeys: ownKeys),
    );
  }

  /// A mesh packet a Meshtastic radio passed on. [ownNodes] are the node
  /// numbers of the person's connected Meshtastic radios; until the hearing
  /// radio's own number is known, leave the packet out.
  void heardMeshtastic(MeshPacket packet, {required Set<int> ownNodes}) {
    if (!enabled) return;
    _count(
      RadioProtocol.meshtastic,
      meshtasticHeard(packet, ownNodes: ownNodes),
    );
  }

  void _count(RadioProtocol mesh, HeardFacts? heard) {
    if (heard == null) return;
    final w = _meshes[mesh]!;
    w.tally.add(heard);
    final node = heard.node;
    if (node != null && w.nodes.length < maxWaitingNodes) {
      final sent = w.sentAt[node];
      if (sent == null || _clock().difference(sent) >= resendAfter) {
        w.nodes.add(node);
      }
    }
    // The five minutes start at the first packet; a quiet mesh runs no timer.
    w.timer ??= Timer(every, () => unawaited(sendNow(mesh)));
  }

  /// Posts [mesh]'s summary now, if its radios heard anything.
  Future<void> sendNow(RadioProtocol mesh) async {
    final w = _meshes[mesh]!;
    w.timer?.cancel();
    w.timer = null;
    if (!enabled || w.tally.isEmpty) return;
    final tally = w.tally;
    w.tally = HeardTally();
    final nodes = w.nodes.take(networkStatsNodeCap).toList();
    w.nodes.removeAll(nodes);
    final round = _round;
    final taken = await _send(tally.summary(mesh, nodes));
    if (round != _round) return;
    final now = _clock();
    w.sentAt.removeWhere((_, at) => now.difference(at) >= resendAfter);
    if (taken) {
      for (final node in nodes) {
        w.sentAt[node] = now;
      }
    } else {
      // The counts are gone, with no second try. The nodes wait for the
      // next summary, ahead of any heard since.
      final later = w.nodes.toList();
      w.nodes
        ..clear()
        ..addAll([...nodes, ...later].take(maxWaitingNodes));
    }
  }

  void _dropAll() {
    _round++;
    for (final w in _meshes.values) {
      w.drop();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _dropAll();
    super.dispose();
  }
}
