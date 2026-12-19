import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/app_controller.dart';
import '../app/app_lock.dart';
import '../l10n/app_localizations.dart';
import '../mesh/model.dart';
import '../store/database_vault.dart';
import '../store/mesh_store.dart';
import 'common.dart';
import 'encryption_tile.dart';

/// Covers the app while locked.
///
/// Only the screen is covered. Radios, a running distress beacon, scheduled
/// messages and notifications all carry on underneath.
class LockGate extends StatefulWidget {
  const LockGate({
    super.key,
    required this.store,
    required this.auth,
    required this.child,
    this.startLocked = false,
    this.now,
    this.onDuress,
    this.onRealPin,
  });

  final MeshStore store;
  final DeviceAuth auth;
  final Widget child;
  final bool startLocked;
  final DateTime Function()? now;

  /// Runs when the duress PIN unlocks the app. The screen then looks
  /// exactly as it does after the person's own PIN.
  final VoidCallback? onDuress;

  /// Runs when the person's own PIN unlocks the app.
  final VoidCallback? onRealPin;

  @override
  State<LockGate> createState() => _LockGateState();
}

class _LockGateState extends State<LockGate> {
  late bool _locked = widget.startLocked;
  LockSettings _settings = const LockSettings();
  bool _asking = false;
  DateTime? _left;
  StreamSubscription<String?>? _prefs;
  StreamSubscription<String?>? _pinPrefs;
  AppPins? _pins;
  final _pin = TextEditingController();
  bool _wrong = false;
  bool _checking = false;
  late final AppLifecycleListener _lifecycle;

  DateTime get _now => (widget.now ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _prefs = widget.store
        .watchPreference(LockSettings.prefName)
        .listen((v) => _settings = LockSettings.decode(v));
    _lifecycle = AppLifecycleListener(onHide: _hidden, onShow: _shown);
    _pinPrefs = widget.store.watchPreference(AppPins.prefName).listen((v) {
      final first = !_pinsKnown;
      _pinsKnown = true;
      final pins = AppPins.decode(v);
      if (!mounted) return;
      setState(() => _pins = pins);
      // With a PIN the person chooses how to unlock; without one the
      // phone's own check comes up by itself.
      if (first && _locked && pins == null) unawaited(_ask());
    });
  }

  bool _pinsKnown = false;
  Duration _wait = Duration.zero;

  Future<void> _tryPin() async {
    final pins = _pins;
    if (pins == null || _checking) return;
    setState(() => _checking = true);
    var match = PinMatch.none;
    var wait = Duration.zero;
    var checked = false;
    try {
      (match, wait) = await PinThrottle.attempt(
        widget.store,
        pins,
        _pin.text,
        now: () => _now,
      );
      checked = true;
    } on Object catch (e) {
      // A failed check must not leave the button dead until a restart.
      debugPrint('pin check: $e');
    } finally {
      if (mounted) {
        _pin.clear();
        setState(() {
          _checking = false;
          _wrong = checked && match == PinMatch.none;
          _wait = wait;
          if (match != PinMatch.none) _locked = false;
        });
        // The "try again in" line goes away when the wait is over.
        _waitOver?.cancel();
        if (wait > Duration.zero) {
          _waitOver = Timer(wait, () {
            if (!mounted) return;
            setState(() {
              _wait = Duration.zero;
              _wrong = false;
            });
          });
        }
      }
    }
    if (!mounted) return;
    if (match == PinMatch.duress) widget.onDuress?.call();
    if (match == PinMatch.real) widget.onRealPin?.call();
  }

  Timer? _waitOver;

  @override
  void dispose() {
    _waitOver?.cancel();
    _lifecycle.dispose();
    unawaited(_prefs?.cancel());
    unawaited(_pinPrefs?.cancel());
    _pin.dispose();
    super.dispose();
  }

  void _hidden() {
    // The system's own prompt hides the app too; that isn't leaving.
    if (!_asking) _left ??= _now;
  }

  void _shown() {
    final left = _left;
    _left = null;
    if (!_settings.on || _locked || left == null) return;
    if (_now.difference(left).inSeconds >= _settings.graceSeconds) {
      setState(() {
        _locked = true;
        _wrong = false;
      });
      if (_pins == null) unawaited(_ask());
    }
  }

