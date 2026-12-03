import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'app/app_controller.dart';
import 'app/retry_policy.dart';
import 'app/app_lock.dart';
import 'app/message_alerts.dart';
import 'app/heard_cleanup.dart';
import 'store/database_vault.dart';
import 'store/mesh_store.dart';
import 'ui/app.dart';
import 'ui/encryption_tile.dart';
import 'ui/map_tiles.dart';
import 'ui/themes.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final dir = await getApplicationSupportDirectory();
  final file = File('${dir.path}/notoryx_pro.sqlite');
  final vault = DatabaseVault(file, SecureKeyVault());
  final String? key;
  try {
    await vault.applyDefault();
    key = await vault.prepare();
  } on DatabaseKeyMissing {
    runApp(KeyMissingApp(vault: vault));
    return;
  }
  final store = MeshStore.open(file, key: key);
  await HeardCleanup.runOnce(store);
  final tiles = await MapTiles.create();
  final notifier = SystemNotifier();
  await notifier.init();
  final theme = await ThemeChoice.load(store);
  final lock = await LockSettings.load(store);
  final directStr = await store.preference(RetryPolicy.prefDirect);
  final floodStr = await store.preference(RetryPolicy.prefFlood);
  final retries = RetryPolicy(
    directAttempts: int.tryParse(directStr ?? '') ?? 3,
    floodAttempts: int.tryParse(floodStr ?? '') ?? 2,
  );
  final app = AppController(store: store, notifier: notifier, retries: retries);
  // Started here rather than by a screen, so it records from launch.
  await app.timeline.start();
  runApp(
    NotoryxProApp(
      app: app,
      tiles: tiles,
      initialTheme: theme,
      auth: SystemDeviceAuth(),
      vault: vault,
      startLocked: lock.on,
    ),
  );
}
