import 'diagnostics.dart';
import 'model.dart';

/// How much a finding matters.
enum HealthLevel { good, note, warning, problem }

/// What a finding is about. The screen turns each into words and advice.
enum HealthTopic {
  /// Share of your direct messages that were confirmed.
  delivery,

  /// How many nodes your radios heard lately.
  reach,

  /// Repeaters your radios hear without a hop in between.
  repeaters,

  /// The best signal from a directly heard repeater.
  repeaterSignal,

  /// Background noise at your radio (MeshCore).
  noise,

  /// How busy the channel is (Meshtastic).
  channelLoad,

  /// Favourites and repeaters reporting a low battery.
  battery,

  /// Favourites that were around lately but have gone quiet.
  quiet,
}

/// One thing the check found, good or bad.
class HealthFinding {
  const HealthFinding(
    this.topic,
    this.level, {
    this.count,
    this.value,
    this.names = const [],
  });

  final HealthTopic topic;
  final HealthLevel level;

  /// A whole number for the words (nodes, repeaters, messages).
  final int? count;

  /// A measurement for the words (percent, dB, dBm).
  final double? value;

  /// Nodes it is about, most important first.
  final List<String> names;

  /// Points taken off the score.
  int get penalty => switch ((topic, level)) {
    (_, HealthLevel.good) => 0,
    (HealthTopic.delivery, HealthLevel.problem) => 35,
    (HealthTopic.delivery, HealthLevel.warning) => 15,
    (HealthTopic.reach, HealthLevel.problem) => 40,
    (HealthTopic.repeaters, HealthLevel.warning) => 15,
    (_, HealthLevel.problem) => 20,
    (_, HealthLevel.warning) => 10,
    (_, HealthLevel.note) => 5,
  };
}

/// A plain answer to "how is my mesh doing?", worked out on the phone from
/// what the radios already reported. Nothing is sent or asked for.
class MeshHealth {
  const MeshHealth({required this.score, required this.findings});

  /// 0 to 100; null when there isn't enough to go on yet.
  final int? score;

  /// Worst first.
  final List<HealthFinding> findings;

  /// How far back "lately" reaches for nodes.
  static const recent = Duration(hours: 24);

  /// How far back messages count.
  static const messageWindow = Duration(days: 7);

  /// Fewer finished messages than this say nothing about delivery.
  static const minMessages = 3;

