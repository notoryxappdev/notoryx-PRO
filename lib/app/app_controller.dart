import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../mesh/channel_links.dart';
import '../mesh/model.dart';
import '../radio/radio.dart';
import '../store/mesh_store.dart';
import 'channel_bridge.dart';
import 'checklists.dart';
import 'coverage_mapper.dart';
import 'coverage_sources.dart';
import 'auto_responder.dart';
import 'automations.dart';
import '../mesh/node_look.dart';
import 'distress_beacon.dart';
import 'geofence_alerts.dart';
import 'hop_naming_service.dart';
import 'message_alerts.dart';
import 'message_scheduler.dart';
import 'sentinel.dart';
import 'timeline.dart';
import 'mqtt_feed.dart';
import 'network_stats_sharing.dart';
import 'radio_connection.dart';
import 'radio_target.dart';
import 'retry_policy.dart';
import 'saved_wifi_radios.dart';
import 'follow.dart';
import 'telemetry_alerts.dart';

/// App-wide state: the store and the connected radios: up to [maxRadios]
/// of them, from either mesh.
class AppController extends ChangeNotifier {
  AppController({
    required this.store,
    this.links = const LinkFactory(),
    ConnectionLog? log,
    this.retryDelays,
    RetryPolicy retries = const RetryPolicy(),
    Notifier? notifier,
    this.statsSender,
  }) : _retries = retries,
       log = log ?? ConnectionLog(),
       alerts = notifier == null
           ? null
           : MessageAlerts(store: store, notifier: notifier),
       geofences = notifier == null
           ? null
           : GeofenceAlerts(store: store, notifier: notifier),
       telemetryAlerts = TelemetryAlerts(store: store, notifier: notifier);

  /// Message notifications; null when there is no notifier (tests).
  final MessageAlerts? alerts;

  /// Geofence crossings; null when there is no notifier (tests).
  final GeofenceAlerts? geofences;

  /// Telemetry values past the limits the person set.
  final TelemetryAlerts telemetryAlerts;

  final MeshStore store;
  final LinkFactory links;
  final ConnectionLog log;
  final List<Duration>? retryDelays;

  /// Posts a network stats summary; tests replace it so nothing reaches
  /// the real site.
  final StatsSender? statsSender;

  /// Delivery retry settings for every connection.
  RetryPolicy get retries => _retries;
  RetryPolicy _retries;

  /// Applies the retry counts the person saved, if any.
  Future<void> loadRetries() async {
    final direct = await store.preference(RetryPolicy.prefDirect);
    final flood = await store.preference(RetryPolicy.prefFlood);
    _applyRetries(
      _retries.withAttempts(
        direct: int.tryParse(direct ?? ''),
        flood: int.tryParse(flood ?? ''),
      ),
    );
  }

  /// Saves new retry counts and applies them to every radio. Messages
  /// already being sent keep the plan they started with.
  Future<void> setRetries({int? direct, int? flood}) async {
    final next = _retries.withAttempts(direct: direct, flood: flood);
    _applyRetries(next);
    await store.setPreference(RetryPolicy.prefDirect, '${next.directAttempts}');
    await store.setPreference(RetryPolicy.prefFlood, '${next.floodAttempts}');
  }

  void _applyRetries(RetryPolicy policy) {
    _retries = policy;
    for (final c in _connections.values) {
      c.retries = policy;
    }
  }

  final Map<String, RadioConnection> _connections = {};

  /// Read-only MQTT feeds.
  late final MqttFeeds feeds = MqttFeeds(store);

  /// Following one node live for a short time.
  late final FollowTracker follow = FollowTracker(
    store: store,
    ask: (n) => switch (connectionForRadio(n.radioId)) {
      final MeshCoreConnection c
          when c.status.phase == SupervisorPhase.connected =>
        c.askPosition(n),
      _ => null,
    },
  );

  /// Opt-in links between MeshCore and Meshtastic conversations.
  late final ChannelBridge bridge = ChannelBridge(store, send: _bridgeSend);

  Future<bool> _bridgeSend(Conversation to, String text) async {
    final c = connectionForRadio(to.radioId);
    if (c == null) return false;
    await c.sendText(to, text);
    return true;
  }

  /// Most radios connected at once (Bluetooth adapters and phones cope
  /// badly with more).
  static const maxRadios = 4;

  /// Connected (or reconnecting) radios, in the order they were added.
  List<RadioConnection> get connections =>
      List.unmodifiable(_connections.values);

  /// The connection for the radio [id], if it is connected.
  RadioConnection? connectionForRadio(RadioId id) {
    for (final c in _connections.values) {
      if (c.radio?.id == id) return c;
    }
    return null;
  }

  /// Whether another radio can be added.
  bool get canAddRadio => _connections.length < maxRadios;

  /// Wi-Fi radios to reconnect when the app opens.
  late final savedWifi = SavedWifiRadios(store);

