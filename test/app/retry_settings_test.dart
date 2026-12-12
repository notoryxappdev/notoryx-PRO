import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/app/app_controller.dart';
import 'package:notoryx_pro/app/retry_policy.dart';
import 'package:notoryx_pro/store/mesh_store.dart';

void main() {
  late MeshStore store;
  setUp(() => store = MeshStore.memory());
  tearDown(() => store.close());

  test('saved retry counts come back on the next launch', () async {
    final first = AppController(store: store);
    await first.setRetries(direct: 6, flood: 0);
    expect(await store.preference(RetryPolicy.prefDirect), '6');
    expect(await store.preference(RetryPolicy.prefFlood), '0');

    final next = AppController(store: store);
    expect(next.retries.directAttempts, 3);
    await next.loadRetries();
    expect(next.retries.directAttempts, 6);
    expect(next.retries.floodAttempts, 0);
  });

  test('counts outside the offered ranges are pulled back in', () async {
    final app = AppController(store: store);
    await app.setRetries(direct: 0, flood: 99);
    expect(app.retries.directAttempts, RetryPolicy.directRange.min);
    expect(app.retries.floodAttempts, RetryPolicy.floodRange.max);

    await store.setPreference(RetryPolicy.prefDirect, '50');
    await store.setPreference(RetryPolicy.prefFlood, 'junk');
    final next = AppController(store: store);
    await next.loadRetries();
    expect(next.retries.directAttempts, RetryPolicy.directRange.max);
    expect(next.retries.floodAttempts, 2);
  });
}
