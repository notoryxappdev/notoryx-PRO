import 'dart:async';

import 'package:flutter/material.dart';

import '../app/app_controller.dart';
import '../app/safety.dart';
import '../l10n/app_localizations.dart';
import '../mesh/check_in.dart';
import '../mesh/model.dart';
import 'common.dart';

/// The words for a status in the app's language. What goes on the air
/// stays in English so every NOTORYX app reads it.
String checkInStatusName(AppLocalizations l, CheckInStatus s) => switch (s) {
  CheckInStatus.ok => l.safetyStatusOk,
  CheckInStatus.needHelp => l.safetyStatusNeedHelp,
  CheckInStatus.pickMeUp => l.safetyStatusPickMeUp,
  CheckInStatus.atCamp => l.safetyStatusAtCamp,
  CheckInStatus.delayed => l.safetyStatusDelayed,
  CheckInStatus.headingBack => l.safetyStatusHeadingBack,
};

/// A check-in label as received: translated when it is a known status.
String checkInLabelName(AppLocalizations l, String label) =>
    switch (CheckInStatus.fromLabel(label)) {
      final s? => checkInStatusName(l, s),
      null => label,
    };

/// One tap check-ins, trip contacts, overdue alerts and the "Are you OK?"
/// sweep.
class SafetyScreen extends StatefulWidget {
  const SafetyScreen({super.key, required this.app});

  final AppController app;

  @override
  State<SafetyScreen> createState() => _SafetyScreenState();
}