  /// Connects to [target]. Reconnecting to the same radio replaces its old
  /// connection; other radios, of either mesh, stay connected. A Wi-Fi
  /// radio is remembered so it can be reconnected when the app opens.
  Future<RadioConnection> connect(RadioTarget target) async {
    final existing = _connections[target.address];
    if (existing != null) await disconnect(existing);
    if (!canAddRadio) throw const TooManyRadios(maxRadios);
    // No waiting between the check above and the connection taking its
    // place in the list below, or several connects started together (the
    // saved Wi-Fi radios at start-up) would all pass the check.
    final c = RadioConnection.forTarget(
      target,
      store: store,
      log: log,
      links: links,
      retryDelays: retryDelays,
      retries: retries,
    );
    c.addListener(notifyListeners);
    if (c is MeshCoreConnection) {
      c.onHeard = (snr, rssi, raw) {
        coverage.heard(snr: snr, rssi: rssi, raw: raw);
        if (networkStats.enabled) {
          networkStats.heardMeshCore(
            raw,
            snr: snr,
            ownKeys: [
              for (final other in _connections.values)
                if (other is MeshCoreConnection) ?other.radio?.self.native,
            ],
          );
        }
      };
    } else if (c is MeshtasticConnection) {
      c.onHeard = (packet) {
        // Until this radio's own number is known its own packets can't be
        // told apart, so nothing is counted.
        if (!networkStats.enabled || c.myNodeNum == null) return;
        networkStats.heardMeshtastic(
          packet,
          ownNodes: {
            for (final other in _connections.values)
              if (other is MeshtasticConnection) ?other.myNodeNum,
          },
        );
      };
    }
    _connections[target.address] = c;
    notifyListeners();
    if (target is TcpTarget && !links.pretend) {
      await savedWifi.remember(target);
    }
    await bridge.load();
    await c.start();
    return c;
  }

  /// Rules with triggers and actions (off until the person adds some).
  late final automations = AutomationEngine(
    store: store,
    hooks: AutomationHooks(
      send: _sendScheduled,
      alert: (title, body) async => alerts?.notifier.show(
        id: 0x30000000 | (title.hashCode & 0xfffffff),
        title: title,
        body: body,
        payload: 'automation',
      ),
      playSound: () => SystemSound.play(SystemSoundType.alert),
      joinChannel: (radio, link) async {
        final c = connectionForRadio(radio);
        if (c == null || c.status.phase != SupervisorPhase.connected) {
          return false;
        }
        final invite = ChannelInvite.parse(
          link,
        ).where((i) => i.protocol == c.protocol).firstOrNull;
        if (invite == null) {
          throw const FormatException('No channel for this radio in the link');
        }
        await c.addChannel(invite);
        return true;
      },
      post: (url, json) async =>
          (await http
                  .post(
                    url,
                    headers: const {'content-type': 'application/json'},
                    body: json,
                  )
                  .timeout(const Duration(seconds: 10)))
              .statusCode,
    ),
  );

  /// Automatic replies.
  late final responder = AutoResponder(store: store, send: _sendScheduled);

  /// Offline checklists and their saved records.
  late final checklists = ChecklistBook(store);

  /// New nodes, signal changes and new places, for the timeline.
  late final timeline = TimelineRecorder(store);

  /// Messages to send later.
  late final scheduler = MessageScheduler(store: store, send: _sendScheduled);

  /// Names for repeater IDs in routes: remembered picks and the opt-in
  /// online lookup.
  late final hopNaming = HopNamingService(
    read: store.preference,
    write: store.setPreference,
  );

  /// Opt-in community moderation (off until the user turns it on).
  late final sentinel = SentinelService(
    read: store.preference,
    write: store.setPreference,
  );

  /// Coverage mapping for MeshCore radios, and opt-in sharing with the
  /// NOTORYX coverage map (both off until the user turns them on).
  late final coverage = CoverageMapper(
    read: store.preference,
    write: store.setPreference,
    sources: PhoneCoverageSources(store),
  );

  /// Opt-in sharing of packet counts for the live network numbers on
  /// meshmayhem.org (off until the user turns it on; never for the demo).
  late final networkStats = NetworkStatsSharing(
    read: store.preference,
    write: store.setPreference,
    allowed: !links.pretend,
    send: statsSender,
  );

  Future<bool> _sendScheduled(Conversation c, String text) async {
    final radio = connectionForRadio(c.radioId);
    if (radio == null || radio.status.phase != SupervisorPhase.connected) {
      return false;
    }
    await radio.sendText(c, text);
    return true;
  }

  /// The distress beacon running now, if any.
  /// Each node's chosen colour or photo, kept current while the home
  /// screen is open ([startLooks]).
  final looks = ValueNotifier<Map<String, NodeLook>>(const {});
  StreamSubscription<Map<String, NodeLook>>? _looks;

  /// Starts following node colours and photos.
  void startLooks() {
    _looks ??= store.watchNodeLooks().listen((v) => looks.value = v);
  }