  Future<void> _ask() async {
    if (_asking || !mounted) return;
    _asking = true;
    final reason = context.l10n.lockReason;
    final result = await widget.auth.unlock(reason);
    _asking = false;
    if (!mounted) return;
    // With no screen lock left on the phone, staying locked would shut the
    // person out for good.
    if (result != UnlockResult.failed) setState(() => _locked = false);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Stack(
      children: [
        // Locked, the app behind the cover can be neither read out nor
        // reached with a keyboard.
        ExcludeFocus(
          excluding: _locked,
          child: ExcludeSemantics(excluding: _locked, child: widget.child),
        ),
        if (_locked)
          Positioned.fill(
            child: Material(
              key: const Key('lock-cover'),
              color: Theme.of(context).colorScheme.surface,
              // The cover sits above the app's navigator, so the PIN field
              // needs an overlay of its own.
              child: _OverlayHost(
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.lock_outline, size: 48),
                        const SizedBox(height: 12),
                        Text(l.lockLocked, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        if (_pins == null)
                          FilledButton(
                            key: const Key('lock-unlock'),
                            onPressed: _ask,
                            child: Text(l.lockUnlock),
                          )
                        else ...[
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 240),
                            child: TextField(
                              key: const Key('lock-pin'),
                              controller: _pin,
                              obscureText: true,
                              enableSuggestions: false,
                              autocorrect: false,
                              keyboardType: TextInputType.number,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                                LengthLimitingTextInputFormatter(
                                  AppPins.maxLength,
                                ),
                              ],
                              textAlign: TextAlign.center,
                              decoration: InputDecoration(
                                labelText: l.lockPinEnter,
                                errorText: _wait > Duration.zero
                                    ? pinWaitText(l, _wait)
                                    : _wrong
                                    ? l.lockPinWrong
                                    : null,
                              ),
                              onSubmitted: (_) => _tryPin(),
                            ),
                          ),
                          const SizedBox(height: 12),
                          FilledButton(
                            key: const Key('lock-pin-unlock'),
                            onPressed: _checking ? null : _tryPin,
                            child: Text(l.lockUnlock),
                          ),
                          TextButton(
                            key: const Key('lock-unlock'),
                            onPressed: _ask,
                            child: Text(l.lockPinUsePhone),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Gives [child] an [Overlay], for text fields above the navigator.
class _OverlayHost extends StatefulWidget {
  const _OverlayHost({required this.child});

  final Widget child;

  @override
  State<_OverlayHost> createState() => _OverlayHostState();
}

class _OverlayHostState extends State<_OverlayHost> {
  late final _entry = OverlayEntry(builder: (_) => widget.child);

  @override
  void didUpdateWidget(_OverlayHost old) {
    super.didUpdateWidget(old);
    _entry.markNeedsBuild();
  }

  @override
  void dispose() {
    _entry
      ..remove()
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Overlay(initialEntries: [_entry]);
}

/// Turns the lock on or off, after checking it's really the owner.
class LockSettingsScreen extends StatelessWidget {
  const LockSettingsScreen({
    super.key,
    required this.store,
    required this.auth,
    this.vault,
    this.app,
  });

  final MeshStore store;
  final DeviceAuth auth;
  final DatabaseVault? vault;

  /// For choosing where a duress alert goes; null leaves duress out.
  final AppController? app;

  Future<void> _toggle(BuildContext context, LockSettings s, bool on) async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    if (!await auth.available()) {
      messenger.showSnackBar(SnackBar(content: Text(l.lockUnavailable)));
      return;
    }
    if (await auth.unlock(l.lockReason) != UnlockResult.unlocked) return;
    // This only proves the phone's own unlock, which can be forced, so it
    // never brings a hidden beacon into view. The PINs are kept while the
    // lock is off: turn it on again and type the real PIN to see it.
    await LockSettings(on: on, graceSeconds: s.graceSeconds).save(store);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l.lockTitle)),
      body: StreamBuilder<String?>(
        stream: store.watchPreference(LockSettings.prefName),
        builder: (context, snap) {
          final s = LockSettings.decode(snap.data);
          return ListView(
            children: [
              SwitchListTile(
                key: const Key('lock-on'),
                title: Text(l.lockOn),
                subtitle: Text(l.lockHelp),
                value: s.on,
                onChanged: (v) => _toggle(context, s, v),
              ),
              if (s.on)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Wrap(
                    spacing: 8,
                    children: [
                      for (final (secs, label) in [
                        (0, l.lockAtOnce),
                        (60, l.lockAfter1),
                        (300, l.lockAfter5),
                      ])
                        ChoiceChip(
                          label: Text(label),
                          selected: s.graceSeconds == secs,
                          onSelected: (_) => LockSettings(
                            on: true,
                            graceSeconds: secs,
                          ).save(store),
                        ),
                    ],
                  ),
                ),
              if (s.on) _PinTiles(store: store, auth: auth, app: app),
              if (vault case final v?) ...[
                const Divider(),
                EncryptionTile(vault: v),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// "Try again in ..." for a PIN wait: seconds up to two minutes, then
/// whole minutes, rounded up.
String pinWaitText(AppLocalizations l, Duration wait) => wait.inSeconds <= 120
    ? l.lockPinWait(wait.inSeconds < 1 ? 1 : wait.inSeconds)
    : l.lockPinWaitMinutes((wait.inSeconds + 59) ~/ 60);

/// Asks for a PIN; null if cancelled.
Future<String?> _askPin(BuildContext context, String title, String label) {
  final c = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: _PinField(
        key: const Key('pin-ask'),
        controller: c,
        label: label,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.radiosCancel),
        ),
        FilledButton(
          key: const Key('pin-ask-ok'),
          onPressed: () => Navigator.pop(context, c.text),
          child: Text(context.l10n.lockContinue),
        ),
      ],
    ),
  );
}

class _PinField extends StatelessWidget {
  const _PinField({
    super.key,
    required this.controller,
    required this.label,
    this.error,
  });

  final TextEditingController controller;
  final String label;
  final String? error;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    obscureText: true,
    enableSuggestions: false,
    autocorrect: false,
    keyboardType: TextInputType.number,
    inputFormatters: [
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(AppPins.maxLength),
    ],
    decoration: InputDecoration(labelText: label, errorText: error),
  );
}

/// Setting, changing and removing the app PIN, and the way in to the
/// duress PIN. Nothing here says whether a duress PIN exists.
class _PinTiles extends StatelessWidget {
  const _PinTiles({required this.store, required this.auth, this.app});

  final MeshStore store;
  final DeviceAuth auth;
  final AppController? app;

  /// Checks it's the owner: their PIN if there is one, else the phone.
  Future<bool> _owner(BuildContext context, AppPins? pins) async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    if (pins == null) {
      return await auth.unlock(l.lockReason) == UnlockResult.unlocked;
    }
    final typed = await _askPin(context, l.lockPinTitle, l.lockPinCurrent);
    if (typed == null) return false;
    final (match, wait) = await PinThrottle.attempt(store, pins, typed);
    switch (match) {
      case PinMatch.real:
        // The person's own PIN also brings a hidden beacon into view.
        app?.revealBeacon();
        return true;
      case PinMatch.duress:
        // Saying "wrong PIN" here would show whoever was given the duress
        // PIN that it isn't the real one. It is accepted instead, raises
        // the alarm like on the lock screen, and from then on these
        // settings act as if it were the only PIN (see [AppController.decoy]).
        unawaited(app?.triggerDuress());
        return true;
      case PinMatch.none:
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              wait > Duration.zero ? pinWaitText(l, wait) : l.lockPinWrong,
            ),
          ),
        );
        return false;
    }
  }

  /// Whether the duress PIN opened this session; see [AppController.decoy].
  bool get _decoy => app?.decoy ?? false;

  Future<void> _set(BuildContext context, AppPins? pins) async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    if (!await _owner(context, pins) || !context.mounted) return;
    final pin = await showDialog<String>(
      context: context,
      builder: (_) => const _NewPinDialog(),
    );
    if (pin == null) return;
    if (pins == null) {
      final aside = await AppPins.loadAside(store);
      if (aside == null) {
        await (await AppPins.create(pin)).save(store);
        return;
      }
      // Someone holding the duress PIN "removed" the PINs earlier; they
      // were only set aside. Typing the person's own PIN again puts
      // everything back and shows a hidden beacon. Any other PIN takes the
      // duress PIN's place, and the person's own PIN still works.
      //
      // Whatever is typed, the screen shows the same thing. Each PIN that
      // isn't one of the two counts as a wrong try, so this can't be used
      // to guess the person's own PIN faster than the lock screen allows;
      // during a wait nothing is checked at all.
      final (match, _) = await PinThrottle.attempt(store, aside, pin);
      switch (match) {
        case PinMatch.real:
          await aside.restore(store);
          app?.revealBeacon();
        case PinMatch.duress:
          await aside.restore(store);
        case PinMatch.none:
          // This may be the person the app belongs to, not knowing their
          // PIN was kept. The new PIN opens a decoy session but raises no
          // alarm, or every unlock of theirs would send one unseen.
          await (await aside.withDuress(pin, quiet: true)).restore(store);
      }
      return;
    }
    if (_decoy) {
      // Whoever holds the duress PIN "changes the PIN": only the duress
      // PIN changes, the person's own stays.
      //
      // Nothing is ever refused here. A phone with one PIN accepts any new
      // PIN, so a refusal would prove there is a second PIN and name it.
      // The person's own PIN is accepted and nothing is saved: it already
      // works. Every other PIN counts as a wrong try (see above).
      final (match, _) = await PinThrottle.attempt(store, pins, pin);
      if (match == PinMatch.none) {
        await (await pins.withDuress(pin)).save(store);
      }
      return;
    }
    // The duress PIN is kept. The two must differ, and the message says
    // no more than that this PIN can't be used.
    final changed = await pins.withReal(pin);
    if (changed == null) {
      messenger.showSnackBar(SnackBar(content: Text(l.lockPinTryAnother)));
      return;
    }
    await changed.save(store);
  }

