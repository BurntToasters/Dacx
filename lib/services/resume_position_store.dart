import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'resume_position_file_store.dart';
import 'settings/safe_prefs.dart';

export 'resume_position_file_store.dart';

class PrefsResumePositionStore implements ResumePositionStore {
  PrefsResumePositionStore(this._prefs);

  static const key = 'resume_positions_v2';

  final SharedPreferences _prefs;

  @override
  Map<String, ResumeEntry> load() =>
      ResumePositionStore.decode(_prefs.stringOrNull(key));

  @override
  Future<Map<String, ResumeEntry>> save(
    Map<String, ResumeEntry> entries, {
    Set<String> removed = const {},
  }) async {
    final merged = load()..removeWhere((key, _) => removed.contains(key));
    entries.forEach((key, local) {
      final disk = merged[key];
      if (disk == null || local.lastAccessMs >= disk.lastAccessMs) {
        merged[key] = local;
      }
    });
    await _write(merged);
    return merged;
  }

  @override
  Future<Map<String, ResumeEntry>> touch(
    Map<String, ResumeEntry> entries,
  ) async {
    final merged = load();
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
    if (changed) await _write(merged);
    return merged;
  }

  Future<void> _write(Map<String, ResumeEntry> entries) async {
    final bool ok;
    if (entries.isEmpty) {
      ok = await _prefs.remove(key);
    } else {
      ok = await _prefs.setString(
        key,
        jsonEncode(ResumePositionStore.encodeEntries(entries)),
      );
    }
    if (!ok) {
      throw StateError('Resume positions could not be written.');
    }
  }

  @override
  Future<void> clear() async {
    final removed = await _prefs.remove(key);
    if (!removed) {
      throw StateError('Resume positions could not be cleared.');
    }
  }
}
