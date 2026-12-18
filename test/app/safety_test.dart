import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/app/message_alerts.dart';
import 'package:notoryx_pro/app/safety.dart';
import 'package:notoryx_pro/mesh/check_in.dart';
import 'package:notoryx_pro/mesh/model.dart';
import 'package:notoryx_pro/store/mesh_store.dart';

class FakeNotifier implements Notifier {
  final shown = <(String, String, String)>[];
  @override
  Future<bool> init() async => true;
  @override
  Future<bool> requestPermission() async => true;
  @override
  Future<void> show({
    required int id,
    required String title,
    required String body,
    required String payload,
  }) async => shown.add((title, body, payload));
  @override
  Future<void> showBeacon({
    required int id,
    required String title,
    required String body,
    required String stopLabel,
    required String payload,
  }) async {}
  @override
  Future<void> cancel(int id) async {}
  @override
  Stream<String> get taps => const Stream.empty();
  @override
  Future<void> keepAlive(
    bool on, {
    String title = '',
    String body = '',
  }) async {}
}

final texts = SafetyTexts(
  reminderTitle: 'check in',
  reminderBody: 'open safety',
  overdueTitle: (n) => '$n overdue',
  overdueBody: (m) => 'silent $m',
  requestTitle: (n) => '$n asks',
  requestBody: 'answer',
);

