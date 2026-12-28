import 'dart:convert';
import 'dart:io';

import 'storage_file_lock.dart';

class ResumeEntry {
  final int positionMs;
  final int lastAccessMs;
  const ResumeEntry({required this.positionMs, required this.lastAccessMs});
}

abstract class ResumePositionStore {
  /// Throws when saved entries exist but cannot be read. An empty result would
  /// make the next save replace them all.
  Map<String, ResumeEntry> load();

  Future<Map<String, ResumeEntry>> save(
    Map<String, ResumeEntry> entries, {
    Set<String> removed = const {},
  });

  /// Updates access timestamps for entries that already exist. The current
  /// disk position is always preserved; a stale cache may advance the LRU
  /// timestamp but must never roll `positionMs` back. A touch must never create
  /// a key, so a stale window cannot reinsert history another window cleared.
  Future<Map<String, ResumeEntry>> touch(
    Map<String, ResumeEntry> entries,
  ) async {
    final current = load();
    final newer = <String, ResumeEntry>{};
    entries.forEach((key, local) {
      final disk = current[key];
      if (disk != null && local.lastAccessMs >= disk.lastAccessMs) {
        newer[key] = ResumeEntry(
          positionMs: disk.positionMs,
          lastAccessMs: local.lastAccessMs,
        );
      }
    });
    if (newer.isEmpty) return current;
    return save(newer);
  }

  Future<void> clear();

  static Map<String, ResumeEntry> decode(String? raw) {
    if (raw == null || raw.isEmpty) return <String, ResumeEntry>{};
    try {
      var decoded = jsonDecode(raw);
      if (decoded is Map && decoded['entries'] is Map) {
        decoded = decoded['entries'];
      }
      if (decoded is! Map) return <String, ResumeEntry>{};
      final result = <String, ResumeEntry>{};
      decoded.forEach((key, value) {
        if (key is String && value is Map) {
          final p = value['p'];
          final t = value['t'];
          if (p is int && p > 0 && t is int && t > 0) {
            result[key] = ResumeEntry(positionMs: p, lastAccessMs: t);
          }
        }
      });
      return result;
    } catch (_) {
      return <String, ResumeEntry>{};
    }
  }

  static Map<String, Map<String, int>> encodeEntries(
    Map<String, ResumeEntry> entries,
  ) => {
    for (final entry in entries.entries)
      entry.key: {'p': entry.value.positionMs, 't': entry.value.lastAccessMs},
  };
}

class FileResumePositionStore implements ResumePositionStore {
  FileResumePositionStore(
    this.path, {
    this.maxEntries = 100,
    this.lockDirectory,
  });

  final String path;
  final int maxEntries;

  /// Optional lock directory for tests and sandboxes. Production uses the
  /// persistent sidecar next to the resume file.
  final String? lockDirectory;

  @override
  Map<String, ResumeEntry> load() {
    final file = File(path);
    if (!file.existsSync()) return <String, ResumeEntry>{};
    // Damaged text counts as empty, so it is decoded without throwing.
    return ResumePositionStore.decode(
      utf8.decode(file.readAsBytesSync(), allowMalformed: true),
    );
  }

  @override
  Future<Map<String, ResumeEntry>> save(
    Map<String, ResumeEntry> entries, {
    Set<String> removed = const {},
  }) {
    return _withLock(() {
      final merged = _retry(load)
        ..removeWhere((key, _) => removed.contains(key));
      entries.forEach((key, local) {
        final disk = merged[key];
        if (disk == null || local.lastAccessMs >= disk.lastAccessMs) {
          merged[key] = local;
        }
      });
      _prune(merged);
      _write(merged);
      return merged;
    });
  }

  @override
  Future<Map<String, ResumeEntry>> touch(Map<String, ResumeEntry> entries) {
    return _withLock(() {
      final merged = _retry(load);
      var changed = false;
      entries.forEach((key, local) {
        final disk = merged[key];
        if (disk != null && local.lastAccessMs >= disk.lastAccessMs) {
          merged[key] = ResumeEntry(
            positionMs: disk.positionMs,
            lastAccessMs: local.lastAccessMs,
          );
          changed = true;
        }
      });
      if (changed) _write(merged);
      return merged;
    });
  }

  @override
  Future<void> clear() {
    return _withLock(() {
      final file = File(path);
      if (file.existsSync()) _retry(file.deleteSync);
    });
  }

  /// Windows can refuse access while another process uses the file.
  T _retry<T>(T Function() access) {
    for (var attempt = 0; ; attempt++) {
      try {
        return access();
      } on FileSystemException {
        if (attempt >= 5) rethrow;
        sleep(const Duration(milliseconds: 20));
      }
    }
  }

  void _prune(Map<String, ResumeEntry> merged) {
    if (merged.length <= maxEntries) return;
    final ordered = merged.entries.toList()
      ..sort((a, b) => a.value.lastAccessMs.compareTo(b.value.lastAccessMs));
    final overflow = merged.length - maxEntries;
    for (var i = 0; i < overflow; i++) {
      merged.remove(ordered[i].key);
    }
  }

  void _write(Map<String, ResumeEntry> entries) {
    AtomicJsonFile.writeAtomically(File(path), <String, Object>{
      'v': 1,
      'entries': ResumePositionStore.encodeEntries(entries),
    });
  }

  Future<T> _withLock<T>(T Function() body) {
    return StorageFileLock.withLock(
      path,
      () async => body(),
      lockDirectory: lockDirectory,
    );
  }
}
