import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../mesh/check_in.dart';
import '../mesh/mecp.dart';
import '../mesh/model.dart';
import '../mesh/plus_code.dart';
import '../store/mesh_store.dart';

/// Repeats an MECP distress beacon on one conversation until someone
/// acknowledges it or the person stops it.
///
/// Only ever started by a person (or by their duress PIN). It is saved
/// after every change, so it carries on after the app restarts. The gap
/// between beacons grows the longer it runs, so a long emergency doesn't
/// hog the channel, but it never ends by itself.
class DistressBeacon extends ChangeNotifier {
  DistressBeacon({
    required this.conversation,
    required Future<void> Function(String text) send,
    required Future<(double, double)?> Function() position,
    required Stream<StoredMessage> incoming,
    required this.maxBytes,
    Duration every = minEvery,
    this.note = '',
    this.drill = false,
    this.shortPosition = false,
    this.hidden = false,
    Future<String> Function(Message)? nameOf,
    Future<void> Function(String? saved)? save,
    List<String> Function()? myNames,
    DateTime? Function()? connectedAt,
    DateTime Function()? now,
  }) : _send = send,
       _myNames = myNames,
       _connectedAt = connectedAt,
       _position = position,
       _incoming = incoming,
       _nameOf = nameOf,
       _save = save,
       _now = now ?? DateTime.now,
       every = every < minEvery ? minEvery : every;

  /// A beacon as it was saved by [encode], or null if [saved] isn't one.
  static DistressBeacon? restore(
    String? saved, {
    required Future<void> Function(String text) send,
    required Future<(double, double)?> Function() position,
    required Stream<StoredMessage> incoming,
    Future<String> Function(Message)? nameOf,
    Future<void> Function(String? saved)? save,
    List<String> Function()? myNames,
    DateTime? Function()? connectedAt,
    DateTime Function()? now,
  }) {
    if (saved == null || saved.isEmpty) return null;
    final Object? j;
    try {
      j = jsonDecode(saved);
    } on FormatException {
      return null;
    }
    if (j is! Map<String, Object?>) return null;
    final key = j['c'];
    final every = j['every'];
    final max = j['max'];
    if (key is! String || every is! int || max is! int) return null;
    final c = Conversation.tryParse(key);
    if (c == null) return null;
    final by = j['by'];
    final sent = j['sent'];
    final failed = j['failed'];
    final last = j['last'];
    final first = j['first'];
    final others = j['others'];
    final note = j['note'];
    return DistressBeacon(
        conversation: c,
        send: send,
        position: position,
        incoming: incoming,
        maxBytes: max,
        every: Duration(minutes: every),
        note: note is String ? note : '',
        drill: j['drill'] == true,
        shortPosition: j['short'] == true,
        hidden: j['hidden'] == true,
        nameOf: nameOf,
        save: save,
        myNames: myNames,
        connectedAt: connectedAt,
        now: now,
      )
      ..sent = sent is int ? sent : 0
      ..failed = failed is int ? failed : 0
      ..acknowledgedBy = by is String ? by : null
      .._lastTry = last is String ? DateTime.tryParse(last) : null
      .._firstSent = first is String ? DateTime.tryParse(first) : null
      .._otherBeacons.addAll({
        if (others is Map<String, Object?>)
          for (final MapEntry(:key, :value) in others.entries)
            if (value is String) key: ?DateTime.tryParse(value),
      });
  }

  /// The shortest allowed gap between beacons, so one can't hog a channel.
  static const minEvery = Duration(minutes: 5);

  /// The longest the gap grows to.
  static const maxEvery = Duration(hours: 1);

  /// Beacons sent at one gap before it doubles.
  static const sendsPerStep = 3;

  /// MECP codes that count as an acknowledgement: beacon acknowledged,
  /// acknowledged, help coming.
  static const ackCodes = {'B02', 'R01', 'R02'};

  /// How long someone else's beacon on the same channel makes an
  /// acknowledgement there ambiguous: twice the longest gap, so a beacon
  /// that is still repeating is never forgotten between two of its sends.
  static const otherBeaconWindow = Duration(hours: 2);

