import 'dart:async';
import 'dart:convert';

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
import 'app_lock.dart';
import 'distress_beacon.dart';
import 'safety.dart';
import '../mesh/check_in.dart';
import '../meshcore/codes.dart' show MeshCoreLimits;
import '../meshtastic/messages.dart' show meshtasticMaxPayload;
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

  /// The distress beacon running (or acknowledged and still shown), if
  /// any. One started by the duress PIN is here too: screens must use
  /// [shownBeacon].
  final beacon = ValueNotifier<DistressBeacon?>(null);

  /// The beacon screens may show: never one the duress PIN started.
  DistressBeacon? get shownBeacon =>
      beacon.value?.hidden ?? true ? null : beacon.value;

  /// Words for the beacon's notifications, set by the home screen in the
  /// app's language. Until then no beacon notification is shown.
  BeaconNotices? beaconNotices;

  /// Notification ID of a running beacon.
  static const beaconNoticeId = 2;

  /// Notification ID of "your beacon was acknowledged".
  static const beaconAckNoticeId = 3;

  /// Preference the running beacon is saved under.
  static const beaconPref = 'beacon';

  bool _watchingRadios = false;

  /// Preference the duress PIN's unsent message waits under.
  static const duressPendingPref = 'duress.pending';

  (Conversation, String)? _duressMessage;
  bool _duressSending = false;
  Timer? _duressRetry;

  /// Whether the duress PIN was the last PIN typed. Lock settings then
  /// treat it as the person's own and show nothing about a duress PIN, so
  /// they can't be used to tell which PIN was given. It need not outlive
  /// the app: nothing is ever shown or changed in those settings without
  /// a PIN being typed first, which sets this again.
  bool get decoy => _decoy;
  bool _decoy = false;

  Future<void> _quietSend(Conversation c, String text, bool hidden) async {
    final radio = connectionForRadio(c.radioId);
    if (radio == null || radio.status.phase != SupervisorPhase.connected) {
      throw StateError('Radio not connected');
    }
    // Nothing a duress PIN sends may show up on this phone, not even for
    // the moment it takes to transmit, so it is never written to messages.
    if (hidden) {
      await radio.sendUnsaved(c, text);
    } else {
      await radio.sendTextChecked(c, text);
    }
  }

  /// Sends for the Safety screen; false when the radio didn't take it.
  Future<bool> _sendChecked(Conversation c, String text) async {
    final radio = connectionForRadio(c.radioId);
    if (radio == null || radio.status.phase != SupervisorPhase.connected) {
      return false;
    }
    try {
      await radio.sendTextChecked(c, text);
      return true;
    } on SendFailed catch (e) {
      debugPrint('safety send: $e');
      return false;
    }
  }

  /// What this radio is called, for spotting an acknowledgement meant
  /// for us on a busy channel.
  List<String> _myNames(Conversation c) {
    final radio = connectionForRadio(c.radioId)?.radio;
    return [if (radio != null) radio.name, if (radio != null) radio.self.short];
  }

  Future<void> _setDuressMessage((Conversation, String)? m) async {
    _duressMessage = m;
    await store.setPreference(
      duressPendingPref,
      m == null ? '' : jsonEncode({'c': m.$1.key, 'text': m.$2}),
    );
  }

  Future<void> _loadDuressMessage() async {
    if (_duressMessage != null) return;
    try {
      final j = jsonDecode(await store.preference(duressPendingPref) ?? '');
      if (j is! Map<String, Object?>) return;
      final key = j['c'];
      final text = j['text'];
      final c = key is String ? Conversation.tryParse(key) : null;
      if (c == null || text is! String || text.isEmpty) return;
      _duressMessage = (c, text);
      _watchRadios();
      _sendDuressMessage();
    } on FormatException {
      return;
    }
  }

  /// Sends the waiting duress message if its radio is connected. It stays
  /// saved until the radio has taken it, and is tried again every minute.
  void _sendDuressMessage() {
    final waiting = _duressMessage;
    if (waiting == null || _duressSending) return;
    final (c, text) = waiting;
    final radio = connectionForRadio(c.radioId);
    if (radio?.status.phase != SupervisorPhase.connected) return;
    _duressSending = true;
    _duressRetry?.cancel();
    unawaited(() async {
      try {
        await _quietSend(c, text, true);
        if (identical(_duressMessage, waiting)) await _setDuressMessage(null);
      } on Object catch (e) {
        debugPrint('duress: $e');
        _duressRetry = Timer(const Duration(minutes: 1), _sendDuressMessage);
      } finally {
        _duressSending = false;
      }
    }());
  }

  Future<RadioStatus?> _radioStatus(Conversation c) async {
    final connection = connectionForRadio(c.radioId);
    final radio = connection?.radio;
    if (connection == null || radio == null) return null;
    final self = await store.node(radio.id, radio.self);
    final p = radio.position ?? self?.position;
    return (
      position: p == null ? null : (p.latitude, p.longitude),
      battery: self?.batteryPercent,
      maxBytes: connection.maxTextBytesFor(c),
    );
  }

  Future<String> _senderName(Message m) async {
    final from = m.from;
    if (from == null) return m.senderName ?? '';
    return (await store.node(m.conversation.radioId, from))?.displayName ??
        m.senderName ??
        from.short;
  }

  Future<void> _saveBeacon(String? saved) =>
      store.setPreference(beaconPref, saved ?? '');

  /// Sends what is waiting as soon as its radio is connected again.
  void _radiosChanged() {
    if (beacon.value case final b? when b.lastFailed) {
      final radio = connectionForRadio(b.conversation.radioId);
      if (radio?.status.phase == SupervisorPhase.connected) {
        unawaited(b.retryNow());
      }
    }
    _sendDuressMessage();
  }

  void _watchRadios() {
    if (_watchingRadios) return;
    _watchingRadios = true;
    addListener(_radiosChanged);
  }

  void _showBeaconNotice(DistressBeacon b) {
    final n = beaconNotices;
    if (n == null || b.hidden || !b.active) return;
    unawaited(
      alerts?.notifier.showBeacon(
        id: beaconNoticeId,
        title: n.title(b.drill),
        body: n.body(b.every.inMinutes),
        stopLabel: n.stop,
        payload: b.conversation.key,
      ),
    );
  }

  void _adoptBeacon(DistressBeacon b) {
    var toldAck = b.acknowledged;
    var wasHidden = b.hidden;
    b.addListener(() {
      if (!identical(beacon.value, b)) return;
      if (b.done) {
        beacon.value = null;
        unawaited(alerts?.notifier.cancel(beaconNoticeId));
        return;
      }
      if (wasHidden && !b.hidden) {
        wasHidden = false;
        _showBeaconNotice(b);
      }
      if (b.acknowledged && !toldAck) {
        toldAck = true;
        unawaited(alerts?.notifier.cancel(beaconNoticeId));
        final n = beaconNotices;
        if (n != null && !b.hidden) {
          unawaited(
            alerts?.notifier.show(
              id: beaconAckNoticeId,
              title: n.ackTitle,
              body: n.ackBody(b.acknowledgedBy ?? ''),
              payload: b.conversation.key,
            ),
          );
        }
      }
    });
    beacon.value = b;
    _watchRadios();
    _showBeaconNotice(b);
  }

  /// Starts a distress beacon on [conversation]; one at a time. It repeats
  /// until someone acknowledges it or the person stops it, and carries on
  /// after the app restarts. [hidden] is for the duress PIN: no banner, no
  /// notification, and nothing left in the conversation.
  Future<void> startBeacon(
    Conversation conversation, {
    required Duration every,
    String note = '',
    bool drill = false,
    bool shortPosition = false,
    bool hidden = false,
  }) async {
    if (beacon.value case final old?) {
      // A visible start replaces a hidden one, and anything replaces one
      // that was already acknowledged.
      if (old.active && !old.hidden) return;
      await old.stop();
    }
    final connection = connectionForRadio(conversation.radioId);
    late final DistressBeacon b;
    b = DistressBeacon(
      conversation: conversation,
      every: every,
      note: note,
      drill: drill,
      shortPosition: shortPosition,
      hidden: hidden,
      maxBytes:
          connection?.maxTextBytesFor(conversation) ??
          (conversation.radioId.protocol == RadioProtocol.meshcore
              ? MeshCoreLimits.maxTextBytes
              : meshtasticMaxPayload),
      incoming: store.incoming,
      send: (text) => _quietSend(conversation, text, b.hidden),
      position: () async => (await _radioStatus(conversation))?.position,
      nameOf: _senderName,
      save: _saveBeacon,
      myNames: () => _myNames(conversation),
      connectedAt: () => connectionForRadio(conversation.radioId)?.connectedAt,
    );
    _adoptBeacon(b);
    await b.start();
  }

  /// Brings back the beacon that was running when the app last closed.
  /// It sends again as soon as its radio is connected.
  Future<void> restoreBeacon() async {
    await _loadDuressMessage();
    if (beacon.value != null) return;
    DistressBeacon? b;
    b = DistressBeacon.restore(
      await store.preference(beaconPref),
      incoming: store.incoming,
      send: (text) => _quietSend(b!.conversation, text, b.hidden),
      position: () async => (await _radioStatus(b!.conversation))?.position,
      nameOf: _senderName,
      save: _saveBeacon,
      myNames: () => _myNames(b!.conversation),
      connectedAt: () =>
          connectionForRadio(b!.conversation.radioId)?.connectedAt,
    );
    if (b == null || beacon.value != null) return;
    if (beacon.value != null) return;
    _adoptBeacon(b);
    await b.resume();
  }

  /// Runs what the duress PIN is set to do, showing nothing.
  ///
  /// Nothing is sent when the duress PIN is a "quiet" one (see
  /// [AppPins.quiet]); the session is still a decoy one.
  Future<void> triggerDuress() async {
    _decoy = true;
    if ((await AppPins.load(store))?.quiet ?? false) return;
    final d = await DuressSettings.load(store);
    final c = d.conversation;
    if (c == null) return;
    switch (d.action) {
      case DuressAction.beacon:
        if (beacon.value case final b? when b.active) return;
        await startBeacon(c, every: DistressBeacon.minEvery, hidden: true);
      case DuressAction.message:
        final status = await _radioStatus(c);
        final text = d.text.trim().isNotEmpty
            ? d.text.trim()
            : sosText(
                DateTime.now(),
                maxBytes: status?.maxBytes ?? 140,
                position: status?.position,
                battery: status?.battery,
              );
        // One message waits at a time: an older one that has not gone
        // out yet is kept rather than replaced.
        if (_duressMessage != null) return;
        // Saved before sending, so it survives the app being killed, and
        // sent as soon as the radio takes it; see [_sendDuressMessage].
        await _setDuressMessage((c, text));
        _watchRadios();
        _sendDuressMessage();
    }
  }

  /// Shows a beacon the duress PIN started, so it can be stopped.
  ///
  /// Call this only when the person's own PIN has just been typed. Phone,
  /// fingerprint or face unlock must never lead here, and neither must a
  /// restart: those can be forced or happen by themselves, and the beacon
  /// is hidden from whoever is holding the phone.
  void revealBeacon() {
    _decoy = false;
    beacon.value?.reveal();
  }

  /// Trip contacts, one tap check-ins and overdue alerts.
  late final safety = SafetyService(
    store: store,
    send: _sendChecked,
    status: _radioStatus,
    notifier: alerts?.notifier,
  );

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
    // Not stopped: a running beacon carries on the next time the app opens.
    beacon.value?.pause();
    _duressRetry?.cancel();
    safety.stop();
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
    _duressRetry?.cancel();
    safety.dispose();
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

/// The words for a beacon's notifications, in the app's language.
class BeaconNotices {
  const BeaconNotices({
    required this.title,
    required this.body,
    required this.stop,
    required this.ackTitle,
    required this.ackBody,
  });

  final String Function(bool drill) title;
  final String Function(int everyMinutes) body;
  final String stop;
  final String ackTitle;
  final String Function(String who) ackBody;
}
