import 'topology_screen.dart';

import 'dart:async';

import 'package:flutter/material.dart';

import '../app/app_controller.dart';
import '../app/app_lock.dart';
import '../store/database_vault.dart';
import '../app/message_alerts.dart';
import '../app/trusted_nodes.dart';
import '../l10n/app_localizations.dart';
import 'about_screen.dart';
import 'beacon_sheet.dart';
import 'canned_messages_screen.dart';
import 'checklists_screen.dart';
import 'coverage_screen.dart';
import 'common.dart';
import 'conversation_screen.dart';
import 'export_sheet.dart';
import 'hop_naming_screen.dart';
import 'inbox_screen.dart';
import 'lock_gate.dart';
import 'map_screen.dart';
import 'mesh_health_screen.dart';
import 'map_tiles.dart';
import 'message_retries_sheet.dart';
import 'mute_menu.dart';
import 'node_journal_screen.dart';
import 'node_visibility.dart';
import 'nodes_screen.dart';
import 'notification_settings.dart';
import 'privacy_screen.dart';
import 'radios_screen.dart';
import 'restore_sheet.dart';
import 'safety_screen.dart';
import '../app/safety.dart';
import 'search_screen.dart';
import 'sentinel_screen.dart';
import 'backdrop.dart';
import 'theme_screen.dart';
import 'themes.dart';
import 'timeline_screen.dart';
import 'who_repeats_screen.dart';
import 'sarneg/sarneg_ui.dart';
import '../app/telemetry_alerts.dart';
import '../mesh/identity.dart' show ContactCard;
import '../mesh/model.dart' show DirectConversation;
import 'verify_screen.dart' show openScanner;

/// The app: localisation, theme and the three tabs.
class NotoryxProApp extends StatelessWidget {
  NotoryxProApp({
    super.key,
    required this.app,
    this.tiles,
    this.initialTheme = const ThemeChoice(),
    this.auth,
    this.vault,
    this.startLocked = false,
  });

  final AppController app;

  /// Used to open a conversation from a tapped notification.
  final navigatorKey = GlobalKey<NavigatorState>();

  /// Map tiles; null leaves the map without a background (tests).
  final MapTiles? tiles;

  /// The saved theme, read before the first frame so it doesn't flash.
  final ThemeChoice initialTheme;

  /// The phone's unlock check; null leaves the lock out (tests).
  final DeviceAuth? auth;

  /// Saved-message encryption; null leaves it out (tests).
  final DatabaseVault? vault;

  /// Whether to open locked, read before the first frame.
  final bool startLocked;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<String?>(
      stream: app.store.watchPreference(ThemeChoice.prefName),
      builder: (context, snap) =>
          _build(snap.hasData ? ThemeChoice.decode(snap.data) : initialTheme),
    );
  }

  Widget _build(ThemeChoice choice) {
    return MaterialApp(
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      builder: auth == null
          ? null
          : (context, child) => LockGate(
              store: app.store,
              auth: auth!,
              startLocked: startLocked,
              onDuress: () => unawaited(app.triggerDuress()),
              onRealPin: app.revealBeacon,
              child: child!,
            ),
      onGenerateTitle: (context) => context.l10n.appTitle,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: buildTheme(choice, Brightness.light),
      darkTheme: buildTheme(choice, Brightness.dark),
      home: DisconnectOnDetach(
        app: app,
        child: HomeShell(
          app: app,
          tiles: tiles,
          navigatorKey: navigatorKey,
          auth: auth,
          vault: vault,
        ),
      ),
    );
  }
}

enum _MenuAction {
  markRead,
  deleteRead,
  clearAllChats,
  scanContact,
  timeline,
  coverage,
  whoRepeats,
  journal,
  checklists,
  sarneg,
  safety,
  export,
  restore,
  theme,
  repeaterNames,
  staleAfter,
  ignoredNodes,
  lock,
  moderation,
  privacy,
  cannedMessages,
  messageRetries,
  about,
}

/// Disconnects every radio when the app is detached from its engine.
///
/// On Android, leaving with Back finishes the activity and its Flutter
/// engine. Closing the links while Dart can still run lets each radio
/// start advertising again, instead of staying tied to an app that has
/// gone. The Bluetooth plugin also closes its links as the engine detaches
/// (see UniversalBleBackend.connectOptions), for when Dart can't.
class DisconnectOnDetach extends StatefulWidget {
  const DisconnectOnDetach({super.key, required this.app, required this.child});

  /// Whose radios to disconnect.
  final AppController app;

  /// The app itself.
  final Widget child;

  @override
  State<DisconnectOnDetach> createState() => _DisconnectOnDetachState();
}

