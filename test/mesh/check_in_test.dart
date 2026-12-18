import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/mesh/check_in.dart';

void main() {
  final at = DateTime.utc(2026, 5, 4, 13, 7, 55);

  test('every status encodes and reads back', () {
    for (final s in CheckInStatus.values) {
      final text = CheckIn.encode(
        s.label,
        at,
        maxBytes: 200,
        position: (45.123456, -122.5),
        battery: 81,
      );
      expect(text, startsWith('[NOTORYX Check-in] ${s.label} | '));
      final c = CheckIn.tryParse(text)!;
      expect(c.status, s);
      expect(c.at, DateTime.utc(2026, 5, 4, 13, 7));
      expect(c.position, (45.12346, -122.5));
      expect(c.battery, 81);
      expect(c.isRequest, isFalse);
    }
  });

  test('the exact text is the shared format', () {
    expect(
      CheckIn.encode(CheckInStatus.ok.label, at, maxBytes: 200),
      "[NOTORYX Check-in] I'm OK | 2026-05-04 13:07 UTC",
    );
    expect(
      CheckIn.encode(
        CheckInStatus.atCamp.label,
        at,
        maxBytes: 200,
        position: (1.5, 2.25),
        battery: 101,
      ),
      '[NOTORYX Check-in] At camp | 2026-05-04 13:07 UTC | Pos 1.50000,2.25000',
    );
  });

  test('reads what the sister apps send', () {
    // The MeshCore sister app: title case, "Radio advert", battery.
    final core = CheckIn.tryParse(
      '[NOTORYX Check-in] Heading Back | 2026-05-04 13:07 UTC'
      ' | Radio advert 45.1235,-122.5000 (may be stale) | Battery 64%',
    )!;
    expect(core.status, CheckInStatus.headingBack);
    expect(core.position, (45.1235, -122.5));
    expect(core.battery, 64);
    // The Meshtastic sister app.
    final connect = CheckIn.tryParse(
      '[NOTORYX Check-in] Delayed | 2026-05-04 13:07 UTC | Pos 45.12346,-122.50000',
    )!;
    expect(connect.status, CheckInStatus.delayed);
    expect(connect.position, (45.12346, -122.5));
    // A release from before the rename.
    expect(
      CheckIn.tryParse(
        "[Bastion Check-in] I'm OK | 2026-05-04 13:07 UTC",
      )!.status,
      CheckInStatus.ok,
    );
  });

  test('unknown labels are kept; other text is not a check-in', () {
    final c = CheckIn.tryParse('[NOTORYX Check-in] On the ridge | nonsense')!;
    expect((c.status, c.label, c.at), (null, 'On the ridge', null));
    expect(CheckIn.tryParse("I'm OK"), isNull);
    expect(CheckIn.tryParse('[NOTORYX Check-in]'), isNull);
    expect(CheckIn.tryParse('MECP/3/L15'), isNull);
  });

  test('a request is recognised', () {
    final c = CheckIn.tryParse(CheckIn.request(at))!;
    expect(c.isRequest, isTrue);
    expect(c.status, isNull);
  });

  test('extras are dropped to fit a small radio limit', () {
    final full = CheckIn.encode(
      CheckInStatus.needHelp.label,
      at,
      maxBytes: 200,
      position: (45.5, -122.6),
      battery: 50,
    );
    final noBattery = CheckIn.encode(
      CheckInStatus.needHelp.label,
      at,
      maxBytes: utf8.encode(full).length - 1,
      position: (45.5, -122.6),
      battery: 50,
    );
    expect(noBattery, isNot(contains('Battery')));
    expect(noBattery, contains('Pos 45.50000'));
    final bare = CheckIn.encode(
      CheckInStatus.needHelp.label,
      at,
      maxBytes: 50,
      position: (45.5, -122.6),
      battery: 50,
    );
    expect(bare, '[NOTORYX Check-in] Need help | 2026-05-04 13:07 UTC');
    // A position of 0,0 is "no fix", not a place.
    expect(
      CheckIn.encode('Delayed', at, maxBytes: 200, position: (0, 0)),
      isNot(contains('Pos')),
    );
  });

  test('the SOS text says when there is no position', () {
    expect(
      sosText(at, maxBytes: 200),
      '[NOTORYX SOS] Need help | 2026-05-04 13:07 UTC | No position',
    );
    final withPos = sosText(at, maxBytes: 200, position: (45.5, -122.6));
    expect(withPos, contains('Pos 45.50000,-122.60000'));
    expect(isSosText(withPos), isTrue);
    expect(isSosText('[Bastion SOS] All clear'), isTrue);
    expect(isSosText('SOS'), isFalse);
  });
}
