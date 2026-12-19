import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart';
import 'package:local_auth/local_auth.dart';

import '../mesh/model.dart';
import '../store/mesh_store.dart';

/// How an unlock attempt ended.
enum UnlockResult {
  unlocked,
  failed,

  /// The phone no longer has any screen lock, so there is nothing to check.
  unavailable,
}

/// The phone's own fingerprint, face or passcode check.
abstract interface class DeviceAuth {
  /// Whether this device has a screen lock the app can use.
  Future<bool> available();

  /// Asks the person, saying [reason].
  Future<UnlockResult> unlock(String reason);
}

/// [DeviceAuth] through the system. The phone's passcode is accepted as
/// well as biometrics, so a failed fingerprint reader can't lock anyone out.
class SystemDeviceAuth implements DeviceAuth {
  final _auth = LocalAuthentication();

  @override
  Future<bool> available() async {
    try {
      return await _auth.isDeviceSupported();
    } on Object catch (e) {
      debugPrint('lock: $e');
      return false;
    }
  }

  @override
  Future<UnlockResult> unlock(String reason) async {
    try {
      final ok = await _auth.authenticate(
        localizedReason: reason,
        sensitiveTransaction: false,
        persistAcrossBackgrounding: true,
      );
      return ok ? UnlockResult.unlocked : UnlockResult.failed;
    } on LocalAuthException catch (e) {
      debugPrint('lock: ${e.code}');
      return switch (e.code) {
        LocalAuthExceptionCode.noCredentialsSet ||
        LocalAuthExceptionCode.noBiometricHardware => UnlockResult.unavailable,
        _ => UnlockResult.failed,
      };
    }
  }
}

/// The saved lock settings.
@immutable
class LockSettings {
  const LockSettings({this.on = false, this.graceSeconds = 60});

  static const prefName = 'lock';

  final bool on;

  /// How long the app can be away before it locks again. The default
  /// leaves room for the share sheet and file picker.
  final int graceSeconds;

  String encode() => '${on ? 'on' : 'off'};$graceSeconds';

  static LockSettings decode(String? saved) {
    final p = (saved ?? '').split(';');
    return LockSettings(
      on: p.first == 'on',
      graceSeconds: p.length > 1 ? int.tryParse(p[1]) ?? 60 : 60,
    );
  }

  Future<void> save(MeshStore store) => store.setPreference(prefName, encode());

  static Future<LockSettings> load(MeshStore store) async =>
      decode(await store.preference(prefName));
}

/// What a typed PIN turned out to be.
enum PinMatch {
  none,

  /// The person's own PIN.
  real,

  /// The duress PIN: unlock as usual and quietly raise the alarm.
  duress,
}

/// The app's own PIN and the optional duress PIN, kept only as stretched
/// hashes. Both use one salt, so checking a PIN costs the same whichever
/// it matches.
@immutable
class AppPins {
  const AppPins({
    required this.salt,
    required this.real,
    this.duress,
    this.iterations = defaultIterations,
    this.quiet = false,
  });

  static const prefName = 'lock.pins';

  /// How hard a PIN is stretched: slow enough to hinder guessing from a
  /// copied database, quick enough to unlock without a wait.
  static const defaultIterations = 40000;

  static const minLength = 4;
  static const maxLength = 8;

  final String salt;
  final String real;
  final String? duress;
  final int iterations;

  /// Whether the duress PIN opens the app without raising the alarm.
  ///
  /// Set when a new PIN took the duress PIN's place after the PINs had been
  /// set aside (see [setAside]). Whoever set it may be the person the app
  /// belongs to, not knowing their own PIN was kept: an alarm on every
  /// unlock, hidden from them, would cry wolf to their contacts. Setting a
  /// duress PIN on the duress screen clears it.
  final bool quiet;

  /// Whether [pin] can be used: 4 to 8 digits.
  static bool valid(String pin) =>
      RegExp('^\\d{$minLength,$maxLength}\$').hasMatch(pin);

  /// From this many rounds up the stretching runs on another isolate, so
  /// the screen doesn't freeze while a PIN is checked.
  static const isolateFrom = 10000;

  static Future<String> _hash(String pin, String salt, int iterations) =>
      iterations >= isolateFrom
      ? Isolate.run(() => _stretch(pin, salt, iterations))
      : _stretch(pin, salt, iterations);

  static Future<String> _stretch(
    String pin,
    String salt,
    int iterations,
  ) async {
    final kdf = DartPbkdf2(
      macAlgorithm: DartHmac.sha256(),
      iterations: iterations,
      bits: 256,
    );
    final key = await kdf.deriveKeyFromPassword(
      password: pin,
      nonce: base64Decode(salt),
    );
    return base64Encode(await key.extractBytes());
  }

