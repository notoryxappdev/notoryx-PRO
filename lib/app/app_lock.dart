import 'dart:convert';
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

  /// Whether [pin] can be used: 4 to 8 digits.
  static bool valid(String pin) =>
      RegExp('^\\d{$minLength,$maxLength}\$').hasMatch(pin);

  static Future<String> _hash(String pin, String salt, int iterations) async {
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
  Future<AppPins> withDuress(String? pin) async => AppPins(
    salt: salt,
    real: real,
    duress: pin == null ? null : await _hash(pin, salt, iterations),
    iterations: iterations,
  );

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
      );
    } on FormatException {
      return null;
    }
  }

  Future<void> save(MeshStore store) => store.setPreference(prefName, encode());

  /// Removes both PINs.
  static Future<void> clear(MeshStore store) =>
      store.setPreference(prefName, '');

  static Future<AppPins?> load(MeshStore store) async =>
      decode(await store.preference(prefName));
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
