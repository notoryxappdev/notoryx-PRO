import 'package:flutter/material.dart';

import '../app/app_controller.dart';
import '../app/distress_beacon.dart';
import '../mesh/model.dart';
import 'common.dart';
import 'themes.dart';

/// Sets up a distress beacon and, after a second confirmation, starts it.
Future<void> showBeaconSheet(
  BuildContext context, {
  required AppController app,
  required Conversation conversation,
}) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (_) => _BeaconSheet(app: app, conversation: conversation),
);

class _BeaconSheet extends StatefulWidget {
  const _BeaconSheet({required this.app, required this.conversation});

  final AppController app;
  final Conversation conversation;

  @override
  State<_BeaconSheet> createState() => _BeaconSheetState();
}

class _BeaconSheetState extends State<_BeaconSheet> {
  final _note = TextEditingController();
  int _every = 5;
  bool _drill = false;
  bool _short = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final l = context.l10n;
    final navigator = Navigator.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_drill ? l.beaconConfirmDrill : l.beaconConfirmReal),
        content: Text(l.beaconConfirmUntil(_every)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l.radiosCancel),
          ),
          FilledButton(
            key: const Key('beacon-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.beaconStart),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await widget.app.startBeacon(
      widget.conversation,
      every: Duration(minutes: _every),
      note: _note.text,
      drill: _drill,
      shortPosition: _short,
    );
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    Widget choice(
      String title,
      List<int> options,
      int value,
      void Function(int) set,
    ) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: text.titleSmall),
          Wrap(
            spacing: 8,
            children: [
              for (final o in options)
                ChoiceChip(
                  label: Text(l.beaconMinutes(o)),
                  selected: value == o,
                  onSelected: (_) => setState(() => set(o)),
                ),
            ],
          ),
        ],
      ),
    );
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          bottom: MediaQuery.viewInsetsOf(context).bottom + 8,
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l.beaconTitle, style: text.titleLarge),
              const SizedBox(height: 4),
              Text(l.beaconHelpUntil),
              choice(
                l.beaconEvery,
                const [5, 10, 15],
                _every,
                (v) => _every = v,
              ),
              TextField(
                controller: _note,
                maxLength: 60,
                decoration: InputDecoration(labelText: l.beaconNote),
              ),
              SwitchListTile(
                key: const Key('beacon-drill'),
                contentPadding: EdgeInsets.zero,
                title: Text(l.beaconDrill),
                subtitle: Text(l.beaconDrillHelp),
                value: _drill,
                onChanged: (v) => setState(() => _drill = v),
              ),
              SwitchListTile(
                key: const Key('beacon-short'),
                contentPadding: EdgeInsets.zero,
                title: Text(l.beaconShort),
                subtitle: Text(l.beaconShortHelp),
                value: _short,
                onChanged: (v) => setState(() => _short = v),
              ),
              FilledButton.icon(
                key: const Key('beacon-start'),
                style: FilledButton.styleFrom(
                  backgroundColor: meshColors(Theme.of(context)).sosContainer,
                  foregroundColor: meshColors(Theme.of(context)).onSosContainer,
                ),
                icon: const Icon(Icons.sos),
                label: Text(l.beaconStart),
                onPressed: _start,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Shows a running beacon and stops it with one tap. Once someone
/// acknowledges it, says who, until dismissed. A beacon started by the
/// duress PIN is never shown.
class BeaconBanner extends StatelessWidget {
  const BeaconBanner({super.key, required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<DistressBeacon?>(
    valueListenable: app.beacon,
    builder: (context, beacon, _) {
      if (beacon == null) return const SizedBox.shrink();
      return ListenableBuilder(
        listenable: beacon,
        builder: (context, _) {
          if (beacon.hidden || beacon.done) return const SizedBox.shrink();
          final l = context.l10n;
          final g = meshColors(Theme.of(context));
          final by = beacon.acknowledgedBy;
          return Material(
            color: g.sosContainer,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        by != null
                            ? (by.isEmpty
                                  ? l.beaconAckStopped
                                  : l.beaconAckBy(by))
                            : [
                                if (beacon.drill)
                                  l.beaconNoticeDrill
                                else
                                  l.beaconNoticeReal,
                                l.beaconCount(beacon.sent, beacon.failed),
                                l.beaconNextIn(beacon.gap.inMinutes),
                              ].join(' · '),
                        key: const Key('beacon-status'),
                        style: TextStyle(color: g.onSosContainer),
                      ),
                    ),
                    Wrap(
                      alignment: WrapAlignment.end,
                      children: [
                        TextButton(
                          key: const Key('beacon-ok'),
                          style: TextButton.styleFrom(
                            foregroundColor: g.onSosContainer,
                          ),
                          onPressed: () => beacon.stop(imOk: true),
                          child: Text(l.beaconStopOk),
                        ),
                        FilledButton(
                          key: const Key('beacon-stop'),
                          style: FilledButton.styleFrom(
                            backgroundColor: g.onSosContainer,
                            foregroundColor: g.sosContainer,
                          ),
                          onPressed: beacon.stop,
                          child: Text(
                            by != null ? l.beaconDismiss : l.beaconStop,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    },
  );
}
