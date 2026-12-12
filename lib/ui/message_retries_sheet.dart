import 'dart:async';

import 'package:flutter/material.dart';

import '../app/app_controller.dart';
import '../app/retry_policy.dart';
import 'common.dart';

/// How many times a direct message is tried along its route, then by
/// flood, before the app gives up.
class MessageRetriesSheet extends StatefulWidget {
  const MessageRetriesSheet({super.key, required this.app});

  final AppController app;

  /// Opens the sheet over [context].
  static Future<void> show(BuildContext context, AppController app) =>
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (_) => MessageRetriesSheet(app: app),
      );

  @override
  State<MessageRetriesSheet> createState() => _MessageRetriesSheetState();
}

class _MessageRetriesSheetState extends State<MessageRetriesSheet> {
  late int _direct = widget.app.retries.directAttempts;
  late int _flood = widget.app.retries.floodAttempts;

  void _save() =>
      unawaited(widget.app.setRetries(direct: _direct, flood: _flood));

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.retriesTitle, style: theme.textTheme.titleMedium),
            _CountSlider(
              key: const Key('retries-direct'),
              label: l.retriesDirect,
              help: l.retriesDirectHelp,
              value: _direct,
              min: RetryPolicy.directRange.min,
              max: RetryPolicy.directRange.max,
              onChanged: (v) => setState(() => _direct = v),
              onChangeEnd: _save,
            ),
            _CountSlider(
              key: const Key('retries-flood'),
              label: l.retriesFlood,
              help: l.retriesFloodHelp,
              value: _flood,
              min: RetryPolicy.floodRange.min,
              max: RetryPolicy.floodRange.max,
              onChanged: (v) => setState(() => _flood = v),
              onChangeEnd: _save,
            ),
            const SizedBox(height: 8),
            Text(
              l.retriesNote,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                key: const Key('retries-reset'),
                onPressed: () {
                  const d = RetryPolicy();
                  setState(() {
                    _direct = d.directAttempts;
                    _flood = d.floodAttempts;
                  });
                  _save();
                },
                child: Text(l.retriesReset),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CountSlider extends StatelessWidget {
  const _CountSlider({
    super.key,
    required this.label,
    required this.help,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final String label;
  final String help;
  final int value;
  final int min;
  final int max;
  final ValueChanged<int> onChanged;
  final VoidCallback onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(label, style: text.titleSmall)),
              Text('$value', style: text.titleSmall),
            ],
          ),
          Text(help, style: text.bodySmall),
          Slider(
            value: value.toDouble(),
            min: min.toDouble(),
            max: max.toDouble(),
            divisions: max - min,
            label: '$value',
            semanticFormatterCallback: (v) => '$label ${v.round()}',
            onChanged: (v) => onChanged(v.round()),
            onChangeEnd: (_) => onChangeEnd(),
          ),
        ],
      ),
    );
  }
}
