import 'package:flutter/material.dart';

import '../app/app_controller.dart';
import '../mesh/mesh.dart';
import '../mesh/mesh_health.dart';
import '../store/mesh_store.dart';
import 'common.dart';
import 'list_insets.dart';

/// "How is my mesh doing?": a score out of 100 and the reasons behind it,
/// worst first, each with what to do about it.
class MeshHealthScreen extends StatelessWidget {
  const MeshHealthScreen({super.key, required this.app, this.now});

  final AppController app;

  /// The time to judge by; the clock when null (tests set it).
  final DateTime Function()? now;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l.healthTitle)),
      body: StreamBuilder<List<Node>>(
        stream: app.store.watchAllNodes(),
        builder: (context, nodes) => StreamBuilder<List<StoredMessage>>(
          stream: app.store.watchSentDirectMessages(
            (now ?? DateTime.now)().subtract(MeshHealth.messageWindow),
          ),
          builder: (context, messages) {
            if (!nodes.hasData || !messages.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final health = MeshHealth.assess(
              nodes: nodes.data!,
              messages: [for (final m in messages.data!) m.message],
              samples: [for (final c in app.connections) ?c.samples.latest],
              now: (now ?? DateTime.now)(),
            );
            return MeshHealthView(health: health);
          },
        ),
      ),
    );
  }
}

/// The score and findings of one [MeshHealth].
class MeshHealthView extends StatelessWidget {
  const MeshHealthView({super.key, required this.health});

  final MeshHealth health;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    final score = health.score;
    if (score == null) {
      return EmptyState(l.healthNoData, icon: Icons.monitor_heart_outlined);
    }
    final grade = score >= 80
        ? l.healthGood
        : score >= 50
        ? l.healthFair
        : l.healthPoor;
    return ListView(
      padding: withBottomInset(context, const EdgeInsets.all(16)),
      children: [
        Semantics(
          container: true,
          label: '${l.healthScore(score)}, $grade',
          child: ExcludeSemantics(
            child: Row(
              children: [
                SizedBox(
                  width: 72,
                  height: 72,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      CircularProgressIndicator(
                        value: score / 100,
                        strokeWidth: 7,
                        backgroundColor: Theme.of(
                          context,
                        ).colorScheme.surfaceContainerHighest,
                      ),
                      Center(child: Text('$score', style: text.headlineSmall)),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(grade, style: text.titleLarge),
                      Text(l.healthScore(score)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        for (final f in health.findings) _FindingCard(f),
        const SizedBox(height: 8),
        Text(l.healthIntro, style: text.bodySmall),
      ],
    );
  }
}

class _FindingCard extends StatelessWidget {
  const _FindingCard(this.finding);

  final HealthFinding finding;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final f = finding;
    final scheme = Theme.of(context).colorScheme;
    final (icon, color) = switch (f.level) {
      HealthLevel.good => (Icons.check_circle_outline, scheme.primary),
      HealthLevel.note => (Icons.info_outline, scheme.onSurfaceVariant),
      HealthLevel.warning => (Icons.warning_amber_outlined, scheme.tertiary),
      HealthLevel.problem => (Icons.error_outline, scheme.error),
    };
    final count = f.count ?? 0;
    final value = f.value ?? 0;
    final (title, advice) = switch (f.topic) {
      HealthTopic.delivery => (
        l.healthDelivery(value.round(), count),
        l.healthDeliveryAdvice,
      ),
      HealthTopic.reach => (l.healthReach(count), l.healthReachAdvice),
      HealthTopic.repeaters => (
        l.healthRepeaters(count),
        l.healthRepeatersAdvice,
      ),
      HealthTopic.repeaterSignal => (
        l.healthRepeaterSignal(value.toStringAsFixed(1)),
        l.healthRepeaterSignalAdvice,
      ),
      HealthTopic.noise => (l.healthNoise(value.round()), l.healthNoiseAdvice),
      HealthTopic.channelLoad => (
        l.healthChannelLoad(value.round()),
        l.healthChannelLoadAdvice,
      ),
      HealthTopic.battery => (l.healthBattery(count), l.healthBatteryAdvice),
      HealthTopic.quiet => (l.healthQuiet(count), l.healthQuietAdvice),
    };
    final names = f.names.take(5).join(', ');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: Theme.of(context).textTheme.titleSmall),
                  if (names.isNotEmpty) Text(names),
                  if (f.level != HealthLevel.good) ...[
                    const SizedBox(height: 4),
                    Text(advice),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