  final Conversation conversation;
  final Future<void> Function(String text) _send;
  final Future<(double, double)?> Function() _position;
  final Stream<StoredMessage> _incoming;
  final Future<String> Function(Message)? _nameOf;
  final Future<void> Function(String? saved)? _save;
  final List<String> Function()? _myNames;

  /// When this beacon's radio last connected, if known.
  final DateTime? Function()? _connectedAt;
  final DateTime Function() _now;

  /// Other people's beacons heard on this channel, by sender, and when.
  final Map<String, DateTime> _otherBeacons = {};

  /// The largest message the radio can send.
  final int maxBytes;

  /// The first gap between beacons; see [gap] for the gap now.
  final Duration every;

  /// Added to each beacon.
  final String note;

  /// Marked as a practice (D01), so nobody treats it as real.
  final bool drill;

  /// Sends position as a Plus Code to save airtime. Other MECP apps may
  /// only understand `lat,lon`.
  final bool shortPosition;

  /// Started by the duress PIN: nothing on screen may show it.
  bool hidden;

  /// Beacons the radio accepted.
  int sent = 0;

  /// Beacons that couldn't be sent.
  int failed = 0;

  /// Who acknowledged it; null until someone does.
  String? acknowledgedBy;

  /// Whether someone acknowledged it. It stops repeating then, and stays
  /// on screen until dismissed with [stop].
  bool get acknowledged => acknowledgedBy != null;

  /// Whether it is still repeating.
  bool get active => _active;
  bool _active = false;

  /// Whether it was stopped or dismissed for good.
  bool get done => _done;
  bool _done = false;

  /// Whether the last beacon couldn't be sent.
  bool get lastFailed => _lastFailed;
  bool _lastFailed = false;

  DateTime? _lastTry;

  /// When the first beacon went out. Nothing written before that can be an
  /// answer to it.
  DateTime? _firstSent;

  /// A radio hands over the messages it was holding right after it
  /// connects. For this long after a connection a message's own time
  /// decides whether it is one of those.
  static const backlogWindow = Duration(minutes: 2);

  /// Within [backlogWindow], how far a sender's clock may be behind ours
  /// before its message is taken for an old one.
  static const clockSkew = Duration(minutes: 5);

  /// The same, when nothing says when the radio connected and every
  /// message has to be judged by its own time. Wide, because that time
  /// comes from the sender's clock (MeshCore) or our node's (Meshtastic),
  /// and a clock that lags must not keep a real answer from counting.
  static const looseClockSkew = Duration(hours: 1);

  /// Messages that arrived while the very first beacon was being sent.
  /// They are judged once it is known whether it went out.
  final _held = <Message>[];
  bool _sending = false;
  Timer? _repeat;
  StreamSubscription<StoredMessage>? _sub;

  /// The gap after [sent] beacons: [every], doubling every [sendsPerStep]
  /// beacons up to [maxEvery] (or [every] itself, if that is longer).
  Duration gapAfter(int sent) {
    final steps = sent <= 0 ? 0 : (sent - 1) ~/ sendsPerStep;
    final top = every > maxEvery ? every : maxEvery;
    var gap = every;
    for (var i = 0; i < steps && gap < top; i++) {
      gap *= 2;
    }
    return gap > top ? top : gap;
  }

  /// The gap before the next beacon.
  Duration get gap => gapAfter(sent);

  /// What to save so [restore] can carry on.
  String encode() => jsonEncode({
    'c': conversation.key,
    'every': every.inMinutes,
    'max': maxBytes,
    if (note.isNotEmpty) 'note': note,
    if (drill) 'drill': true,
    if (shortPosition) 'short': true,
    if (hidden) 'hidden': true,
    'sent': sent,
    'failed': failed,
    if (acknowledgedBy != null) 'by': acknowledgedBy,
    if (_lastTry != null) 'last': _lastTry!.toUtc().toIso8601String(),
    if (_firstSent != null) 'first': _firstSent!.toUtc().toIso8601String(),
    if (_otherBeacons.isNotEmpty)
      'others': {
        for (final e in _otherBeacons.entries)
          e.key: e.value.toUtc().toIso8601String(),
      },
  });

