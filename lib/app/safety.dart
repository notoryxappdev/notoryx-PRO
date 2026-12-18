import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../mesh/check_in.dart';
import '../mesh/model.dart';
import '../store/mesh_store.dart';
import 'message_alerts.dart';

/// Who gets check-ins, and when to warn.
@immutable
class TripPlan {
  const TripPlan({
    this.members = const [],
    this.active = false,
    this.startedAt,
    this.reminderMinutes = 0,
    this.overdueMinutes = 60,
  });

  /// Most trip contacts: each check-in is one message per contact.
  static const maxMembers = 6;

  /// Reminder choices in minutes; 0 is off.
  static const reminderChoices = [0, 30, 60, 120, 240];

  /// Overdue choices in minutes; 0 is off.
  static const overdueChoices = [0, 30, 60, 120, 240, 480];

  /// The trip contacts, on either mesh.
  final List<DirectConversation> members;
  final bool active;
  final DateTime? startedAt;

  /// Remind me this long after my last check-in; 0 is off.
  final int reminderMinutes;

  /// Warn when a trip contact is silent this long; 0 is off.
  final int overdueMinutes;

  TripPlan copyWith({
    List<DirectConversation>? members,
    bool? active,
    DateTime? startedAt,
    bool clearStartedAt = false,
    int? reminderMinutes,
    int? overdueMinutes,
  }) => TripPlan(
    members: members ?? this.members,
    active: active ?? this.active,
    startedAt: clearStartedAt ? null : startedAt ?? this.startedAt,
    reminderMinutes: reminderMinutes ?? this.reminderMinutes,
    overdueMinutes: overdueMinutes ?? this.overdueMinutes,
  );

  Map<String, Object?> toJson() => {
    'members': [for (final m in members) m.key],
    'active': active,
    'started': startedAt?.toUtc().toIso8601String(),
    'reminder': reminderMinutes,
    'overdue': overdueMinutes,
  };

  static TripPlan fromJson(Object? j) {
    if (j is! Map<String, Object?>) return const TripPlan();
    final members = <DirectConversation>[];
    for (final k in j['members'] as List<Object?>? ?? const []) {
      final c = k is String ? Conversation.tryParse(k) : null;
      if (c is DirectConversation && !members.contains(c)) members.add(c);
    }
    final started = j['started'];
    final reminder = j['reminder'];
    final overdue = j['overdue'];
    final at = started is String ? DateTime.tryParse(started) : null;
    return TripPlan(
      members: members.take(maxMembers).toList(),
      active: j['active'] == true && at != null,
      startedAt: at,
      reminderMinutes: reminderChoices.contains(reminder)
          ? reminder! as int
          : 0,
      overdueMinutes: overdueChoices.contains(overdue) ? overdue! as int : 60,
    );
  }
}

/// The last sign of life from a trip contact.
@immutable
class Heard {
  const Heard(this.at, [this.label]);

  /// When it arrived, by this phone's clock.
  final DateTime at;

  /// The check-in label, or null when it was an ordinary message.
  final String? label;
}

/// A check-in or request this app sent, and which contacts it went to.
@immutable
class Sending {
  const Sending({required this.label, required this.at, required this.sent});

  final String label;
  final DateTime at;

  /// Conversation key to whether the radio took the message.
  final Map<String, bool> sent;

  int get reached => sent.values.where((ok) => ok).length;

  Map<String, Object?> toJson() => {
    'label': label,
    'at': at.toUtc().toIso8601String(),
    'sent': sent,
  };

  static Sending? fromJson(Object? j) {
    if (j is! Map<String, Object?>) return null;
    final label = j['label'];
    final at = j['at'];
    final sent = j['sent'];
    final time = at is String ? DateTime.tryParse(at) : null;
    if (label is! String || time == null || sent is! Map<String, Object?>) {
      return null;
    }
    return Sending(
      label: label,
      at: time,
      sent: {for (final e in sent.entries) e.key: e.value == true},
    );
  }
}

/// The words for notifications, set by the screen in the app's language.
class SafetyTexts {
  const SafetyTexts({
    required this.reminderTitle,
    required this.reminderBody,
    required this.overdueTitle,
    required this.overdueBody,
    required this.requestTitle,
    required this.requestBody,
  });

  final String reminderTitle;
  final String reminderBody;
  final String Function(String name) overdueTitle;
  final String Function(int minutes) overdueBody;
  final String Function(String name) requestTitle;
  final String requestBody;
}

/// What a check-in can say about this radio.
typedef RadioStatus = ({
  (double, double)? position,
  int? battery,
  int maxBytes,
});

/// Trip contacts, one tap check-ins, the "Are you OK?" sweep, reminders
/// and overdue alerts, on both meshes.
///
/// Alerts are notifications on this phone. Only check-ins and requests are
/// transmitted, and only when the person taps.
class SafetyService extends ChangeNotifier {
  SafetyService({
    required this.store,
    required Future<bool> Function(Conversation, String) send,
    required Future<RadioStatus?> Function(Conversation) status,
    Notifier? notifier,
    DateTime Function()? now,
  }) : _send = send,
       _status = status,
       _notifier = notifier,
       _now = now ?? DateTime.now;