  /// New PINs with only [pin] set.
  static Future<AppPins> create(
    String pin, {
    Random? random,
    int iterations = defaultIterations,
  }) async {
    final r = random ?? Random.secure();
    final salt = base64Encode(List<int>.generate(16, (_) => r.nextInt(256)));
    return AppPins(
      salt: salt,
      real: await _hash(pin, salt, iterations),
      iterations: iterations,
    );
  }

  /// These PINs with the duress PIN set to [pin], or removed when null.
  Future<AppPins> withDuress(String? pin, {bool quiet = false}) async =>
      AppPins(
        salt: salt,
        real: real,
        duress: pin == null ? null : await _hash(pin, salt, iterations),
        iterations: iterations,
        quiet: pin != null && quiet,
      );

  /// These PINs with the person's own PIN changed to [pin], keeping the
  /// duress PIN. Null when [pin] is the duress PIN: the two must differ.
  Future<AppPins?> withReal(String pin) async {
    final h = await _hash(pin, salt, iterations);
    if (h == duress) return null;
    return AppPins(
      salt: salt,
      real: h,
      duress: duress,
      iterations: iterations,
      quiet: quiet,
    );
  }

  /// What [pin] is.
  Future<PinMatch> check(String pin) async {
    if (!valid(pin)) return PinMatch.none;
    final h = await _hash(pin, salt, iterations);
    if (h == real) return PinMatch.real;
    if (h == duress) return PinMatch.duress;
    return PinMatch.none;
  }

  String encode() => jsonEncode({
    'salt': salt,
    'real': real,
    'duress': ?duress,
    'n': iterations,
    if (quiet) 'q': true,
  });

  static AppPins? decode(String? saved) {
    if (saved == null || saved.isEmpty) return null;
    try {
      final j = jsonDecode(saved);
      if (j is! Map<String, Object?>) return null;
      final salt = j['salt'];
      final real = j['real'];
      final duress = j['duress'];
      final n = j['n'];
      if (salt is! String || real is! String || n is! int) return null;
      return AppPins(
        salt: salt,
        real: real,
        duress: duress is String ? duress : null,
        iterations: n,
        quiet: duress is String && j['q'] == true,
      );
    } on FormatException {
      return null;
    }
  }

  Future<void> save(MeshStore store) => store.setPreference(prefName, encode());

  /// Removes both PINs, and any set aside by [setAside].
  static Future<void> clear(MeshStore store) async {
    await store.setPreference(prefName, '');
    await store.setPreference(asidePrefName, '');
  }

  /// Where [setAside] keeps the PINs.
  static const asidePrefName = 'lock.pins.aside';

  /// For "Remove PIN" by someone who got in with the duress PIN: the app
  /// stops asking for a PIN, as they expect, but the PINs are kept, so the
  /// person's own PIN can still be typed later to bring a hidden beacon
  /// into view. See [loadAside].
  Future<void> setAside(MeshStore store) async {
    await store.setPreference(asidePrefName, encode());
    await store.setPreference(prefName, '');
  }

  /// PINs set aside by [setAside], if any.
  static Future<AppPins?> loadAside(MeshStore store) async =>
      decode(await store.preference(asidePrefName));

  /// Puts these PINs back in use after [setAside].
  Future<void> restore(MeshStore store) async {
    await save(store);
    await store.setPreference(asidePrefName, '');
  }

  static Future<AppPins?> load(MeshStore store) async =>
      decode(await store.preference(prefName));
}

/// Slows down PIN guessing: after [free] wrong PINs each further one adds
/// a wait, 30 seconds doubling up to 15 minutes. It is saved, so restarting
/// the app doesn't reset it.
///
/// A right PIN does not clear the count; only [forget] without a wrong PIN
/// does. With the count kept for a day, guessing settles at one PIN every
/// 15 minutes: about a hundred a day. That way the duress PIN can't be used to win unlimited guesses at
/// the real one, and nothing differs between the two PINs.
@immutable
class PinThrottle {
  const PinThrottle({this.fails = 0, this.until, this.last});

  static const prefName = 'lock.tries';

  /// Wrong PINs allowed before any wait.
  static const free = 5;

  static const longest = Duration(minutes: 15);

  /// The count starts again after this long without a wrong PIN.
  ///
  /// Much longer than [longest]: were the two the same, the count would
  /// start again right after the longest wait and every wait would buy
  /// five free guesses.
  static const forget = Duration(hours: 24);

  /// Wrong PINs counted.
  final int fails;

  /// No PIN is checked before this.
  final DateTime? until;

  /// When the last wrong PIN was typed.
  final DateTime? last;