  Future<void> _persist() async {
    try {
      await _save?.call(_done ? null : encode());
    } on Object catch (e) {
      debugPrint('beacon save: $e');
    }
  }

  /// The beacon's text for a position.
  String textFor((double, double)? at) {
    final codes = ['B01', if (drill) 'D01', if (at != null) 'P05'];
    var free = [
      if (at != null)
        shortPosition
            ? PlusCode.encode(at.$1, at.$2)
            : '${at.$1.toStringAsFixed(4)},${at.$2.toStringAsFixed(4)}',
      if (note.trim().isNotEmpty) note.trim(),
    ].join(' ');
    var m = MecpMessage(
      severity: MecpSeverity.mayday,
      codes: codes,
      freetext: free,
    );
    final limit = maxBytes < MecpMessage.maxBytes
        ? maxBytes
        : MecpMessage.maxBytes;
    // Position matters more than the note if both can't fit.
    while (m.bytes > limit && free.isNotEmpty) {
      free = free.substring(0, free.length - 1).trimRight();
      m = MecpMessage(
        severity: MecpSeverity.mayday,
        codes: codes,
        freetext: free,
      );
    }
    return m.encode();
  }

  /// Sends the first beacon now and schedules the rest.
  Future<void> start() async {
    if (_active || _done || acknowledged) return;
    _active = true;
    _sub = _incoming.listen(_onMessage);
    notifyListeners();
    await _beacon();
  }

  /// Carries on after a restart: sends at once if a beacon is overdue,
  /// otherwise waits out what is left of the gap. An acknowledged beacon
  /// only comes back on screen.
  Future<void> resume() async {
    if (_active || _done || acknowledged) return;
    _active = true;
    _sub = _incoming.listen(_onMessage);
    notifyListeners();
    final last = _lastTry;
    // A saved time in the future (the clock was set back) must not turn
    // into a wait longer than one gap.
    var wait = last == null ? Duration.zero : gap - _now().difference(last);
    if (wait > gap) wait = gap;
    if (wait <= Duration.zero) {
      await _beacon();
    } else {
      _repeat = Timer(wait, () => unawaited(_beacon()));
    }
  }

  /// Sends now if the last beacon failed, for when the radio comes back.
  Future<void> retryNow() async {
    if (_active && _lastFailed && !_sending) await _beacon();
  }

  static String _sender(Message m) =>
      m.from?.native ?? m.senderName?.trim().toLowerCase() ?? '';

  bool _namesMe(String text) {
    final t = text.toLowerCase();
    for (final name in _myNames?.call() ?? const <String>[]) {
      final n = name.trim().toLowerCase();
      if (n.length >= 2 && t.contains(n)) return true;
    }
    return false;
  }

  /// Whether [m] shows that someone has seen this beacon.
  ///
  /// In a direct chat: an MECP acknowledgement, or anything a person
  /// wrote. Check-ins, "Are you OK?" requests, SOS texts, automatic
  /// replies and other MECP messages are sent without reading ours, so
  /// they don't count.
  ///
  /// On a channel: only an MECP acknowledgement, and MECP has no way to
  /// say whose beacon it answers. So while someone else's beacon has been
  /// heard on the channel within [otherBeaconWindow], an acknowledgement
  /// counts only if its text names this radio.
  @visibleForTesting
  bool isAcknowledgement(Message m) {
    // Nothing has gone out yet, so nothing can be an answer to it.
    var first = _firstSent;
    if (sent == 0 || first == null) return false;
    // The phone's clock was set back since: without this every answer
    // would look older than the beacon until the clock caught up.
    if (first.isAfter(_now())) {
      first = _firstSent = _now();
      unawaited(_persist());
    }
    // What reached us before the first beacon is not an answer to it.
    if (m.receivedAt.isBefore(first)) return false;
    // Neither are old messages a radio hands over after reconnecting.
    // They arrive now, so only the time they carry gives them away.
    final skew = _backlogSkew(m);
    if (skew != null && m.sentAt.isBefore(first.subtract(skew))) return false;
    final mecp = MecpMessage.tryParse(m.text);
    final code = mecp != null && mecp.codes.any(ackCodes.contains);
    if (conversation is DirectConversation) {
      return mecp != null ? code : !isMachineText(m.text);
    }
    if (!code) return false;
    if (_namesMe(mecp.freetext)) return true;
    final now = _now();
    _otherBeacons.removeWhere(
      (_, at) => now.difference(at) > otherBeaconWindow,
    );
    return _otherBeacons.isEmpty;
  }

