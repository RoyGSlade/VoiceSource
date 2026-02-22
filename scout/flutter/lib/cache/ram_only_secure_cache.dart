import 'dart:typed_data';

typedef NowProvider = DateTime Function();

enum VolatileValueType { text, bytes }

class VolatileCacheSnapshot {
  const VolatileCacheSnapshot({
    required this.totalEntries,
    required this.sensitiveEntries,
    required this.expiredEntries,
    required this.memoryPressureActive,
  });

  final int totalEntries;
  final int sensitiveEntries;
  final int expiredEntries;
  final bool memoryPressureActive;
}

class RamOnlySecureCache {
  RamOnlySecureCache({
    NowProvider? nowProvider,
    this.maxEntries = 256,
  }) : _nowProvider = nowProvider ?? DateTime.now;

  final NowProvider _nowProvider;
  final int maxEntries;
  final Map<String, _CacheEntry> _entries = <String, _CacheEntry>{};
  bool _memoryPressureActive = false;

  bool get memoryPressureActive => _memoryPressureActive;

  void putText({
    required String key,
    required String value,
    required Duration ttl,
    bool sensitive = true,
  }) {
    _put(
      key: key,
      ttl: ttl,
      valueType: VolatileValueType.text,
      value: value,
      sensitive: sensitive,
    );
  }

  void putBytes({
    required String key,
    required Uint8List value,
    required Duration ttl,
    bool sensitive = true,
  }) {
    _put(
      key: key,
      ttl: ttl,
      valueType: VolatileValueType.bytes,
      value: Uint8List.fromList(value),
      sensitive: sensitive,
    );
  }

  String? getText(String key) {
    final _CacheEntry? entry = _getLive(key);
    if (entry == null || entry.valueType != VolatileValueType.text) {
      return null;
    }
    return entry.value as String;
  }

  Uint8List? getBytes(String key) {
    final _CacheEntry? entry = _getLive(key);
    if (entry == null || entry.valueType != VolatileValueType.bytes) {
      return null;
    }
    final Uint8List value = entry.value as Uint8List;
    return Uint8List.fromList(value);
  }

  bool delete(String key) {
    final _CacheEntry? removed = _entries.remove(key);
    if (removed != null) {
      removed.zeroize();
      return true;
    }
    return false;
  }

  int purgeExpired() {
    final DateTime now = _nowProvider();
    final List<String> toRemove = <String>[];
    for (final MapEntry<String, _CacheEntry> entry in _entries.entries) {
      if (entry.value.expiresAt.isBefore(now) ||
          entry.value.expiresAt.isAtSameMomentAs(now)) {
        toRemove.add(entry.key);
      }
    }
    for (final String key in toRemove) {
      delete(key);
    }
    return toRemove.length;
  }

  int purgeSensitiveEntries() {
    final List<String> toRemove = <String>[];
    for (final MapEntry<String, _CacheEntry> entry in _entries.entries) {
      if (entry.value.sensitive) {
        toRemove.add(entry.key);
      }
    }
    for (final String key in toRemove) {
      delete(key);
    }
    return toRemove.length;
  }

  void setMemoryPressureActive(bool active) {
    _memoryPressureActive = active;
    if (active) {
      purgeSensitiveEntries();
    }
  }

  void clear() {
    for (final _CacheEntry entry in _entries.values) {
      entry.zeroize();
    }
    _entries.clear();
  }

  VolatileCacheSnapshot snapshot() {
    final DateTime now = _nowProvider();
    int sensitiveEntries = 0;
    int expiredEntries = 0;
    for (final _CacheEntry entry in _entries.values) {
      if (entry.sensitive) {
        sensitiveEntries += 1;
      }
      if (entry.expiresAt.isBefore(now) ||
          entry.expiresAt.isAtSameMomentAs(now)) {
        expiredEntries += 1;
      }
    }
    return VolatileCacheSnapshot(
      totalEntries: _entries.length,
      sensitiveEntries: sensitiveEntries,
      expiredEntries: expiredEntries,
      memoryPressureActive: _memoryPressureActive,
    );
  }

  void _put({
    required String key,
    required Duration ttl,
    required VolatileValueType valueType,
    required Object value,
    required bool sensitive,
  }) {
    final String normalizedKey = key.trim();
    if (normalizedKey.isEmpty) {
      throw ArgumentError.value(key, 'key', 'key must be non-empty');
    }
    if (ttl <= Duration.zero) {
      throw ArgumentError.value(ttl, 'ttl', 'ttl must be greater than zero');
    }
    purgeExpired();
    if (_entries.length >= maxEntries && !_entries.containsKey(normalizedKey)) {
      _evictOldest();
    }
    delete(normalizedKey);
    _entries[normalizedKey] = _CacheEntry(
      key: normalizedKey,
      valueType: valueType,
      value: value,
      sensitive: sensitive,
      createdAt: _nowProvider(),
      expiresAt: _nowProvider().add(ttl),
    );
  }

  _CacheEntry? _getLive(String key) {
    final String normalizedKey = key.trim();
    if (normalizedKey.isEmpty) {
      return null;
    }
    final _CacheEntry? entry = _entries[normalizedKey];
    if (entry == null) {
      return null;
    }
    final DateTime now = _nowProvider();
    if (entry.expiresAt.isBefore(now) ||
        entry.expiresAt.isAtSameMomentAs(now)) {
      delete(normalizedKey);
      return null;
    }
    return entry;
  }

  void _evictOldest() {
    if (_entries.isEmpty) {
      return;
    }
    String? oldestKey;
    DateTime? oldestCreatedAt;
    for (final MapEntry<String, _CacheEntry> entry in _entries.entries) {
      if (oldestCreatedAt == null ||
          entry.value.createdAt.isBefore(oldestCreatedAt)) {
        oldestCreatedAt = entry.value.createdAt;
        oldestKey = entry.key;
      }
    }
    if (oldestKey != null) {
      delete(oldestKey);
    }
  }
}

class _CacheEntry {
  _CacheEntry({
    required this.key,
    required this.valueType,
    required this.value,
    required this.sensitive,
    required this.createdAt,
    required this.expiresAt,
  });

  final String key;
  final VolatileValueType valueType;
  Object value;
  final bool sensitive;
  final DateTime createdAt;
  final DateTime expiresAt;

  void zeroize() {
    if (valueType == VolatileValueType.bytes && value is Uint8List) {
      final Uint8List bytes = value as Uint8List;
      for (int idx = 0; idx < bytes.length; idx++) {
        bytes[idx] = 0;
      }
      value = Uint8List(0);
      return;
    }
    value = '';
  }
}
