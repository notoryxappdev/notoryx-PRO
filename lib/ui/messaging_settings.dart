import 'dart:async';

import 'package:flutter/material.dart';

import '../app/retry_policy.dart';
import '../store/mesh_store.dart';
import 'common.dart';

/// Bottom sheet for configuring message retry behaviour.
class MessagingSettingsSheet extends StatelessWidget {
  const MessagingSettingsSheet({super.key, required this.store});

  final MeshStore store;

  static void show(BuildContext context, {required MeshStore store}) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => MessagingSettingsSheet(store: store),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(l.msgSettingsTitle, style: text.titleMedium),
            ),
            _RetrySlider(
              store: store,
              pref: RetryPolicy.prefDirect,
              defaultVal: 3,
              min: 1,
              max: 10,
              label: l.msgSettingsDirect,
              sub: l.msgSettingsDirectSub,
            ),
            _RetrySlider(
              store: store,
              pref: RetryPolicy.prefFlood,
              defaultVal: 2,
              min: 0,
              max: 5,
              label: l.msgSettingsFlood,
              sub: l.msgSettingsFloodSub,
            ),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                l.msgSettingsNote,
                style: text.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RetrySlider extends StatelessWidget {
  const _RetrySlider({
    required this.store,
    required this.pref,
    required this.defaultVal,
    required this.min,
    required this.max,
    required this.label,
    required this.sub,
  });

  final MeshStore store;
  final String pref;
  final int defaultVal;
  final int min;
  final int max;
  final String label;
  final String sub;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return StreamBuilder<String?>(
      stream: store.watchPreference(pref),
      builder: (context, snap) {
        final val = (int.tryParse(snap.data ?? '') ?? defaultVal)
            .clamp(min, max);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 8),
            Text(label),
            Text(sub, style: text.bodySmall),
            Slider(
              value: val.toDouble(),
              min: min.toDouble(),
              max: max.toDouble(),
              divisions: max - min,
              label: '$val',
              onChanged: (v) => unawaited(
                store.setPreference(pref, '${v.round()}'),
              ),
            ),
          ],
        );
      },
    );
  }
}