  /// How far behind the first beacon [m]'s own time may lie, or null when
  /// that time says nothing: the radio has been connected for a while, so
  /// [m] has only just come in over the air, whatever its sender's clock
  /// says.
  Duration? _backlogSkew(Message m) {
    final connected = _connectedAt?.call();
    if (connected == null) return looseClockSkew;
    return m.receivedAt.difference(connected) < backlogWindow
        ? clockSkew
        : null;
  }

  void _onMessage(StoredMessage s) {
    final m = s.message;
    if (!_active || m.outgoing || m.conversation != conversation) return;
    if (conversation is ChannelConversation) {
      final mecp = MecpMessage.tryParse(m.text);
      if (mecp != null && mecp.codes.contains('B01')) {
        _otherBeacons[_sender(m)] = _now();
        unawaited(_persist());
        return;
      }
      // Their beacon was cancelled: it no longer confuses things.
      if (mecp != null && mecp.codes.contains('B03')) {
        if (_otherBeacons.remove(_sender(m)) != null) unawaited(_persist());
        return;
      }
    }
    if (_sending && _firstSent == null) {
      _held.add(m);
      return;
    }
    if (!isAcknowledgement(m)) return;
    unawaited(_acknowledge(m));
  }

  Future<void> _acknowledge(Message m) async {
    var who = m.senderName ?? m.from?.short ?? '';
    try {
      who = await _nameOf?.call(m) ?? who;
    } on Object catch (e) {
      debugPrint('beacon name: $e');
    }
    if (!_active) return;
    acknowledgedBy = who;
    _active = false;
    _repeat?.cancel();
    unawaited(_sub?.cancel());
    await _persist();
    notifyListeners();
  }

  Future<void> _beacon() async {
    if (!_active || _sending) return;
    _sending = true;
    _repeat?.cancel();
    try {
      final text = textFor(await _position());
      // Taken before the send, not after: a quick answer can come in
      // while the send is still finishing.
      final started = _now();
      await _send(text);
      sent++;
      _firstSent ??= started;
      _lastFailed = false;
    } on Object catch (e) {
      failed++;
      _lastFailed = true;
      debugPrint('beacon: $e');
    }
    _sending = false;
    final held = List.of(_held);
    _held.clear();
    if (!_lastFailed) {
      for (final m in held) {
        if (_active && isAcknowledgement(m)) {
          unawaited(_acknowledge(m));
          break;
        }
      }
    }
    _lastTry = _now();
    if (!_active) return;
    _repeat = Timer(gap, () => unawaited(_beacon()));
    await _persist();
    if (_active) notifyListeners();
  }

  /// Shows a beacon the duress PIN started.
  void reveal() {
    if (!hidden) return;
    hidden = false;
    unawaited(_persist());
    notifyListeners();
  }

  /// Stops the timers without forgetting the beacon, for when the app is
  /// closing: it carries on the next time the app opens.
  void pause() {
    _active = false;
    _repeat?.cancel();
    unawaited(_sub?.cancel());
  }

  /// Stops the beacon for good, or dismisses an acknowledged one. With
  /// [imOk], also tells the mesh to stand down (MECP B03).
  Future<void> stop({bool imOk = false}) async {
    if (_done) return;
    _done = true;
    _active = false;
    _repeat?.cancel();
    unawaited(_sub?.cancel());
    await _persist();
    notifyListeners();
    if (!imOk) return;
    try {
      await _send(
        MecpMessage(
          severity: MecpSeverity.routine,
          codes: const ['B03'],
        ).encode(),
      );
    } on Object catch (e) {
      debugPrint('beacon cancel: $e');
    }
  }

  @override
  void dispose() {
    _repeat?.cancel();
    unawaited(_sub?.cancel());
    super.dispose();
  }
}