  Future<void> _remove(BuildContext context, AppPins pins) async {
    if (!await _owner(context, pins)) return;
    if (_decoy) {
      // To whoever holds the duress PIN the PINs are gone. They are only
      // set aside, so the person's own PIN can still show a hidden beacon.
      await pins.setAside(store);
      return;
    }
    // The real PIN was just typed, which already showed any hidden beacon.
    await AppPins.clear(store);
  }

  Future<void> _duress(BuildContext context, AppPins pins) async {
    final navigator = Navigator.of(context);
    if (!await _owner(context, pins)) return;
    await navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => DuressScreen(store: store, app: app!, decoy: _decoy),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return StreamBuilder<String?>(
      stream: store.watchPreference(AppPins.prefName),
      builder: (context, snap) {
        final pins = AppPins.decode(snap.data);
        return Column(
          children: [
            const Divider(),
            ListTile(
              key: const Key('pin-set'),
              leading: const Icon(Icons.pin_outlined),
              title: Text(pins == null ? l.lockPinSet : l.lockPinChange),
              subtitle: Text(l.lockPinHelp),
              onTap: () => _set(context, pins),
            ),
            if (pins != null) ...[
              ListTile(
                key: const Key('pin-remove'),
                leading: const Icon(Icons.backspace_outlined),
                title: Text(l.lockPinRemove),
                onTap: () => _remove(context, pins),
              ),
              if (app != null)
                ListTile(
                  key: const Key('pin-duress'),
                  leading: const Icon(Icons.shield_outlined),
                  title: Text(l.duressTitle),
                  subtitle: Text(l.duressHelp),
                  onTap: () => _duress(context, pins),
                ),
            ],
          ],
        );
      },
    );
  }
}