class _DisconnectOnDetachState extends State<DisconnectOnDetach> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onDetach: () => unawaited(widget.app.disconnectAll()),
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Inbox, nodes and radios, with a bottom navigation bar.
class HomeShell extends StatefulWidget {
  const HomeShell({
    super.key,
    required this.app,
    this.tiles,
    this.navigatorKey,
    this.auth,
    this.vault,
  });

  final AppController app;
  final MapTiles? tiles;
  final GlobalKey<NavigatorState>? navigatorKey;
  final DeviceAuth? auth;
  final DatabaseVault? vault;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  late final Stream<String?> _trustedOnly = widget.app.store.watchPreference(
    TrustedNodes.onlyPref,
  );
  int _tab = 0;
  StreamSubscription<String>? _taps;
  late final AppLifecycleListener _lifecycle;
  late final Stream<Map<String, int>> _unread = widget.app.store.watchUnread();
  late final Stream<Map<String, DateTime>> _mutes = widget.app.store
      .watchMutes();

  StreamSubscription<String?>? _bgPref;
  bool _bgAllowed = true;
  (bool, int)? _kept;

  /// Keeps radios connected in the background while any are connected
  /// (unless the person turned it off).
  void _syncKeepAlive() {
    final alerts = widget.app.alerts;
    if (alerts == null || !mounted) return;
    final n = widget.app.connections.length;
    final want = (_bgAllowed && n > 0, n);
    // Nothing to stop before anything was started.
    if (want == _kept || (_kept == null && !want.$1)) return;
    _kept = want;
    final l = context.l10n;
    unawaited(
      alerts.notifier.keepAlive(
        want.$1,
        title: l.keepAliveTitle,
        body: l.keepAliveBody(n),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    widget.app.addListener(_syncKeepAlive);
    widget.app.scheduler.start();
    widget.app.startLooks();
    widget.app.responder.start();
    widget.app.automations.start();
    unawaited(widget.app.sentinel.start());
    unawaited(widget.app.coverage.start());
    unawaited(widget.app.networkStats.start());
    widget.app.geofences?.start();
    unawaited(widget.app.safety.start());
    unawaited(widget.app.reconnectSavedWifi());
    // After the first frame, so its notification has words to show.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(widget.app.restoreBeacon()),
    );
    _bgPref = widget.app.store.watchPreference(AlertPrefs.background).listen((
      v,
    ) {
      _bgAllowed = v != 'off';
      _syncKeepAlive();
    });
    final alerts = widget.app.alerts;
    _lifecycle = AppLifecycleListener(
      onStateChange: (s) => alerts?.foreground = s == AppLifecycleState.resumed,
    );
    _taps = alerts?.notifier.taps.listen(_openFromNotification);
  }

  @override
  void dispose() {
    widget.app.removeListener(_syncKeepAlive);
    widget.app.scheduler.stop();
    widget.app.stopLooks();
    widget.app.responder.stop();
    widget.app.geofences?.stop();
    widget.app.safety.stop();
    unawaited(_bgPref?.cancel());
    _lifecycle.dispose();
    unawaited(_taps?.cancel());
    super.dispose();
  }

  Future<void> _openFromNotification(String payload) async {
    if (payload == 'geofence') return;
    if (payload == 'safety') {
      await widget.navigatorKey?.currentState?.push(
        MaterialPageRoute<void>(builder: (_) => SafetyScreen(app: widget.app)),
      );
      return;
    }
    if (payload == stopPayload) {
      await widget.app.shownBeacon?.stop();
      return;
    }
    final c = MessageAlerts.conversationFor(payload);
    if (c == null) return;
    final title = await widget.app.store.conversationTitle(c);
    final nav = widget.navigatorKey?.currentState;
    if (nav == null || !mounted) return;
    setState(() => _tab = 0);
    await nav.push(
      MaterialPageRoute<void>(
        builder: (_) =>
            ConversationScreen(app: widget.app, conversation: c, title: title),
      ),
    );
  }

  Future<void> _deleteReadConversations() async {
    final l = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(l.clearReadConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l.no),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l.yes),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await widget.app.store.deleteReadConversations();
  }

