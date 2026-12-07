import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import 'preferences_recovery.dart';

/// Windows and Linux preferences store that merges each write into the file
/// as it is now.
///
/// The legacy plugin caches the whole file and rewrites it from that cache,
/// so two Dacx processes overwrite each other's keys. This store reads the
/// file fresh for every read and write. It uses the same file, JSON format
/// and `flutter.` key prefix as the legacy store.
class MergingPreferencesStore extends SharedPreferencesStorePlatform {
  MergingPreferencesStore({Future<File?> Function()? storeFile})
    : _storeFile = storeFile ?? PreferencesRecovery.defaultStoreFile;

  static const _defaultPrefix = 'flutter.';
  static const _renameRetries = 5;

  final Future<File?> Function() _storeFile;

  /// Last map read or written without error. Writes fall back to it when the
  /// file on disk cannot be decoded.
  Map<String, Object>? _lastGood;

  /// Writes run one after another so each one merges into the previous result.
  Future<void> _queue = Future<void>.value();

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

  static bool _matches(String key, PreferencesFilter filter) {
    final allowList = filter.allowList;
    return key.startsWith(filter.prefix) &&
        (allowList == null || allowList.contains(key));
  }

  Future<Map<String, Object>> _readFresh() async {
    final file = await _storeFile();
    if (file == null) return <String, Object>{};
    final map = _decode(file);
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
      // No await from here to the rename, so no other write in this isolate
      // can interleave with the read-modify-write.
      final map = _decodeForWrite(file);
      change(map);
      _writeAtomically(file, map);
      _lastGood = Map<String, Object>.of(map);
      return true;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: preferences write failed: $e');
      }
      return false;
    }
  }

  Map<String, Object> _decodeForWrite(File file) {
    try {
      return _decode(file);
    } on FormatException {
      return Map<String, Object>.of(_lastGood ?? const <String, Object>{});
    }
  }

  /// Returns a new map. Throws [FormatException] when the file is not a JSON
  /// object. A missing or empty file is an empty map.
  static Map<String, Object> _decode(File file) {
    if (!file.existsSync()) return <String, Object>{};
    final text = file.readAsStringSync();
    if (text.isEmpty) return <String, Object>{};
    final decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw const FormatException('Preferences file is not a JSON object.');
    }
    final map = <String, Object>{};
    decoded.forEach((key, value) {
      if (key is String && value != null) map[key] = value as Object;
    });
    return map;
  }

  static void _writeAtomically(File target, Map<String, Object> map) {
    target.parent.createSync(recursive: true);
    final temp = File(
      '${target.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      temp.writeAsStringSync(jsonEncode(map), flush: true);
      // Windows can refuse a rename while another process reads the target.
      for (var attempt = 0; ; attempt++) {
        try {
          temp.renameSync(target.path);
          break;
        } on FileSystemException {
          if (attempt >= _renameRetries) rethrow;
          sleep(const Duration(milliseconds: 20));
        }
      }
    } finally {
      if (temp.existsSync()) temp.deleteSync();
    }
  }
}