  /// Preference everything is saved under.
  static const prefName = 'safety';

  final MeshStore store;
  final Future<bool> Function(Conversation, String) _send;
  final Future<RadioStatus?> Function(Conversation) _status;
  final Notifier? _notifier;
  final DateTime Function() _now;

  /// Notification words; nothing is shown until the screen sets them.
  SafetyTexts? texts;

  TripPlan get plan => _plan;
  TripPlan _plan = const TripPlan();

  /// The last sign of life from each trip contact, by conversation key.
  Map<String, Heard> get heard => Map.unmodifiable(_heard);
  final Map<String, Heard> _heard = {};

  /// My last check-in.
  Sending? get lastCheckIn => _lastCheckIn;
  Sending? _lastCheckIn;

  /// The last "Are you OK?" I sent.
  Sending? get sweep => _sweep;
  Sending? _sweep;

  /// Contacts who asked whether I'm OK and haven't had a check-in since,
  /// by conversation key.
  Map<String, DateTime> get asked => Map.unmodifiable(_asked);
  final Map<String, DateTime> _asked = {};

  bool _reminded = false;
  final Set<String> _overdueAlerted = {};
  StreamSubscription<StoredMessage>? _sub;
  Timer? _timer;
  bool _loaded = false;

  /// Reads what was saved.
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final j = jsonDecode(await store.preference(prefName) ?? '{}');
      if (j is Map<String, Object?>) {
        _plan = TripPlan.fromJson(j['plan']);
        _lastCheckIn = Sending.fromJson(j['checkIn']);
        _sweep = Sending.fromJson(j['sweep']);
        final heard = j['heard'];
        if (heard is Map<String, Object?>) {
          for (final MapEntry(:key, :value) in heard.entries) {
            if (value is! Map<String, Object?>) continue;
            final at = value['at'];
            final time = at is String ? DateTime.tryParse(at) : null;
            final label = value['label'];
            if (time != null) {
              _heard[key] = Heard(time, label is String ? label : null);
            }
          }
        }
        final asked = j['asked'];
        if (asked is Map<String, Object?>) {
          for (final MapEntry(:key, :value) in asked.entries) {
            final time = value is String ? DateTime.tryParse(value) : null;
            if (time != null) _asked[key] = time;
          }
        }
        // Alerts already shown stay shown across a restart, so reopening
        // the app doesn't repeat every one of them.
        _reminded = j['reminded'] == true;
        final alerted = j['alerted'];
        if (alerted is List<Object?>) {
          _overdueAlerted.addAll(alerted.whereType<String>());
        }
      }
    } on FormatException catch (e) {
      debugPrint('safety: $e');
    }
    notifyListeners();
  }

  Future<void> _saveAll() => store.setPreference(
    prefName,
    jsonEncode({
      'plan': _plan.toJson(),
      'checkIn': _lastCheckIn?.toJson(),
      'sweep': _sweep?.toJson(),
      'heard': {
        for (final e in _heard.entries)
          e.key: {
            'at': e.value.at.toUtc().toIso8601String(),
            'label': e.value.label,
          },
      },
      'asked': {
        for (final e in _asked.entries)
          e.key: e.value.toUtc().toIso8601String(),
      },
      if (_reminded) 'reminded': true,
      if (_overdueAlerted.isNotEmpty) 'alerted': _overdueAlerted.toList(),
    }),
  );

  /// Starts listening for check-ins and checking the clock.
  Future<void> start() async {
    await load();
    _sub ??= store.incoming.listen(_onMessage);
    _timer ??= Timer.periodic(
      const Duration(seconds: 30),
      (_) => unawaited(tick()),
    );
  }

  /// Stops listening.
  void stop() {
    unawaited(_sub?.cancel());
    _sub = null;
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _setPlan(TripPlan plan) async {
    _plan = plan;
    notifyListeners();
    await _saveAll();
  }

  /// Adds a trip contact; false when the trip is full.
  Future<bool> addMember(DirectConversation c) async {
    if (_plan.members.contains(c)) return true;
    if (_plan.members.length >= TripPlan.maxMembers) return false;
    await _setPlan(_plan.copyWith(members: [..._plan.members, c]));
    return true;
  }

  Future<void> removeMember(DirectConversation c) async {
    _heard.remove(c.key);
    _overdueAlerted.remove(c.key);
    await _setPlan(
      _plan.copyWith(
        members: [
          for (final m in _plan.members)
            if (m != c) m,
        ],
      ),
    );
  }

  Future<void> setReminder(int minutes) =>
      _setPlan(_plan.copyWith(reminderMinutes: minutes));

  Future<void> setOverdue(int minutes) =>
      _setPlan(_plan.copyWith(overdueMinutes: minutes));

  /// Starts the trip: from now on silence counts.
  Future<void> startTrip() {
    _reminded = false;
    _overdueAlerted.clear();
    return _setPlan(_plan.copyWith(active: true, startedAt: _now()));
  }

  Future<void> stopTrip() =>
      _setPlan(_plan.copyWith(active: false, clearStartedAt: true));

  Future<Sending> _sendToAll(String label, {required bool request}) async {
    final at = _now();
    final sent = <String, bool>{};
    for (final c in _plan.members) {
      var ok = false;
      try {
        final s = await _status(c);
        if (s != null) {
          ok = await _send(
            c,
            request
                ? CheckIn.request(at)
                : CheckIn.encode(
                    label,
                    at,
                    maxBytes: s.maxBytes,
                    position: s.position,
                    battery: s.battery,
                  ),
          );
        }
      } on Object catch (e) {
        debugPrint('safety send: $e');
      }
      sent[c.key] = ok;
    }
    return Sending(label: label, at: at, sent: sent);
  }

  /// Sends [status] to every trip contact as a direct message.
  Future<Sending> checkIn(CheckInStatus status) async {
    final done = await _sendToAll(status.label, request: false);
    _lastCheckIn = done;
    if (done.reached > 0) {
      _reminded = false;
      _asked.clear();
    }
    notifyListeners();
    await _saveAll();
    return done;
  }

  /// Asks every trip contact "Are you OK?". [answers] then shows who has
  /// been heard from since.
  Future<Sending> askAll() async {
    final done = await _sendToAll(checkInRequestLabel, request: true);
    _sweep = done;
    notifyListeners();
    await _saveAll();
    return done;
  }

  /// Forgets the last sweep.
  Future<void> clearSweep() async {
    _sweep = null;
    notifyListeners();
    await _saveAll();
  }

  /// For the last sweep: what each trip contact said since, or null for
  /// the ones who haven't answered.
  Map<DirectConversation, Heard?> get answers {
    final s = _sweep;
    if (s == null) return const {};
    return {
      for (final m in _plan.members)
        if (s.sent.containsKey(m.key))
          m: switch (_heard[m.key]) {
            final h? when !h.at.isBefore(s.at) => h,
            _ => null,
          },
    };
  }

  /// Trip contacts silent for longer than the plan allows. Time before the
  /// trip started doesn't count, so nobody is overdue at once.
  List<DirectConversation> get overdue {
    final started = _plan.startedAt;
    if (!_plan.active || started == null || _plan.overdueMinutes == 0) {
      return const [];
    }
    final now = _now();
    final limit = Duration(minutes: _plan.overdueMinutes);
    return [
      for (final m in _plan.members)
        if (now.difference(switch (_heard[m.key]?.at) {
              final at? when at.isAfter(started) => at,
              _ => started,
            }) >=
            limit)
          m,
    ];
  }

  void _onMessage(StoredMessage s) {
    final m = s.message;
    final c = m.conversation;
    if (m.outgoing || c is! DirectConversation) return;
    final checkIn = CheckIn.tryParse(m.text);
    var changed = false;
    if (_plan.members.contains(c)) {
      _heard[c.key] = Heard(
        m.receivedAt,
        checkIn != null && !checkIn.isRequest ? checkIn.label : null,
      );
      _overdueAlerted.remove(c.key);
      changed = true;
    }
    if (checkIn != null && checkIn.isRequest) {
      _asked[c.key] = m.receivedAt;
      changed = true;
      unawaited(_alertRequest(c));
    }
    if (!changed) return;
    notifyListeners();
    unawaited(_saveAll());
  }

  int _id(String kind, String key) =>
      0x31000000 | ('$kind:$key'.hashCode & 0xffffff);

  Future<void> _alertRequest(DirectConversation c) async {
    final t = texts;
    if (t == null) return;
    await _notifier?.show(
      id: _id('ask', c.key),
      title: t.requestTitle(await store.conversationTitle(c)),
      body: t.requestBody,
      payload: c.key,
    );
  }

  /// Shows the reminder and overdue alerts that have fallen due.
  @visibleForTesting
  Future<void> tick() async {
    final t = texts;
    final started = _plan.startedAt;
    if (!_plan.active || started == null) return;
    final now = _now();
    var remindedNow = false;
    if (_plan.reminderMinutes > 0 && !_reminded) {
      final mine = _lastCheckIn?.at;
      final since = mine != null && mine.isAfter(started) ? mine : started;
      if (now.difference(since) >= Duration(minutes: _plan.reminderMinutes)) {
        _reminded = true;
        remindedNow = true;
        if (t != null) {
          await _notifier?.show(
            id: _id('remind', ''),
            title: t.reminderTitle,
            body: t.reminderBody,
            payload: 'safety',
          );
        }
      }
    }
    final late = overdue;
    var changed = false;
    for (final c in late) {
      if (!_overdueAlerted.add(c.key)) continue;
      changed = true;
      if (t != null) {
        await _notifier?.show(
          id: _id('overdue', c.key),
          title: t.overdueTitle(await store.conversationTitle(c)),
          body: t.overdueBody(_plan.overdueMinutes),
          payload: c.key,
        );
      }
    }
    if (changed || remindedNow) await _saveAll();
    if (changed || late.isNotEmpty) notifyListeners();
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}
