import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scout_flutter/cache/ram_only_secure_cache.dart';

void main() {
  test('volatile cache expires text entries and reports snapshot counts', () {
    DateTime now = DateTime.utc(2026, 2, 17, 10, 0, 0);
    final RamOnlySecureCache cache = RamOnlySecureCache(nowProvider: () => now);

    cache.putText(
      key: 'device_id',
      value: 'scout-device',
      ttl: const Duration(seconds: 5),
    );
    expect(cache.getText('device_id'), 'scout-device');

    now = now.add(const Duration(seconds: 10));
    expect(cache.getText('device_id'), isNull);
    expect(cache.snapshot().totalEntries, 0);
  });

  test(
      'memory pressure purge removes sensitive bytes and keeps non-sensitive entries',
      () {
    final RamOnlySecureCache cache = RamOnlySecureCache();
    cache.putText(
      key: 'ui_hint',
      value: 'expanded',
      ttl: const Duration(minutes: 1),
      sensitive: false,
    );
    cache.putBytes(
      key: 'seed',
      value: Uint8List.fromList(<int>[9, 8, 7]),
      ttl: const Duration(minutes: 1),
      sensitive: true,
    );

    cache.setMemoryPressureActive(true);

    expect(cache.getBytes('seed'), isNull);
    expect(cache.getText('ui_hint'), 'expanded');
  });
}
