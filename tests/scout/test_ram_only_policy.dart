import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scout_flutter/cache/ram_only_secure_cache.dart';

void main() {
  test(
    'ram-only cache stores and expires entries without disk persistence hooks',
    () {
      DateTime now = DateTime.utc(2026, 2, 17, 12, 0, 0);
      final RamOnlySecureCache cache = RamOnlySecureCache(
        nowProvider: () => now,
      );

      cache.putText(
        key: 'session_id',
        value: 'session-1',
        ttl: const Duration(minutes: 1),
      );
      expect(cache.getText('session_id'), 'session-1');

      now = now.add(const Duration(minutes: 2));
      expect(cache.getText('session_id'), isNull);
      expect(cache.snapshot().totalEntries, 0);
    },
  );

  test('memory pressure mode purges sensitive entries', () {
    final RamOnlySecureCache cache = RamOnlySecureCache();
    cache.putText(
      key: 'non_sensitive',
      value: 'ui-state',
      ttl: const Duration(minutes: 5),
      sensitive: false,
    );
    cache.putBytes(
      key: 'seed',
      value: Uint8List.fromList(<int>[1, 2, 3, 4]),
      ttl: const Duration(minutes: 5),
      sensitive: true,
    );

    cache.setMemoryPressureActive(true);

    expect(cache.getText('non_sensitive'), 'ui-state');
    expect(cache.getBytes('seed'), isNull);
  });
}