  /// The wait after [fails] wrong PINs.
  static Duration delayAfter(int fails) {
    if (fails < free) return Duration.zero;
    var d = const Duration(seconds: 30);
    for (var i = free; i < fails && d < longest; i++) {
      d *= 2;
    }
    return d > longest ? longest : d;
  }

  /// How long is left to wait at [now]; zero when a PIN may be tried.
  ///
  /// Never more than the wait [fails] calls for. If the clock was moved
  /// back after the wait was saved, [until] can lie days ahead; without
  /// this cap even the right PIN would be refused until then.
  Duration left(DateTime now) {
    final u = until;
    if (u == null || !u.isAfter(now)) return Duration.zero;
    final d = u.difference(now);
    final most = delayAfter(fails);
    return d > most ? most : d;
  }

  /// This count at [now], started over if it is old enough to [forget].
  PinThrottle at(DateTime now) {
    if (fails == 0) return this;
    // Counts saved before [last] existed carry only [until]; with neither
    // there is nothing to measure from, and the count starts again.
    final l = last ?? until;
    if (l == null) return const PinThrottle();
    // A last time in the future means the clock moved back: keep counting.
    if (now.isBefore(l) || now.difference(l) < forget) return this;
    return const PinThrottle();
  }

  /// After one more wrong PIN at [now].
  PinThrottle failed(DateTime now) {
    final n = fails + 1;
    final d = delayAfter(n);
    return PinThrottle(
      fails: n,
      until: d == Duration.zero ? null : now.add(d),
      last: now,
    );
  }

  String encode() => jsonEncode({
    'n': fails,
    'until': ?until?.toUtc().toIso8601String(),
    'last': ?last?.toUtc().toIso8601String(),
  });

  static PinThrottle decode(String? saved) {
    if (saved == null || saved.isEmpty) return const PinThrottle();
    try {
      final j = jsonDecode(saved);
      if (j is! Map<String, Object?>) return const PinThrottle();
      final n = j['n'];
      final until = j['until'];
      final last = j['last'];
      return PinThrottle(
        fails: n is int && n > 0 ? n : 0,
        until: until is String ? DateTime.tryParse(until) : null,
        last: last is String ? DateTime.tryParse(last) : null,
      );
    } on FormatException {
      return const PinThrottle();
    }
  }

  Future<void> save(MeshStore store) => store.setPreference(prefName, encode());

  static Future<PinThrottle> load(MeshStore store) async =>
      decode(await store.preference(prefName));

  /// Checks [pin] against [pins] unless a wait is running, and keeps
  /// count. Returns the match, and the wait now in force (zero if none).
  static Future<(PinMatch, Duration)> attempt(
    MeshStore store,
    AppPins pins,
    String pin, {
    DateTime Function() now = DateTime.now,
  }) async {
    final t = (await load(store)).at(now());
    final waiting = t.left(now());
    if (waiting > Duration.zero) return (PinMatch.none, waiting);
    final match = await pins.check(pin);
    if (match != PinMatch.none) return (match, Duration.zero);
    final next = t.failed(now());
    await next.save(store);
    return (PinMatch.none, next.left(now()));
  }
}

/// What the duress PIN does.
enum DuressAction {
  /// Starts a distress beacon that repeats until acknowledged.
  beacon,

  /// Sends one message.
  message,
}

/// What the duress PIN sets off, and where.
@immutable
class DuressSettings {
  const DuressSettings({
    this.action = DuressAction.beacon,
    this.conversation,
    this.text = '',
  });

  static const prefName = 'lock.duress';

  final DuressAction action;

  /// Where the beacon or message goes; nothing is sent until one is chosen.
  final Conversation? conversation;

  /// The message for [DuressAction.message]; empty sends the standard SOS
  /// text with the radio's position.
  final String text;

  String encode() => jsonEncode({
    'action': action.name,
    'c': ?conversation?.key,
    'text': text,
  });

  static DuressSettings decode(String? saved) {
    if (saved == null || saved.isEmpty) return const DuressSettings();
    try {
      final j = jsonDecode(saved);
      if (j is! Map<String, Object?>) return const DuressSettings();
      final c = j['c'];
      final text = j['text'];
      return DuressSettings(
        action:
            DuressAction.values.asNameMap()[j['action']] ?? DuressAction.beacon,
        conversation: c is String ? Conversation.tryParse(c) : null,
        text: text is String ? text : '',
      );
    } on FormatException {
      return const DuressSettings();
    }
  }

  Future<void> save(MeshStore store) => store.setPreference(prefName, encode());

  static Future<DuressSettings> load(MeshStore store) async =>
      decode(await store.preference(prefName));
}