  /// Stops following them.
  void stopLooks() {
    unawaited(_looks?.cancel());
    _looks = null;
  }

  final beacon = ValueNotifier<DistressBeacon?>(null);
  RadioConnection? _beaconRadio;

  /// Notification ID of a running beacon.
  static const beaconNoticeId = 2;

  /// Starts a distress beacon on [conversation]; one at a time.
  Future<void> startBeacon(
    RadioConnection connection,
    Conversation conversation, {
    required Duration every,
    required Duration lasts,
    required String noticeTitle,
    required String noticeBody,
    required String noticeStop,
    String note = '',
    bool drill = false,
    bool shortPosition = false,
  }) async {
    if (beacon.value != null) return;
    final b = DistressBeacon(
      conversation: conversation,
      every: every,
      lasts: lasts,
      note: note,
      drill: drill,
      shortPosition: shortPosition,
      maxBytes: connection.maxTextBytesFor(conversation),
      incoming: store.incoming,
      send: (text) async {
        if (!connections.contains(connection)) {
          throw StateError('Radio disconnected');
        }
        await connection.sendText(conversation, text);
      },
      position: () async {
        final radio = connection.radio;
        final p =
            radio?.position ??
            (radio == null
                ? null
                : (await store.node(radio.id, radio.self))?.position);
        return p == null ? null : (p.latitude, p.longitude);
      },
    );
    b.addListener(() {
      if (b.active || !identical(beacon.value, b)) return;
      beacon.value = null;
      _beaconRadio = null;
      unawaited(alerts?.notifier.cancel(beaconNoticeId));
    });
    beacon.value = b;
    _beaconRadio = connection;
    unawaited(
      alerts?.notifier.showBeacon(
        id: beaconNoticeId,
        title: noticeTitle,
        body: noticeBody,
        stopLabel: noticeStop,
        payload: conversation.key,
      ),
    );
    await b.start();
  }

  /// Reconnects the saved Wi-Fi radios, unless the person turned that off.
  /// Each radio keeps retrying in the background if it can't be reached
  /// yet, so this returns once every attempt has started.
  Future<void> reconnectSavedWifi() async {
    if (links.pretend || !await savedWifi.autoReconnect()) return;
    for (final target in await savedWifi.all()) {
      if (_connections.containsKey(target.address)) continue;
      if (!canAddRadio) break;
      unawaited(
        connect(target).then<void>(
          (_) {},
          onError: (Object e) =>
              log.add('Wi-Fi ${target.label}', 'could not reconnect: $e'),
        ),
      );
    }
  }

  /// Deletes every message and forgets the radios that aren't connected
  /// now, along with saved Wi-Fi radios that aren't connected.
  Future<void> clearAllChats() async {
    await store.clearAllChats(
      keepRadios: {for (final c in _connections.values) ?c.radio?.id},
    );
    for (final t in await savedWifi.all()) {
      if (!_connections.containsKey(t.address)) await savedWifi.forget(t);
    }
  }

  /// Disconnects [connection] because the person asked to, so a Wi-Fi
  /// radio is no longer reconnected when the app opens.
  Future<void> disconnectAndForget(RadioConnection connection) async {
    final target = connection.target;
    if (target is TcpTarget) await savedWifi.forget(target);
    await disconnect(connection);
  }

  /// Disconnects [connection].
  Future<void> disconnect(RadioConnection connection) async {
    final key = _connections.entries
        .where((e) => identical(e.value, connection))
        .map((e) => e.key)
        .firstOrNull;
    if (key == null) return;
    if (identical(_beaconRadio, connection)) await beacon.value?.stop();
    _connections.remove(key);
    connection.removeListener(notifyListeners);
    notifyListeners();
    await connection.stop();
    await connection.close();
  }

  /// Disconnects every radio and waits until they have finished.
  Future<void> shutdown() async {
    automations.stop();
    scheduler.stop();
    responder.stop();
    await timeline.stop();
    await coverage.setMapping(false);
    await beacon.value?.stop();
    await alerts?.dispose();
    await feeds.stopAll();
    await bridge.stop();
    await disconnectAll();
  }

  /// Disconnects every radio, one after another, and waits until they have
  /// finished. Used when the app goes away, so no link is left open.
  Future<void> disconnectAll() async {
    for (final c in [..._connections.values]) {
      await disconnect(c);
    }
  }

  @override
  void dispose() {
    for (final c in [..._connections.values]) {
      disconnect(c);
    }
    sentinel.dispose();
    coverage.dispose();
    networkStats.dispose();
    follow.dispose();
    telemetryAlerts.dispose();
    hopNaming.dispose();
    super.dispose();
  }
}

/// Thrown when connecting would exceed [AppController.maxRadios].
class TooManyRadios implements Exception {
  const TooManyRadios(this.max);
  final int max;
  @override
  String toString() => 'TooManyRadios: at most $max radios';
}
