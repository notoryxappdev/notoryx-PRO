/// The check-in text the NOTORYX apps share, so each can read the others.
///
/// A check-in is an ordinary message:
/// `[NOTORYX Check-in] <label> | <YYYY-MM-DD HH:MM> UTC`, then optional
/// ` | Pos <lat>,<lon>` and ` | Battery <n>%` parts. The label is never
/// translated: recipients see these words whatever language the sender uses.
library;

import 'dart:convert';

/// Opens every check-in.
const checkInTag = '[NOTORYX Check-in]';

/// Opens every SOS and all clear sent as plain text.
const sosTag = '[NOTORYX SOS]';

/// Tags from before the apps were renamed; still read, never sent.
const _oldCheckInTag = '[Bastion Check-in]';
const _oldSosTag = '[Bastion SOS]';

/// The label of an "Are you OK?" request.
const checkInRequestLabel = 'Are you OK?';

/// The one tap statuses, with the words sent for each.
enum CheckInStatus {
  ok("I'm OK"),
  needHelp('Need help'),
  pickMeUp('Pick me up'),
  atCamp('At camp'),
  delayed('Delayed'),
  headingBack('Heading back');

  const CheckInStatus(this.label);

  /// The words on the air.
  final String label;

  /// The status for [label], whatever its capitals.
  static CheckInStatus? fromLabel(String label) {
    final want = label.trim().toLowerCase();
    for (final s in values) {
      if (s.label.toLowerCase() == want) return s;
    }
    return null;
  }

  /// Whether the sender is asking for something.
  bool get needsAction => this == needHelp || this == pickMeUp;
}

String _stamp(DateTime at) =>
    at.toUtc().toIso8601String().substring(0, 16).replaceFirst('T', ' ');

bool _usable((double, double)? p) =>
    p != null &&
    p.$1.isFinite &&
    p.$2.isFinite &&
    p.$1.abs() <= 90 &&
    p.$2.abs() <= 180 &&
    (p.$1.abs() > 0.000001 || p.$2.abs() > 0.000001);

/// [head] with the position and battery added, leaving out whichever
/// doesn't fit in [maxBytes]. The battery goes first: position matters more.
String _withExtras(
  String head, {
  required int maxBytes,
  (double, double)? position,
  int? battery,
  bool sayNoPosition = false,
}) {
  final pos = _usable(position)
      ? ' | Pos ${position!.$1.toStringAsFixed(5)},'
            '${position.$2.toStringAsFixed(5)}'
      : sayNoPosition
      ? ' | No position'
      : '';
  // 101 means external power, not a level.
  final bat = battery != null && battery >= 0 && battery <= 100
      ? ' | Battery $battery%'
      : '';
  for (final text in ['$head$pos$bat', '$head$pos', head]) {
    if (utf8.encode(text).length <= maxBytes) return text;
  }
  return head;
}

/// One check-in, as sent or as read.
final class CheckIn {
  const CheckIn({required this.label, this.at, this.position, this.battery});

  /// The words after the tag, as sent.
  final String label;

  /// The sender's clock, to the minute; null when it couldn't be read.
  final DateTime? at;
  final (double, double)? position;
  final int? battery;

  /// The status, or null for a label this app doesn't know.
  CheckInStatus? get status => CheckInStatus.fromLabel(label);

  /// Whether this asks the reader to check in.
  bool get isRequest =>
      label.trim().toLowerCase() == checkInRequestLabel.toLowerCase();

  static final _time = RegExp(r'^(\d{4}-\d\d-\d\d) (\d\d:\d\d) UTC$');
  static final _pos = RegExp(
    r'^(?:Pos|Radio advert) (-?\d{1,2}(?:\.\d+)?),(-?\d{1,3}(?:\.\d+)?)',
  );
  static final _battery = RegExp(r'^Battery (\d{1,3})%$');

  /// Reads [text]; null unless it is a check-in.
  static CheckIn? tryParse(String text) {
    final t = text.trimLeft();
    final tag = t.startsWith(checkInTag)
        ? checkInTag
        : t.startsWith(_oldCheckInTag)
        ? _oldCheckInTag
        : null;
    if (tag == null) return null;
    final parts = [
      for (final p in t.substring(tag.length).split(' | ')) p.trim(),
    ];
    if (parts.first.isEmpty) return null;
    DateTime? at;
    (double, double)? position;
    int? battery;
    for (final p in parts.skip(1)) {
      if (_time.firstMatch(p) case final m?) {
        at = DateTime.tryParse('${m[1]}T${m[2]}:00Z');
      } else if (_pos.firstMatch(p) case final m?) {
        final found = (double.parse(m[1]!), double.parse(m[2]!));
        if (_usable(found)) position = found;
      } else if (_battery.firstMatch(p) case final m?) {
        final n = int.parse(m[1]!);
        if (n <= 100) battery = n;
      }
    }
    return CheckIn(
      label: parts.first,
      at: at,
      position: position,
      battery: battery,
    );
  }

  /// The text to send for [label] at [at], fitted to [maxBytes].
  static String encode(
    String label,
    DateTime at, {
    required int maxBytes,
    (double, double)? position,
    int? battery,
  }) => _withExtras(
    '$checkInTag $label | ${_stamp(at)} UTC',
    maxBytes: maxBytes,
    position: position,
    battery: battery,
  );

  /// The text of an "Are you OK?" request.
  static String request(DateTime at) =>
      '$checkInTag $checkInRequestLabel | ${_stamp(at)} UTC';
}

/// Whether [text] is a plain text SOS or all clear from a NOTORYX app.
bool isSosText(String text) {
  final t = text.trimLeft();
  return t.startsWith(sosTag) || t.startsWith(_oldSosTag);
}

/// Whether an app wrote [text] without a person reading anything first:
/// a check-in or a request for one, an SOS, or an automatic reply. Such a
/// message says nothing about whether its sender has seen ours.
bool isMachineText(String text) {
  final t = text.trimLeft();
  return CheckIn.tryParse(t) != null ||
      isSosText(t) ||
      t.toLowerCase().startsWith('[auto]');
}

/// A plain text SOS. It always says whether a position is included,
/// because that is what responders need first.
String sosText(
  DateTime at, {
  required int maxBytes,
  (double, double)? position,
  int? battery,
}) => _withExtras(
  '$sosTag Need help | ${_stamp(at)} UTC',
  maxBytes: maxBytes,
  position: position,
  battery: battery,
  sayNoPosition: true,
);