class _NewPinDialog extends StatefulWidget {
  const _NewPinDialog();

  @override
  State<_NewPinDialog> createState() => _NewPinDialogState();
}

class _NewPinDialogState extends State<_NewPinDialog> {
  final _a = TextEditingController();
  final _b = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _a.dispose();
    _b.dispose();
    super.dispose();
  }

  void _save() {
    final l = context.l10n;
    if (!AppPins.valid(_a.text)) {
      setState(() => _error = l.lockPinInvalid);
    } else if (_a.text != _b.text) {
      setState(() => _error = l.lockPinMismatch);
    } else {
      Navigator.pop(context, _a.text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return AlertDialog(
      title: Text(l.lockPinTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _PinField(
            key: const Key('pin-new'),
            controller: _a,
            label: l.lockPinNew,
          ),
          _PinField(
            key: const Key('pin-again'),
            controller: _b,
            label: l.lockPinAgain,
            error: _error,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.radiosCancel),
        ),
        FilledButton(
          key: const Key('pin-save'),
          onPressed: _save,
          child: Text(l.duressSave),
        ),
      ],
    );
  }
}

/// Sets the duress PIN and what it does. Only reachable with the
/// person's own PIN.
class DuressScreen extends StatefulWidget {
  const DuressScreen({
    super.key,
    required this.store,
    required this.app,
    this.decoy = false,
  });

  final MeshStore store;
  final AppController app;

  /// Opened with the duress PIN: looks like a phone that has no duress
  /// PIN yet, and saves nothing.
  final bool decoy;