void main() {
  // One trip contact on each mesh: a trip can mix them.
  final mt = RadioId.meshtastic(0xa1b2c3d4);
  final mc = RadioId.meshcore('ab' * 32);
  final hut = DirectConversation(mt, NodeKey.meshtastic(0x11223344));
  final camp = DirectConversation(mc, NodeKey.meshcore('cd' * 32));

  late MeshStore store;
  late List<(Conversation, String)> sent;
  late Set<RadioId> offline;
  late FakeNotifier notifier;
  late DateTime now;

  SafetyService service() => SafetyService(
    store: store,
    send: (c, text) async {
      if (offline.contains(c.radioId)) return false;
      sent.add((c, text));
      return true;
    },
    status: (c) async => offline.contains(c.radioId)
        ? null
        : (
            position: (45.5, -122.6),
            battery: 77,
            maxBytes: c.radioId == mc ? 150 : 200,
          ),
    notifier: notifier,
    now: () => now,
  )..texts = texts;

  Future<void> hear(DirectConversation c, String text) async {
    await store.addMessage(
      Message(
        conversation: c,
        text: text,
        outgoing: false,
        sentAt: now,
        receivedAt: now,
        delivery: const Received(),
        from: c.node,
      ),
    );
    await Future<void>.delayed(Duration.zero);
  }

  setUp(() {
    store = MeshStore.memory();
    sent = [];
    offline = {};
    notifier = FakeNotifier();
    now = DateTime(2026, 5, 4, 9);
  });
  tearDown(() => store.close());

  test('one tap sends the status to every contact on both meshes', () async {
    final s = service();
    await s.start();
    await s.addMember(hut);
    await s.addMember(camp);
    final done = await s.checkIn(CheckInStatus.pickMeUp);
    expect(done.reached, 2);
    expect(sent.map((e) => e.$1), [hut, camp]);
    for (final (_, text) in sent) {
      final c = CheckIn.tryParse(text)!;
      expect(c.status, CheckInStatus.pickMeUp);
      expect(c.position, (45.5, -122.6));
      expect(c.battery, 77);
    }
    expect(s.lastCheckIn!.label, 'Pick me up');
    s.dispose();
  });

  test('a radio that is not connected is reported, not hidden', () async {
    final s = service();
    await s.start();
    await s.addMember(hut);
    await s.addMember(camp);
    offline = {mc};
    final done = await s.checkIn(CheckInStatus.ok);
    expect(
      (done.reached, done.sent[hut.key], done.sent[camp.key]),
      (1, true, false),
    );
    s.dispose();
  });

  test('a trip holds at most six contacts', () async {
    final s = service();
    await s.start();
    for (var i = 0; i < TripPlan.maxMembers; i++) {
      expect(
        await s.addMember(DirectConversation(mt, NodeKey.meshtastic(100 + i))),
        isTrue,
      );
    }
    expect(await s.addMember(hut), isFalse);
    s.dispose();
  });

  test('incoming check-ins from either sister format are tracked', () async {
    final s = service();
    await s.start();
    await s.addMember(hut);
    await s.addMember(camp);
    await hear(hut, '[NOTORYX Check-in] At camp | 2026-05-04 16:00 UTC');
    await hear(
      camp,
      '[NOTORYX Check-in] Heading Back | 2026-05-04 16:00 UTC'
      ' | Radio advert 45.1000,-122.2000 (may be stale)',
    );
    expect(s.heard[hut.key]!.label, 'At camp');
    expect(s.heard[camp.key]!.label, 'Heading Back');
    // Someone who is not a trip contact is ignored.
    await hear(
      DirectConversation(mt, NodeKey.meshtastic(9)),
      "[NOTORYX Check-in] I'm OK | 2026-05-04 16:00 UTC",
    );
    expect(s.heard, hasLength(2));
    s.dispose();
  });

  test('a silent contact is overdue once, until heard again', () async {
    final s = service();
    await s.start();
    await s.addMember(hut);
    await s.addMember(camp);
    await s.setOverdue(60);
    // Before the trip starts nobody is overdue, however long ago.
    now = now.add(const Duration(hours: 5));
    await s.tick();
    expect(s.overdue, isEmpty);
    await s.startTrip();
    now = now.add(const Duration(minutes: 59));
    await s.tick();
    expect(s.overdue, isEmpty);
    await hear(camp, 'all good here');
    now = now.add(const Duration(minutes: 2));
    await s.tick();
    expect(s.overdue, [hut]);
    expect(notifier.shown, hasLength(1));
    expect(notifier.shown.single.$2, 'silent 60');
    expect(notifier.shown.single.$3, hut.key);
    await s.tick();
    expect(notifier.shown, hasLength(1), reason: 'alerted once');
    // Heard again: no longer overdue, and a later silence alerts again.
    await hear(hut, "[NOTORYX Check-in] I'm OK | 2026-05-04 16:00 UTC");
    expect(s.overdue, isEmpty);
    now = now.add(const Duration(minutes: 61));
    await s.tick();
    expect(s.overdue, containsAll([hut, camp]));
    expect(notifier.shown, hasLength(3));
    await s.stopTrip();
    expect(s.overdue, isEmpty);
    s.dispose();
  });

  test('overdue alerts can be turned off', () async {
    final s = service();
    await s.start();
    await s.addMember(hut);
    await s.setOverdue(0);
    await s.startTrip();
    now = now.add(const Duration(days: 1));
    await s.tick();
    expect(s.overdue, isEmpty);
    expect(notifier.shown, isEmpty);
    s.dispose();
  });

  test('I am reminded to check in, once per missed check-in', () async {
    final s = service();
    await s.start();
    await s.addMember(hut);
    await s.setOverdue(0);
    await s.setReminder(30);
    await s.startTrip();
    now = now.add(const Duration(minutes: 31));
    await s.tick();
    await s.tick();
    expect(notifier.shown.map((n) => n.$1), ['check in']);
    await s.checkIn(CheckInStatus.ok);
    now = now.add(const Duration(minutes: 29));
    await s.tick();
    expect(notifier.shown, hasLength(1));
    now = now.add(const Duration(minutes: 2));
    await s.tick();
    expect(notifier.shown, hasLength(2));
    s.dispose();
  });

  test('"Are you OK?" shows who answered and who has not', () async {
    final s = service();
    await s.start();
    await s.addMember(hut);
    await s.addMember(camp);
    // Something heard before the sweep is not an answer to it.
    await hear(hut, 'earlier chatter');
    now = now.add(const Duration(minutes: 1));
    final asked = await s.askAll();
    expect(asked.reached, 2);
    expect(sent.map((e) => CheckIn.tryParse(e.$2)!.isRequest), [true, true]);
    expect(s.answers, {hut: null, camp: null});
    now = now.add(const Duration(minutes: 3));
    await hear(camp, '[NOTORYX Check-in] Delayed | 2026-05-04 16:04 UTC');
    expect(s.answers[hut], isNull);
    expect(s.answers[camp]!.label, 'Delayed');
    await hear(hut, 'yes fine');
    expect(s.answers[hut]!.label, isNull, reason: 'a plain reply counts');
    await s.clearSweep();
    expect(s.answers, isEmpty);
    s.dispose();
  });

  test('a request from someone alerts me until I check in', () async {
    final s = service();
    await s.start();
    await s.addMember(hut);
    await hear(hut, CheckIn.request(now));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(s.asked.keys, [hut.key]);
    expect(notifier.shown.single.$2, 'answer');
    expect(s.heard[hut.key]!.label, isNull, reason: 'a request is no status');
    await s.checkIn(CheckInStatus.ok);
    expect(s.asked, isEmpty);
    s.dispose();
  });

  test('everything is still there after a restart', () async {
    final a = service();
    await a.start();
    await a.addMember(hut);
    await a.addMember(camp);
    await a.setReminder(120);
    await a.startTrip();
    await a.checkIn(CheckInStatus.delayed);
    await a.askAll();
    await hear(camp, '[NOTORYX Check-in] At camp | 2026-05-04 16:00 UTC');
    a.dispose();

    final b = service();
    await b.load();
    expect(b.plan.members, [hut, camp]);
    expect((b.plan.active, b.plan.reminderMinutes), (true, 120));
    expect(b.lastCheckIn!.label, 'Delayed');
    expect(b.heard[camp.key]!.label, 'At camp');
    expect(b.answers[camp]!.label, 'At camp');
    expect(b.answers[hut], isNull);
    b.dispose();
  });

  test('alerts already shown are not repeated after a restart', () async {
    final a = service();
    await a.start();
    await a.addMember(hut);
    await a.setReminder(30);
    await a.setOverdue(60);
    await a.startTrip();
    now = now.add(const Duration(minutes: 61));
    await a.tick();
    expect(notifier.shown, hasLength(2));
    expect(notifier.shown.first.$1, 'check in');
    a.dispose();

    final b = service();
    await b.start();
    await b.tick();
    await b.tick();
    expect(notifier.shown, hasLength(2), reason: 'no second round');
    expect(b.overdue, [hut], reason: 'still listed as overdue');
    // Hearing from them and going quiet again alerts again.
    await hear(hut, 'all good');
    now = now.add(const Duration(minutes: 61));
    await b.tick();
    expect(notifier.shown, hasLength(3));
    b.dispose();
  });
}