  /// Works it out from every radio's [nodes], the newest [messages], and
  /// each connected radio's latest [samples], as of [now].
  factory MeshHealth.assess({
    required Iterable<Node> nodes,
    required Iterable<Message> messages,
    required Iterable<RadioSample> samples,
    required DateTime now,
  }) {
    final findings = <HealthFinding>[];
    bool heardSince(Node n, Duration d) =>
        n.lastHeard != null && now.difference(n.lastHeard!) <= d;

    // A node known to two radios is one node: keep the entry heard most
    // recently, and remember the nearest it was heard by any radio.
    final byKey = <NodeKey, Node>{};
    final nearest = <NodeKey, PathFacts>{};
    for (final n in nodes) {
      final kept = byKey[n.key];
      if (kept == null ||
          (n.lastHeard != null &&
              (kept.lastHeard == null ||
                  n.lastHeard!.isAfter(kept.lastHeard!)))) {
        byKey[n.key] = n;
      }
      if (heardSince(n, recent)) {
        final best = nearest[n.key];
        final closer =
            n.path.hops != null &&
            (best?.hops == null || n.path.hops! < best!.hops!);
        final sameButLouder =
            best != null &&
            n.path.hops == best.hops &&
            n.path.snr != null &&
            (best.snr == null || n.path.snr! > best.snr!);
        if (best == null || closer || sameButLouder) nearest[n.key] = n.path;
      }
    }
    final all = byKey.values.toList();
    final lately = all.where((n) => heardSince(n, recent)).toList();

    // Delivery: direct messages that finished one way or the other.
    var delivered = 0, failed = 0;
    for (final m in messages) {
      if (!m.outgoing || m.conversation is! DirectConversation) continue;
      if (now.difference(m.sentAt) > messageWindow) continue;
      switch (m.delivery) {
        case Delivered():
          delivered++;
        case Failed():
          failed++;
        default:
      }
    }
    final finished = delivered + failed;
    if (finished >= minMessages) {
      final percent = delivered * 100 / finished;
      findings.add(
        HealthFinding(
          HealthTopic.delivery,
          percent < 50
              ? HealthLevel.problem
              : percent < 80
              ? HealthLevel.warning
              : HealthLevel.good,
          count: finished,
          value: percent,
        ),
      );
    }

    if (all.isEmpty && finished < minMessages) {
      return const MeshHealth(score: null, findings: []);
    }

    // Reach.
    findings.add(
      HealthFinding(
        HealthTopic.reach,
        lately.isEmpty
            ? HealthLevel.problem
            : lately.length < 3
            ? HealthLevel.warning
            : HealthLevel.good,
        count: lately.length,
      ),
    );

    // Repeaters in direct range.
    final relays = [
      for (final n in lately)
        if (n.kind == NodeKind.relay) n,
    ];
    final direct = [
      for (final n in relays)
        if (nearest[n.key]?.hops == 0) n,
    ];
    // Some radios don't say how far away a repeater is. When none is known
    // to be direct but one might be, say nothing rather than "none".
    final mightBeDirect = relays.any((n) => nearest[n.key]?.hops == null);
    if (lately.isNotEmpty && (direct.isNotEmpty || !mightBeDirect)) {
      findings.add(
        HealthFinding(
          HealthTopic.repeaters,
          direct.isEmpty
              ? HealthLevel.warning
              : direct.length == 1
              ? HealthLevel.note
              : HealthLevel.good,
          count: direct.length,
          names: [for (final n in direct) n.displayName],
        ),
      );
    }
    final snrs = [for (final n in direct) ?nearest[n.key]?.snr];
    if (snrs.isNotEmpty) {
      final best = snrs.reduce((a, b) => a > b ? a : b);
      findings.add(
        HealthFinding(
          HealthTopic.repeaterSignal,
          best < -5 ? HealthLevel.warning : HealthLevel.good,
          value: best,
        ),
      );
    }

    // The radio's own readings: the worst of the connected radios.
    int? noise;
    double? load;
    for (final s in samples) {
      final n = s.noiseFloor;
      if (n != null && (noise == null || n > noise)) noise = n;
      final c = s.channelUtilization;
      if (c != null && (load == null || c > load)) load = c;
    }
    if (noise != null) {
      findings.add(
        HealthFinding(
          HealthTopic.noise,
          noise > -85
              ? HealthLevel.problem
              : noise > -95
              ? HealthLevel.warning
              : HealthLevel.good,
          value: noise.toDouble(),
        ),
      );
    }
    if (load != null) {
      findings.add(
        HealthFinding(
          HealthTopic.channelLoad,
          load >= 40
              ? HealthLevel.problem
              : load >= 25
              ? HealthLevel.warning
              : HealthLevel.good,
          value: load,
        ),
      );
    }

    // Nodes you rely on.
    final low = [
      for (final n in lately)
        if ((n.isFavorite || n.kind == NodeKind.relay) &&
            n.batteryPercent != null &&
            n.batteryPercent! < 20)
          n.displayName,
    ];
    if (low.isNotEmpty) {
      findings.add(
        HealthFinding(
          HealthTopic.battery,
          HealthLevel.note,
          count: low.length,
          names: low,
        ),
      );
    }
    final quiet = [
      for (final n in all)
        if (n.isFavorite &&
            !heardSince(n, const Duration(hours: 48)) &&
            heardSince(n, const Duration(days: 14)))
          n.displayName,
    ];
    if (quiet.isNotEmpty) {
      findings.add(
        HealthFinding(
          HealthTopic.quiet,
          HealthLevel.note,
          count: quiet.length,
          names: quiet,
        ),
      );
    }

    findings.sort((a, b) {
      final byLevel = b.level.index.compareTo(a.level.index);
      return byLevel != 0 ? byLevel : b.penalty.compareTo(a.penalty);
    });
    final lost = findings.fold(0, (sum, f) => sum + f.penalty);
    return MeshHealth(score: (100 - lost).clamp(0, 100), findings: findings);
  }
}
