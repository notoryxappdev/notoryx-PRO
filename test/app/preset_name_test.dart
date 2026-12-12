import 'package:flutter_test/flutter_test.dart';
import 'package:notoryx_pro/app/regional_presets.dart';

void main() {
  test('presets that share settings are all named', () {
    expect(MeshCorePresets.nameFor(910.525, 62.5, 7, 5), 'Canada / USA');
  });

  test('one matching preset is named alone', () {
    expect(MeshCorePresets.nameFor(915.8, 250, 10, 5), 'Australia');
  });

  test('a local mesh is named when no suggested preset matches', () {
    expect(MeshCorePresets.nameFor(908.205, 62.5, 9, 8), 'Phoenix, Arizona');
  });

  test('unknown settings have no name', () {
    expect(MeshCorePresets.nameFor(901.0, 62.5, 7, 5), isNull);
  });
}