  @override
  State<DuressScreen> createState() => _DuressScreenState();
}

class _DuressScreenState extends State<DuressScreen> {
  final _pin = TextEditingController();
  final _text = TextEditingController();
  AppPins? _pins;
  DuressAction _action = DuressAction.beacon;
  Conversation? _target;
  List<(Conversation, String)> _targets = const [];
  String? _pinError;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final store = widget.store;
    var pins = await AppPins.load(store);
    var d = await DuressSettings.load(store);
    if (widget.decoy) {
      pins = await pins?.withDuress(null);
      d = const DuressSettings();
    }
    final targets = <(Conversation, String)>[];
    for (final s in await store.conversations()) {
      targets.add((
        s.conversation,
        await store.conversationTitle(s.conversation),
      ));
    }
    if (d.conversation case final c? when !targets.any((t) => t.$1 == c)) {
      targets.add((c, await store.conversationTitle(c)));
    }
    if (!mounted) return;
    setState(() {
      _pins = pins;
      _action = d.action;
      _target = d.conversation;
      _text.text = d.text;
      _targets = targets;
    });
  }

  @override
  void dispose() {
    _pin.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    var pins = _pins;
    if (pins == null) return;
    if (widget.decoy) {
      _pin.clear();
      messenger.showSnackBar(SnackBar(content: Text(l.duressSaved)));
      return;
    }
    setState(() {
      _busy = true;
      _pinError = null;
    });
    if (_pin.text.isNotEmpty) {
      String? error;
      if (!AppPins.valid(_pin.text)) {
        error = l.lockPinInvalid;
      } else if (await pins.check(_pin.text) == PinMatch.real) {
        error = l.duressSame;
      }
      if (error != null) {
        if (mounted) {
          setState(() {
            _busy = false;
            _pinError = error;
          });
        }
        return;
      }
      pins = await pins.withDuress(_pin.text);
      await pins.save(widget.store);
    }
    await DuressSettings(
      action: _action,
      conversation: _target,
      text: _text.text.trim(),
    ).save(widget.store);
    if (!mounted) return;
    _pin.clear();
    setState(() {
      _pins = pins;
      _busy = false;
    });
    messenger.showSnackBar(SnackBar(content: Text(l.duressSaved)));
  }

  Future<void> _remove() async {
    final pins = await _pins?.withDuress(null);
    if (pins == null) return;
    await pins.save(widget.store);
    if (mounted) setState(() => _pins = pins);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l.duressTitle)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(l.duressHelp),
          const SizedBox(height: 8),
          // Shown the same whoever opened this screen.
          Text(
            l.duressRevealNote,
            key: const Key('duress-reveal-note'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          _PinField(
            key: const Key('duress-pin'),
            controller: _pin,
            label: l.duressPin,
            error: _pinError,
          ),
          const SizedBox(height: 16),
          Text(l.duressAction, style: Theme.of(context).textTheme.titleSmall),
          RadioGroup<DuressAction>(
            groupValue: _action,
            onChanged: (v) => setState(() => _action = v ?? _action),
            child: Column(
              children: [
                RadioListTile(
                  key: const Key('duress-beacon'),
                  value: DuressAction.beacon,
                  title: Text(l.duressBeacon),
                ),
                RadioListTile(
                  key: const Key('duress-message'),
                  value: DuressAction.message,
                  title: Text(l.duressMessage),
                ),
              ],
            ),
          ),
          if (_action == DuressAction.message)
            TextField(
              key: const Key('duress-text'),
              controller: _text,
              maxLength: 120,
              decoration: InputDecoration(labelText: l.duressText),
            ),
          const SizedBox(height: 8),
          Text(l.duressTarget, style: Theme.of(context).textTheme.titleSmall),
          if (_target == null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(l.duressNoTarget),
            ),
          RadioGroup<Conversation>(
            groupValue: _target,
            onChanged: (v) => setState(() => _target = v),
            child: Column(
              children: [
                for (final (c, title) in _targets)
                  RadioListTile(
                    value: c,
                    title: Text(title),
                    secondary: ProtocolBadge(c.radioId.protocol),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          FilledButton(
            key: const Key('duress-save'),
            onPressed: _busy ? null : _save,
            child: Text(l.duressSave),
          ),
          if (_pins?.duress != null)
            TextButton(
              key: const Key('duress-remove'),
              onPressed: _remove,
              child: Text(l.duressRemove),
            ),
        ],
      ),
    );
  }
}