  Future<void> _clearAllChats() async {
    final l = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.clearAllChats),
        content: Text(l.clearAllChatsConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l.radiosCancel),
          ),
          FilledButton(
            key: const Key('clear-all-chats-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l.deleteAction),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await widget.app.clearAllChats();
  }

  Future<void> _scanContact() async {
    final l = context.l10n;
    final text = await openScanner(context);
    if (text == null || !mounted) return;
    final card = ContactCard.parse(text);
    if (card == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l.scanContactNotACard)));
      return;
    }
    final nodes = await widget.app.store.watchAllNodes().first;
    final match = nodes.where((n) => n.key == card.key).firstOrNull;
    if (!mounted) return;
    if (match == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l.scanContactNotFound)));
      return;
    }
    final title = await widget.app.store.conversationTitle(
      DirectConversation(match.radioId, match.key),
    );
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ConversationScreen(
          app: widget.app,
          conversation: DirectConversation(match.radioId, match.key),
          title: title,
        ),
      ),
    );
  }

  late final Stream<BackdropState> _backdrop = watchBackdrop(widget.app.store);

  @override
  Widget build(BuildContext context) => StreamBuilder<BackdropState>(
    stream: _backdrop,
    builder: (context, snap) {
      final bg = snap.data;
      if (bg == null || !bg.choice.glass) return _shell(context, null);
      final theme = Theme.of(context);
      final fill = glassFill(
        theme,
        dim: bg.choice.kind == BackdropKind.photo ? bg.choice.dim : 0,
      );
      return Stack(
        fit: StackFit.expand,
        children: [
          BackdropView(choice: bg.choice, photo: bg.photo),
          Theme(
            data: glassTheme(theme, fill),
            child: Builder(builder: (context) => _shell(context, fill)),
          ),
        ],
      );
    },
  );

  /// The screen itself; [glass] is the panel fill over a background.
  Widget _shell(BuildContext context, Color? glass) {
    final l = context.l10n;
    final app = widget.app;
    if (app.geofences case final g?) {
      g.describe = (node, fence, entered) => entered
          ? l.geofenceEntered(node, fence)
          : l.geofenceLeft(node, fence);
      g.describeOffRoute = (node, route, metres) =>
          l.offRouteAlert(node, route, metres);
    }
    app.beaconNotices = BeaconNotices(
      title: (drill) => drill ? l.beaconNoticeDrill : l.beaconNoticeReal,
      body: l.beaconNoticeBody,
      stop: l.beaconStop,
      ackTitle: l.beaconAckNoticeTitle,
      ackBody: (who) => who.isEmpty ? l.beaconAckStopped : l.beaconAckBy(who),
    );
    app.safety.texts = SafetyTexts(
      reminderTitle: l.safetyReminderTitle,
      reminderBody: l.safetyReminderBody,
      overdueTitle: l.safetyOverdueTitle,
      overdueBody: l.safetyOverdueBody,
      requestTitle: l.safetyRequestTitle,
      requestBody: l.safetyReminderBody,
    );
    app.telemetryAlerts
      ..title = l.telemetryAlertNotificationTitle
      ..describe = (node, value, now, limit, above) {
        final what = switch (value) {
          TelemetryValue.battery => l.telemetryBattery,
          TelemetryValue.voltage => l.telemetryVoltage,
          TelemetryValue.temperature => l.telemetryTemperature,
          TelemetryValue.humidity => l.telemetryHumidity,
          TelemetryValue.pressure => l.telemetryPressure,
        };
        String n(double x) => x.toStringAsFixed(x.abs() < 10 ? 2 : 1);
        return above
            ? l.telemetryAlertBodyAbove(node, what, n(now), n(limit))
            : l.telemetryAlertBodyBelow(node, what, n(now), n(limit));
      };
    return Scaffold(
      appBar: AppBar(
        title: Text(l.appTitle),
        actions: [
          IconButton(
            key: const Key('open-safety'),
            tooltip: l.safetyTitle,
            icon: const Icon(Icons.health_and_safety_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => SafetyScreen(app: app)),
            ),
          ),
          if (_tab == 1)
            IconButton(
              key: const Key('open-health'),
              tooltip: l.healthTitle,
              icon: const Icon(Icons.monitor_heart_outlined),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => MeshHealthScreen(app: app),
                ),
              ),
            ),
          if (_tab == 1)
            IconButton(
              key: const Key('open-topology'),
              tooltip: l.topologyTitle,
              icon: const Icon(Icons.hub_outlined),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => TopologyScreen(app: app),
                ),
              ),
            ),
          if (_tab == 1 || _tab == 2)
            StreamBuilder<String?>(
              stream: _trustedOnly,
              builder: (context, snap) {
                final on = snap.data == '1';
                return IconButton(
                  key: const Key('trusted-only'),
                  tooltip: on ? l.trustedShowAll : l.trustedOnly,
                  isSelected: on,
                  icon: const Icon(Icons.star_border),
                  selectedIcon: const Icon(Icons.star),
                  onPressed: () => TrustedNodes.setOnlyTrusted(app.store, !on),
                );
              },
            ),
          if (_tab == 0)
            IconButton(
              tooltip: l.searchTitle,
              icon: const Icon(Icons.search),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => SearchScreen(app: app)),
              ),
            ),
          IconButton(
            tooltip: l.notifyTitle,
            icon: const Icon(Icons.notifications_outlined),
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              showDragHandle: true,
              builder: (_) => NotificationSettingsSheet(app: app),
            ),
          ),
          PopupMenuButton<_MenuAction>(
            key: const Key('inbox-menu'),
            onSelected: (action) => switch (action) {
              _MenuAction.markRead => app.store.markAllRead(),
              _MenuAction.deleteRead => unawaited(_deleteReadConversations()),
              _MenuAction.clearAllChats => unawaited(_clearAllChats()),
              _MenuAction.scanContact => unawaited(_scanContact()),
              _MenuAction.timeline => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => TimelineScreen(app: app),
                ),
              ),
              _MenuAction.whoRepeats => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => WhoRepeatsScreen(app: app),
                ),
              ),
              _MenuAction.coverage => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => CoverageScreen(
                    coverage: app.coverage,
                    app: app,
                    tiles: widget.tiles,
                  ),
                ),
              ),
              _MenuAction.journal => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => JournalScreen(app: app),
                ),
              ),
              _MenuAction.checklists => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ChecklistsScreen(book: app.checklists),
                ),
              ),
              _MenuAction.sarneg => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const SarnegScreen()),
              ),
              _MenuAction.export => showExportSheet(context, store: app.store),
              _MenuAction.restore => restoreFromExport(
                context,
                store: app.store,
              ),
              _MenuAction.lock => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => LockSettingsScreen(
                    store: app.store,
                    auth: widget.auth!,
                    vault: widget.vault,
                    app: app,
                  ),
                ),
              ),
              _MenuAction.safety => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => SafetyScreen(app: app)),
              ),
              _MenuAction.moderation => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SentinelPage(
                    sentinel: app.sentinel,
                    ownRadios: [for (final c in app.connections) ?c.radio?.id],
                  ),
                ),
              ),
              _MenuAction.privacy => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => PrivacyScreen(app: app, vault: widget.vault),
                ),
              ),
              _MenuAction.cannedMessages => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => CannedMessagesScreen(store: app.store),
                ),
              ),
              _MenuAction.messageRetries => MessageRetriesSheet.show(
                context,
                app,
              ),
              _MenuAction.about => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => AboutScreen(app: app)),
              ),
              _MenuAction.repeaterNames => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => HopNamingScreen(service: app.hopNaming),
                ),
              ),
              _MenuAction.staleAfter => pickStaleAfter(context, app),
              _MenuAction.ignoredNodes => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => IgnoredNodesScreen(app: app),
                ),
              ),
              _MenuAction.theme => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ThemeScreen(store: app.store),
                ),
              ),
            },
            itemBuilder: (context) => [
              if (_tab == 0) ...[
                PopupMenuItem(
                  value: _MenuAction.markRead,
                  child: Text(context.l10n.markAllRead),
                ),
                PopupMenuItem(
                  key: const Key('menu-delete-read'),
                  value: _MenuAction.deleteRead,
                  child: Text(context.l10n.clearRead),
                ),
                PopupMenuItem(
                  key: const Key('menu-clear-all-chats'),
                  value: _MenuAction.clearAllChats,
                  child: Text(context.l10n.clearAllChats),
                ),
                PopupMenuItem(
                  key: const Key('menu-scan-contact'),
                  value: _MenuAction.scanContact,
                  child: Text(context.l10n.scanContact),
                ),
                PopupMenuItem(
                  value: _MenuAction.export,
                  child: Text(context.l10n.exportAll),
                ),
                PopupMenuItem(
                  value: _MenuAction.restore,
                  child: Text(context.l10n.restoreTitle),
                ),
              ],
              PopupMenuItem(
                value: _MenuAction.timeline,
                child: Text(context.l10n.tlTitle),
              ),
              PopupMenuItem(
                key: const Key('menu-who-repeats'),
                value: _MenuAction.whoRepeats,
                child: Text(context.l10n.whoRepeatsTitle),
              ),
              PopupMenuItem(
                key: const Key('menu-coverage'),
                value: _MenuAction.coverage,
                child: Text(context.l10n.covTitle),
              ),
              PopupMenuItem(
                key: const Key('menu-journal'),
                value: _MenuAction.journal,
                child: Text(context.l10n.njTitle),
              ),
              PopupMenuItem(
                key: const Key('menu-checklists'),
                value: _MenuAction.checklists,
                child: Text(context.l10n.ckTitle),
              ),
              PopupMenuItem(
                key: const Key('menu-safety'),
                value: _MenuAction.safety,
                child: Text(context.l10n.safetyTitle),
              ),
              PopupMenuItem(
                key: const Key('menu-sarneg'),
                value: _MenuAction.sarneg,
                child: Text(context.l10n.sarneg_title),
              ),
              PopupMenuItem(
                value: _MenuAction.theme,
                child: Text(context.l10n.themeTitle),
              ),
              PopupMenuItem(
                key: const Key('menu-repeater-names'),
                value: _MenuAction.repeaterNames,
                child: Text(context.l10n.hopNamesTitle),
              ),
              PopupMenuItem(
                key: const Key('menu-stale-after'),
                value: _MenuAction.staleAfter,
                child: Text(context.l10n.staleAfterTitle),
              ),
              PopupMenuItem(
                key: const Key('menu-ignored-nodes'),
                value: _MenuAction.ignoredNodes,
                child: Text(context.l10n.ignoredTitle),
              ),
              if (widget.auth != null)
                PopupMenuItem(
                  value: _MenuAction.lock,
                  child: Text(context.l10n.lockTitle),
                ),
              PopupMenuItem(
                key: const Key('menu-moderation'),
                value: _MenuAction.moderation,
                child: Text(context.l10n.sntTitle),
              ),
              PopupMenuItem(
                key: const Key('menu-privacy'),
                value: _MenuAction.privacy,
                child: Text(context.l10n.privacyTitle),
              ),
              PopupMenuItem(
                key: const Key('menu-canned-messages'),
                value: _MenuAction.cannedMessages,
                child: Text(context.l10n.cannedTitle),
              ),
              PopupMenuItem(
                key: const Key('menu-message-retries'),
                value: _MenuAction.messageRetries,
                child: Text(context.l10n.retriesTitle),
              ),
              PopupMenuItem(
                value: _MenuAction.about,
                child: Text(context.l10n.aboutTitle),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          BeaconBanner(app: app),
          Expanded(
            child: switch ((_tab, glass)) {
              (2, _) => MapScreen(app: app, tiles: widget.tiles),
              (final t, final fill?) => GlassPanel(
                fill: fill,
                margin: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                child: _tabBody(t),
              ),
              (final t, null) => _tabBody(t),
            },
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [
          NavigationDestination(
            icon: _UnreadBadge(
              unread: _unread,
              mutes: _mutes,
              child: const Icon(Icons.chat_bubble_outline),
            ),
            selectedIcon: _UnreadBadge(
              unread: _unread,
              mutes: _mutes,
              child: const Icon(Icons.chat_bubble),
            ),
            label: l.tabInbox,
          ),
          NavigationDestination(
            icon: const Icon(Icons.hub_outlined),
            selectedIcon: const Icon(Icons.hub),
            label: l.tabNodes,
          ),
          NavigationDestination(
            icon: const Icon(Icons.map_outlined),
            selectedIcon: const Icon(Icons.map),
            label: l.tabMap,
          ),
          NavigationDestination(
            icon: const Icon(Icons.settings_input_antenna),
            label: l.tabRadios,
          ),
        ],
      ),
    );
  }

  Widget _tabBody(int tab) => switch (tab) {
    0 => InboxScreen(app: widget.app),
    1 => NodesScreen(app: widget.app),
    _ => RadiosScreen(app: widget.app, tiles: widget.tiles),
  };
}

/// The inbox icon with the number of unread messages outside muted
/// conversations.
class _UnreadBadge extends StatelessWidget {
  const _UnreadBadge({
    required this.unread,
    required this.mutes,
    required this.child,
  });

  final Stream<Map<String, int>> unread;
  final Stream<Map<String, DateTime>> mutes;
  final Widget child;

  @override
  Widget build(BuildContext context) => StreamBuilder<Map<String, int>>(
    stream: unread,
    builder: (context, u) => StreamBuilder<Map<String, DateTime>>(
      stream: mutes,
      builder: (context, m) {
        final now = DateTime.now();
        final muted = m.data ?? const {};
        var total = 0;
        for (final MapEntry(key: k, value: n) in (u.data ?? const {}).entries) {
          if (!mutedAt(muted[k], now)) total += n;
        }
        return Badge(
          isLabelVisible: total > 0,
          label: Text(total > 99 ? '99+' : '$total'),
          child: child,
        );
      },
    ),
  );
}
