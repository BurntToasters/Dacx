import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import 'preferences_recovery.dart';
import 'storage_file_lock.dart';

/// Windows and Linux preferences store that merges each write into the file
/// as it is now.
///
/// The legacy plugin caches the whole file and rewrites it from that cache,
/// so two Dacx processes overwrite each other's keys. This store reads the
/// file fresh for every read and write. It uses the same file, JSON format
/// and `flutter.` key prefix as the legacy store.
///
/// Reads and writes in this isolate are sequenced by [_queue]. The actual
/// read-modify-rename runs under a cross-process advisory sidecar lock, since
/// POSIX locks by themselves do not serialize two callers in one process.
class MergingPreferencesStore extends SharedPreferencesStorePlatform {
  MergingPreferencesStore({
    Future<File?> Function()? storeFile,
    this.lockDirectory,
  }) : _storeFile = storeFile ?? PreferencesRecovery.defaultStoreFile;

  static const _defaultPrefix = 'flutter.';

  /// Prefix used by the legacy plugin for every stored preference key.
  static const String keyPrefix = _defaultPrefix;

  /// The active store when main installed this implementation, or null when
  /// the platform uses a different backing store.
  static MergingPreferencesStore? get active {
    final store = SharedPreferencesStorePlatform.instance;
    return store is MergingPreferencesStore ? store : null;
  }

  final Future<File?> Function() _storeFile;

  /// Optional lock directory for tests and sandboxes. Production uses the
  /// persistent sidecar next to the preferences file.
  final String? lockDirectory;

  /// Last map read or written without error. Writes fall back to it when the
  /// file on disk cannot be decoded.
  Map<String, Object>? _lastGood;

  /// Writes run one after another so each one merges into the previous result.
  Future<void> _queue = Future<void>.value();

  /// Completes when every write issued so far has reached disk or failed.
  Future<void> flush() => _queue;

  @override
  Future<Map<String, Object>> getAll() {
    return getAllWithParameters(
      GetAllParameters(filter: PreferencesFilter(prefix: _defaultPrefix)),
    );
  }

  @override
  Future<Map<String, Object>> getAllWithPrefix(String prefix) {
    return getAllWithParameters(
      GetAllParameters(filter: PreferencesFilter(prefix: prefix)),
    );
  }

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    final filter = parameters.filter;
    // Writes issued before this read must land first, or a reload would
    // drop a value the caller has already set.
    await _queue;
    final all = await _readFresh();
    all.removeWhere((key, _) => !_matches(key, filter));
    return all;
  }

  @override
  Future<bool> clear() {
    return clearWithParameters(
      ClearParameters(filter: PreferencesFilter(prefix: _defaultPrefix)),
    );
  }

  @override
  Future<bool> clearWithPrefix(String prefix) {
    return clearWithParameters(
      ClearParameters(filter: PreferencesFilter(prefix: prefix)),
    );
  }

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) {
    final filter = parameters.filter;
    return _mutate((map) => map.removeWhere((key, _) => _matches(key, filter)));
  }

  @override
  Future<bool> remove(String key) {
    return _mutate((map) {
      map.remove(key);
    });
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) {
    return _mutate((map) {
      map[key] = value;
    });
  }

  /// Applies [change] to the current value of [key] under the same
  /// cross-process lock as a normal write, against the file as it is now.
  ///
  /// A null result removes the key. The returned [previous] and [value] are
  /// the raw stored value before and after the change. [ok] is false when the
  /// lock or write failed; callers must not treat the change as durable then.
  Future<({bool ok, Object? previous, Object? value})> updateValue(
    String key,
    Object? Function(Object? current) change,
  ) {
    Object? previous;
    Object? value;
    final result = _queue.then((_) async {
      final ok = await _applyChange((map) {
        previous = map[key];
        final next = change(previous);
        value = next;
        if (next == null) {
          map.remove(key);
        } else {
          map[key] = next;
        }
      });
      return (ok: ok, previous: previous, value: value);
    });
    _queue = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  static bool _matches(String key, PreferencesFilter filter) {
    final allowList = filter.allowList;
    return key.startsWith(filter.prefix) &&
        (allowList == null || allowList.contains(key));
  }

  Future<Map<String, Object>> _readFresh() async {
    final file = await _storeFile();
    if (file == null) return <String, Object>{};
    final map = AtomicJsonFile.decode(file);
    _lastGood = Map<String, Object>.of(map);
    return map;
  }

  Future<bool> _mutate(void Function(Map<String, Object> map) change) {
    final result = _queue.then((_) => _applyChange(change));
    _queue = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<bool> _applyChange(
    void Function(Map<String, Object> map) change,
  ) async {
    try {
      final file = await _storeFile();
      if (file == null) return false;
      final map = await AtomicJsonFile(
        file,
        lockDirectory: lockDirectory,
      ).mutate(change, fallback: _lastGood);
      _lastGood = Map<String, Object>.of(map);
      return true;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: preferences write failed: $e');
      }
      return false;
    }
  }
}
