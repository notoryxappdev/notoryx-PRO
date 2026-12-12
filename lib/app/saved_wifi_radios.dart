import 'dart:convert';

import '../radio/radio_link.dart';
import '../store/mesh_store.dart';
import 'radio_target.dart';

/// Wi-Fi radios the person connected to, so they can be reconnected when
/// the app opens again.
///
/// A radio is remembered when the person connects to it and forgotten when
/// they tap Disconnect. Closing the app does not forget it. Kept as JSON in
/// a preference, so no database change is needed.
class SavedWifiRadios {
  SavedWifiRadios(this.store);

  final MeshStore store;

  /// Preference holding the saved radios.
  static const listPref = 'wifi.saved_v1';

  /// Preference for reconnecting at start-up: on unless 'off'.
  static const autoPref = 'wifi.autoReconnect';

  /// Whether saved radios reconnect when the app opens.
  Future<bool> autoReconnect() async =>
      await store.preference(autoPref) != 'off';

  /// Turns reconnecting at start-up on or off.
  Future<void> setAutoReconnect(bool on) =>
      store.setPreference(autoPref, on ? 'on' : 'off');

  /// Whether reconnecting at start-up is on, as it changes.
  Stream<bool> watchAutoReconnect() =>
      store.watchPreference(autoPref).map((v) => v != 'off');

  /// The saved radios, oldest first. Unreadable entries are skipped.
  Future<List<TcpTarget>> all() async {
    final raw = await store.preference(listPref);
    if (raw == null || raw.isEmpty) return const [];
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return const [];
    }
    if (decoded is! List) return const [];
    return [for (final e in decoded) ?_fromJson(e)];
  }

  /// Remembers [target], keeping one entry per address.
  Future<void> remember(TcpTarget target) async {
    final list = [
      for (final t in await all())
        if (t.address != target.address) t,
      target,
    ];
    await _save(list);
  }

  /// Forgets [target].
  Future<void> forget(TcpTarget target) async {
    final list = await all();
    final kept = [
      for (final t in list)
        if (t.address != target.address) t,
    ];
    if (kept.length != list.length) await _save(kept);
  }

  Future<void> _save(List<TcpTarget> list) => store.setPreference(
    listPref,
    jsonEncode([
      for (final t in list)
        {'host': t.host, 'port': ?t.port, 'protocol': t.protocol.name},
    ]),
  );

  static TcpTarget? _fromJson(Object? e) {
    if (e is! Map) return null;
    final host = e['host'];
    final port = e['port'];
    final protocol = RadioProtocol.values
        .where((p) => p.name == e['protocol'])
        .firstOrNull;
    if (host is! String || host.isEmpty || protocol == null) return null;
    if (port != null && (port is! int || port < 1 || port > 65535)) {
      return null;
    }
    return TcpTarget(host: host, port: port as int?, protocol: protocol);
  }
}