class _SafetyScreenState extends State<SafetyScreen> {
  SafetyService get _safety => widget.app.safety;
  final Map<String, String> _names = {};
  bool _busy = false;
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    _safety.addListener(_changed);
    unawaited(_safety.load());
    // Overdue depends on the time, not only on new messages.
    _clock = Timer.periodic(const Duration(seconds: 30), (_) => _changed());
    _changed();
  }

  @override
  void dispose() {
    _clock?.cancel();
    _safety.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    unawaited(_loadNames());
  }

  Future<void> _loadNames() async {
    var added = false;
    final keys = {
      for (final m in _safety.plan.members) m.key: m as Conversation,
      for (final k in _safety.asked.keys) k: Conversation.tryParse(k),
    };
    for (final MapEntry(:key, :value) in keys.entries) {
      if (value == null || _names.containsKey(key)) continue;
      _names[key] = await widget.app.store.conversationTitle(value);
      added = true;
    }
    if (added && mounted) setState(() {});
  }

  String _name(String key) => _names[key] ?? '…';

  String _time(DateTime at) =>
      TimeOfDay.fromDateTime(at.toLocal()).format(context);

  void _say(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  Future<void> _report(Future<Sending> Function() job) async {
    final l = context.l10n;
    setState(() => _busy = true);
    final done = await job();
    if (!mounted) return;
    setState(() => _busy = false);
    _say(
      done.reached == 0
          ? l.safetyNotSent
          : l.safetySent(done.reached, done.sent.length),
    );
  }

  Future<void> _add() async {
    final l = context.l10n;
    final app = widget.app;
    final choices = <Node>[];
    for (final c in app.connections) {
      final radio = c.radio;
      if (radio == null) continue;
      for (final n in await app.store.nodes(radio.id)) {
        if (n.key == radio.self || !n.canMessage) continue;
        if (n.kind == NodeKind.relay || n.kind == NodeKind.sensor) continue;
        if (_safety.plan.members.contains(
          DirectConversation(n.radioId, n.key),
        )) {
          continue;
        }
        choices.add(n);
      }
    }
    choices.sort(
      (a, b) =>
          a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()),
    );
    if (!mounted) return;
    final picked = await showModalBottomSheet<Node>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.7,
          ),
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(title: Text(l.safetyPickContact)),
              if (choices.isEmpty) ListTile(title: Text(l.safetyNoNodes)),
              for (final n in choices)
                ListTile(
                  key: Key('safety-pick-${n.key}'),
                  title: Text(n.displayName),
                  trailing: ProtocolBadge(n.protocol),
                  onTap: () => Navigator.pop(context, n),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked == null) return;
    final ok = await _safety.addMember(
      DirectConversation(picked.radioId, picked.key),
    );
    if (!ok && mounted) _say(l.safetyContactsFull(TripPlan.maxMembers));
  }

  Widget _chips(
    String title,
    List<int> options,
    int value,
    Future<void> Function(int) set,
  ) {
    final l = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          Wrap(
            spacing: 8,
            children: [
              for (final o in options)
                ChoiceChip(
                  label: Text(o == 0 ? l.safetyOff : l.beaconMinutes(o)),
                  selected: value == o,
                  onSelected: (_) => set(o),
                ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final plan = _safety.plan;
    final none = plan.members.isEmpty;
    final overdue = _safety.overdue.toSet();
    final sweep = _safety.sweep;
    final answers = _safety.answers;
    final last = _safety.lastCheckIn;
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Semantics(
        header: true,
        child: Text(text, style: theme.textTheme.titleMedium),
      ),
    );
    return Scaffold(
      appBar: AppBar(title: Text(l.safetyTitle)),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          for (final key in _safety.asked.keys)
            Card(
              key: Key('safety-asked-$key'),
              margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              color: theme.colorScheme.tertiaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  l.safetyAsked(_name(key)),
                  style: TextStyle(
                    color: theme.colorScheme.onTertiaryContainer,
                  ),
                ),
              ),
            ),
          heading(l.safetyCheckInTitle),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(none ? l.safetyNoContacts : l.safetyCheckInHelp),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final s in CheckInStatus.values)
                  FilledButton.tonal(
                    key: Key('safety-status-${s.name}'),
                    style: s.needsAction
                        ? FilledButton.styleFrom(
                            backgroundColor: theme.colorScheme.errorContainer,
                            foregroundColor: theme.colorScheme.onErrorContainer,
                            minimumSize: const Size(0, 48),
                          )
                        : FilledButton.styleFrom(
                            minimumSize: const Size(0, 48),
                          ),
                    onPressed: none || _busy
                        ? null
                        : () => _report(() => _safety.checkIn(s)),
                    child: Text(checkInStatusName(l, s)),
                  ),
              ],
            ),
          ),
          if (last != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(
                [
                  l.safetyLast(checkInLabelName(l, last.label), _time(last.at)),
                  l.safetySent(last.reached, last.sent.length),
                ].join(' · '),
                key: const Key('safety-last'),
                style: theme.textTheme.bodySmall,
              ),
            ),
          heading(l.safetyContactsTitle),
          for (final m in plan.members)
            ListTile(
              key: Key('safety-member-${m.key}'),
              title: Text(_name(m.key)),
              subtitle: Text(switch (_safety.heard[m.key]) {
                Heard(:final at, label: final label?) =>
                  '${checkInLabelName(l, label)} · ${_time(at)}',
                Heard(:final at) => l.safetyHeardMessage(_time(at)),
                null => l.safetyNotHeard,
              }),
              leading: overdue.contains(m)
                  ? Icon(
                      Icons.warning_amber,
                      color: theme.colorScheme.error,
                      semanticLabel: l.safetyOverdue,
                    )
                  : const Icon(Icons.person_outline),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (overdue.contains(m))
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Text(
                        l.safetyOverdue,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  ProtocolBadge(m.radioId.protocol),
                  IconButton(
                    tooltip: l.safetyRemove,
                    icon: const Icon(Icons.close),
                    onPressed: () => _safety.removeMember(m),
                  ),
                ],
              ),
            ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: TextButton.icon(
                key: const Key('safety-add'),
                icon: const Icon(Icons.person_add_alt),
                label: Text(l.safetyAddContact),
                onPressed: _add,
              ),
            ),
          ),
          SwitchListTile(
            key: const Key('safety-trip'),
            title: Text(l.safetyTripOn),
            subtitle: Text(l.safetyTripHelp),
            value: plan.active,
            onChanged: none
                ? null
                : (on) => on ? _safety.startTrip() : _safety.stopTrip(),
          ),
          _chips(
            l.safetyReminder,
            TripPlan.reminderChoices,
            plan.reminderMinutes,
            _safety.setReminder,
          ),
          _chips(
            l.safetyOverdueAfter,
            TripPlan.overdueChoices,
            plan.overdueMinutes,
            _safety.setOverdue,
          ),
          heading(l.safetyAskTitle),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(l.safetyAskHelp),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton.icon(
                key: const Key('safety-ask-all'),
                icon: const Icon(Icons.campaign_outlined),
                label: Text(l.safetyAskAll),
                onPressed: none || _busy ? null : () => _report(_safety.askAll),
              ),
            ),
          ),
          if (sweep != null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        l.safetySweepSummary(
                          answers.values.where((h) => h != null).length,
                          answers.length,
                          _time(sweep.at),
                        ),
                        key: const Key('safety-sweep-summary'),
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _safety.clearSweep,
                    child: Text(l.safetySweepClear),
                  ),
                ],
              ),
            ),
            for (final MapEntry(key: m, value: h) in answers.entries)
              ListTile(
                key: Key('safety-answer-${m.key}'),
                dense: true,
                leading: Icon(
                  h == null
                      ? Icons.hourglass_empty
                      : Icons.check_circle_outline,
                ),
                title: Text(_name(m.key)),
                subtitle: Text(switch (h) {
                  null =>
                    sweep.sent[m.key] ?? false
                        ? l.safetyNoAnswer
                        : l.safetyRequestNotSent,
                  Heard(:final at, label: final label?) =>
                    '${checkInLabelName(l, label)} · ${_time(at)}',
                  Heard(:final at) => l.safetyAnswered(_time(at)),
                }),
              ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
            child: Text(l.safetyDisclaimer, style: theme.textTheme.bodySmall),
          ),
        ],
      ),
    );
  }
}
