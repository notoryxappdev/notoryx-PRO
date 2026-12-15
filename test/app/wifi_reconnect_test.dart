import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/app/app_controller.dart';
import 'package:notoryx_pro/app/radio_target.dart';
import 'package:notoryx_pro/app/saved_wifi_radios.dart';
import 'package:notoryx_pro/mesh/model.dart';
import 'package:notoryx_pro/radio/radio.dart';
import 'package:notoryx_pro/store/mesh_store.dart';

import '../support/scripted_meshtastic.dart';

/// One scripted node per address, numbered by host so a radio keeps its
/// identity across controllers.
class HostLinks extends LinkFactory {
  final created = <String>[];

  @override
  RadioLink create(RadioTarget target, {ConnectionLog? log}) {
    created.add(target.address);
    final host = (target as TcpTarget).host;
    return ScriptedMeshtasticLink(myNode: 0xa1b2c300 + host.codeUnitAt(0));
  }
}

TcpTarget node(String host, {int? port}) =>
    TcpTarget(host: host, port: port, protocol: RadioProtocol.meshtastic);

void main() {
  late MeshStore store;
  late HostLinks links;
  late AppController app;

  setUp(() {
    store = MeshStore.memory();
    links = HostLinks();
    app = AppController(store: store, links: links);
  });

  tearDown(() async {
    await app.shutdown();
    await store.close();
  });

  Future<List<String>> saved() async => [
    for (final t in await app.savedWifi.all()) t.address,
  ];

  test('a Wi-Fi radio is remembered until the person disconnects it', () async {
    final a = await app.connect(node('a', port: 5102));
    await app.connect(node('b'));
    expect(await saved(), ['tcp:a:5102', 'tcp:b:4403']);

    // Closing the app disconnects without forgetting.
    await app.disconnectAll();
    expect(await saved(), ['tcp:a:5102', 'tcp:b:4403']);

    final again = await app.connect(node('a', port: 5102));
    expect(await saved(), ['tcp:b:4403', 'tcp:a:5102']);
    await app.disconnectAndForget(again);
    expect(await saved(), ['tcp:b:4403']);
    expect(a.radio, isNotNull);
  });

  test('saved radios reconnect when the app opens', () async {
    await app.connect(node('a', port: 5102));
    await app.connect(node('b'));
    await app.disconnectAll();

    final reopened = AppController(store: store, links: HostLinks());
    addTearDown(reopened.shutdown);
    await reopened.reconnectSavedWifi();
    await pumpEventQueue();
    expect(
      [for (final c in reopened.connections) c.target.address],
      ['tcp:a:5102', 'tcp:b:4403'],
    );
  });

  test('reconnecting stops at the radio limit', () async {
    for (final host in ['a', 'b', 'c', 'd']) {
      await app.connect(node(host));
    }
    await app.disconnectAll();
    await app.connect(node('e'));
    await app.disconnectAll();
    expect(await saved(), hasLength(AppController.maxRadios + 1));

    final reopened = AppController(store: store, links: HostLinks());
    addTearDown(reopened.shutdown);
    await reopened.reconnectSavedWifi();
    await pumpEventQueue();
    expect(reopened.connections, hasLength(AppController.maxRadios));
  });

  test('nothing reconnects when the toggle is off', () async {
    await app.connect(node('a'));
    await app.disconnectAll();
    await app.savedWifi.setAutoReconnect(false);
    expect(await app.savedWifi.autoReconnect(), isFalse);

    final reopenedLinks = HostLinks();
    final reopened = AppController(store: store, links: reopenedLinks);
    addTearDown(reopened.shutdown);
    await reopened.reconnectSavedWifi();
    await pumpEventQueue();
    expect(reopened.connections, isEmpty);
    expect(reopenedLinks.created, isEmpty);
  });

  test('reconnecting skips radios already connected', () async {
    await app.connect(node('a'));
    links.created.clear();
    await app.reconnectSavedWifi();
    await pumpEventQueue();
    expect(links.created, isEmpty);
    expect(app.connections, hasLength(1));
  });

  test('unreadable saved entries are skipped', () async {
    await store.setPreference(
      SavedWifiRadios.listPref,
      '[{"host":"ok","protocol":"meshcore"},{"host":""},'
      '{"host":"x","port":70000,"protocol":"meshcore"},7]',
    );
    expect(await saved(), ['tcp:ok:5000']);
    await store.setPreference(SavedWifiRadios.listPref, 'not json');
    expect(await saved(), isEmpty);
  });

  test('clear all chats keeps connected radios and forgets the rest', () async {
    final a = await app.connect(node('a'));
    final b = await app.connect(node('b'));
    final ida = a.radio!.id;
    final idb = b.radio!.id;
    await b.sendText(ChannelConversation(idb, 0), 'hi');
    await a.sendText(ChannelConversation(ida, 0), 'old');
    await store.setPreference('channel_copy_v1:$ida', 'x');
    await store.setPreference('status_history_v1:$ida:!0001', 'x');
    await store.setPreference('channel_copy_v1:$idb', 'y');
    await store.setPreference('unrelated', 'z');
    expect(await store.conversations(), isNotEmpty);

    await app.disconnect(a);
    await app.clearAllChats();

    expect(await store.conversations(), isEmpty);
    expect([for (final r in await store.radios()) r.id], [idb]);
    expect(await store.channels(ida), isEmpty);
    expect(await store.channels(idb), isNotEmpty);
    expect(await store.preference('channel_copy_v1:$ida'), isNull);
    expect(await store.preference('status_history_v1:$ida:!0001'), isNull);
    expect(await store.preference('channel_copy_v1:$idb'), 'y');
    expect(await store.preference('unrelated'), 'z');
    expect(await saved(), ['tcp:b:4403']);
  });
}
