import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../models/playable_source.dart';
import '../models/update_channel.dart';
import '../playback/advanced_playback_models.dart';
import '../playback/bookmark_retention_policy.dart';
import '../playback/playback_mix_policy.dart';
import 'app_exit_hooks.dart';
import 'bookmark_service.dart';
import 'instance_mode_service.dart';
import 'merging_preferences_store.dart';
import 'path_probe.dart';
import 'resume_position_store.dart';
import 'settings/safe_prefs.dart';
import 'storage_file_lock.dart';
import 'window_metrics.dart';

part 'settings/settings_host.dart';
part 'settings/settings_keys.dart';
part 'settings/advanced_playback_settings.dart';
part 'settings/subtitle_settings.dart';
part 'settings/recent_files_settings.dart';
part 'settings/resume_settings.dart';

enum AccentColor {
  blueGrey(Colors.blueGrey),
  blue(Colors.blue),
  teal(Colors.teal),
  purple(Colors.purple),
  red(Colors.red),
  orange(Colors.orange),
  green(Colors.green),
  pink(Colors.pink);

  final Color color;
  const AccentColor(this.color);
}

enum LoopMode {
  none,
  single,
  loop;

  String get label => switch (this) {
    LoopMode.none => 'Off',
    LoopMode.single => 'Single',
    LoopMode.loop => 'Loop',
  };
}

class SettingsService extends _SettingsHost
    with
        _AdvancedPlaybackSettings,
        _SubtitleSettings,
        _RecentFilesSettings,
        _ResumeSettings {
  @override
  final SharedPreferences _prefs;

  SettingsService(this._prefs, {ResumePositionStore? resumeStore})
    : _resumeStore = resumeStore ?? PrefsResumePositionStore(_prefs) {
    _startSchemaMigrations();
    _migrateResumePositionsToStore();
    AppExitHooks.add(flushPendingWrites);
  }

  @override
  final ResumePositionStore _resumeStore;

  @override
  void dispose() {
    AppExitHooks.remove(flushPendingWrites);
    _pendingWriteTimer?.cancel();
    _pendingWriteTimer = null;
    unawaited(_writePending());
    _resumePersistTimer?.cancel();
    _resumePersistTimer = null;
    unawaited(_persistResumePositions());
    unawaited(_persistSchemaMigrations());
    unawaited(_flushRecentFilesWrites());
    super.dispose();
  }

  final Map<String, Object> _pendingWrites = {};
  Timer? _pendingWriteTimer;
  Future<void>? _pendingWriteInFlight;
  Object? _settingsPersistenceError;

  /// Last deferred-write error, if the most recent attempt failed. Failed
  /// values stay queued (unless a newer value replaced them) and the next
  /// flush retries them.
  Object? get settingsPersistenceError => _settingsPersistenceError;

  /// True while a deferred write is waiting for a retry.
  bool get hasPendingSettingsWrites => _pendingWrites.isNotEmpty;

  void _deferWrite(String key, Object value) {
    _pendingWrites[key] = value;
    _pendingWriteTimer?.cancel();
    _pendingWriteTimer = Timer(_resumePersistDebounce, () {
      _pendingWriteTimer = null;
      unawaited(_writePending());
    });
  }

  Future<void> _writePending() {
    final inFlight = _pendingWriteInFlight;
    if (inFlight != null) return inFlight;
    if (_pendingWrites.isEmpty) return Future<void>.value();
    final tracked = _drainPendingWrites().whenComplete(() {
      _pendingWriteInFlight = null;
    });
    _pendingWriteInFlight = tracked;
    return tracked;
  }

  Future<void> _drainPendingWrites() async {
    final retry = <String, Object>{};
    Object? firstError;
    StackTrace? firstStack;

    // Only one batch may reach the platform at a time. Changes made while it
    // is awaiting completion belong to the same drain, not a competing write.
    while (_pendingWrites.isNotEmpty) {
      _pendingWriteTimer?.cancel();
      _pendingWriteTimer = null;
      final batch = Map<String, Object>.of(_pendingWrites);
      _pendingWrites.clear();
      // A value queued after the failed snapshot supersedes that snapshot,
      // even if the newer write also fails.
      batch.keys.forEach(retry.remove);
      final writes = <String, Future<bool>>{};
      final failed = <String, Object>{};
      batch.forEach((key, value) {
        try {
          writes[key] = switch (value) {
            final double v => _prefs.setDouble(key, v),
            final int v => _prefs.setInt(key, v),
            final String v => _prefs.setString(key, v),
            final bool v => _prefs.setBool(key, v),
            _ => Future<bool>.value(false),
          };
        } catch (error) {
          failed[key] = error;
        }
      });

      if (writes.isNotEmpty) {
        try {
          final results = await Future.wait(writes.values);
          var index = 0;
          for (final key in writes.keys) {
            if (!results[index++]) {
              failed[key] = StateError('Deferred settings write failed.');
            }
          }
        } catch (error, stack) {
          // Future.wait reports only the first error. Retry every value in
          // this batch unless a newer value was queued for the same key.
          for (final key in writes.keys) {
            failed.putIfAbsent(key, () => error);
          }
          firstError ??= error;
          firstStack ??= stack;
        }
      }

      if (failed.isNotEmpty) {
        failed.forEach((key, error) {
          if (!_pendingWrites.containsKey(key)) {
            retry[key] = batch[key]!;
          }
          firstError ??= error;
          firstStack ??= StackTrace.current;
        });
        // Drain values that were queued while this batch was failing, so a
        // newer value still lands in the same flush. Do not immediately retry
        // the failed snapshot itself.
        if (_pendingWrites.isNotEmpty) continue;
        break;
      }
      if (retry.isEmpty) _settingsPersistenceError = null;
    }

    if (retry.isNotEmpty) {
      retry.forEach((key, value) {
        if (!_pendingWrites.containsKey(key)) {
          _pendingWrites[key] = value;
        }
      });
      // Never spin on a failing platform inside one flush. The queued values
      // stay observable through hasPendingSettingsWrites and the next explicit
      // flush or edit retries them. A failure superseded by a newer value that
      // succeeded is not reported.
      _recordSettingsPersistenceError(
        firstError ?? StateError('Deferred settings write failed.'),
        firstStack ?? StackTrace.current,
      );
    }
  }

  void _recordSettingsPersistenceError(Object error, StackTrace stack) {
    _settingsPersistenceError = error;
    if (kDebugMode) {
      debugPrint('Dacx: deferred settings write failed: $error');
    }
  }

  Future<void> flushPendingWrites() async {
    do {
      _pendingWriteTimer?.cancel();
      _pendingWriteTimer = null;
      final pending = _writePending();
      final resume = flushResumePositions();
      final recents = _flushRecentFilesWrites();
      final schema = _persistSchemaMigrations();
      await Future.wait([pending, resume, recents, schema]);
      // Each lane can receive changes while another is still awaiting I/O.
      // A failed attempt leaves work queued but must not spin here; the error
      // is exposed through the lane's error getter and the next flush or edit
      // retries it.
    } while ((_settingsPersistenceError == null &&
            (_pendingWrites.isNotEmpty || _pendingWriteInFlight != null)) ||
        (_resumePersistenceError == null && _resumeHasPendingWork) ||
        (_schemaMigrationPending && _schemaMigrationError == null) ||
        _recentFilesWritesPending);
  }

  /// Re-reads preferences that another Dacx window may have written.
  Future<void> refreshFromDisk() async {
    await flushPendingWrites();
    try {
      await _prefs.reload();
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: settings refresh failed: $e');
      }
      return;
    }
    _recentFilesCache = null;
    _eqBandsCache = null;
    _keybindsCache = null;
    notifyListeners();
  }

  @override
  double? _readDouble(String key) => _pendingWrites.containsKey(key)
      ? _pendingWrites[key] as double?
      : _prefs.doubleOrNull(key);

  @override
  int? _readInt(String key) => _pendingWrites.containsKey(key)
      ? _pendingWrites[key] as int?
      : _prefs.intOrNull(key);

  @override
  String? _readString(String key) => _pendingWrites.containsKey(key)
      ? _pendingWrites[key] as String?
      : _prefs.stringOrNull(key);

  @override
  bool _commitBool(String key, bool current, bool value) {
    if (current == value) return false;
    _prefs.setBool(key, value);
    notifyListeners();
    return true;
  }

  bool _commitString(String key, String current, String value) {
    if (current == value) return false;
    _prefs.setString(key, value);
    notifyListeners();
    return true;
  }

  @override
  bool _commitDeferred(String key, Object current, Object value) {
    if (current == value) return false;
    _deferWrite(key, value);
    notifyListeners();
    return true;
  }

  List<double>? _eqBandsCache;
  Map<String, List<String>>? _keybindsCache;

  /// Bump this and append a new entry to [_migrations] whenever a stored
  /// settings key is added/removed/renamed/retyped in a way that needs to
  /// transform existing data on disk.
  ///
  /// Each migration takes the schema from version `i` to version `i + 1`,
  /// where `i` is the migration's index in [_migrations]. It returns true
  /// only after every destination write is durable, so a false result or a
  /// thrown error keeps the source key and the migration queued for retry.
  static const int currentSchemaVersion = 4;

  /// `_migrations[i]` upgrades from version `i` to version `i + 1`.
  /// Adding a new migration: append, then bump [currentSchemaVersion] to
  /// match the new list length.
  static final List<_SettingsMigration> _migrations = <_SettingsMigration>[
    // 0 -> 1: baseline. No transform; just stamps the schema version on
    // existing installs so future migrations have a known starting point.
    _noopSettingsMigration,
    // 1 -> 2: convert resume_positions_v1 (Map<path,int>) into
    // resume_positions_v2 (Map<path,{p,t}>). Existing entries are stamped
    // with the current wall-clock so subsequent LRU eviction has a starting
    // ordering; v1 key is released only after the destination is durable.
    _migrateResumePositionsV1,
    // 2 -> 3: historically introduced playlist_queue_v1 (no transform;
    // stamped schema only). Queue persistence was removed in 3 -> 4.
    _noopSettingsMigration,
    // 3 -> 4: drop session queue restore; remove playlist_queue_v1.
    _removePlaylistQueueV1,
  ];

  bool _schemaMigrationPending = false;
  int _schemaMigrationNext = 0;
  final Map<String, Object?> _schemaMigrationScratch = <String, Object?>{};
  Future<void>? _schemaMigrationInFlight;
  Object? _schemaMigrationError;

  /// Last schema-migration error, if the migration is waiting for a retry.
  Object? get schemaMigrationError => _schemaMigrationError;

  /// True while a schema migration still has to become durable.
  bool get schemaMigrationPending => _schemaMigrationPending;

  @override
  bool get _schemaMigrationNeedsResumeV1 =>
      _schemaMigrationPending && _schemaMigrationNext <= 1;

  void _startSchemaMigrations() {
    // Fresh install: no settings keys have been written yet; stamp the
    // current schema version and skip running any migrations.
    final hasAnyKey = _prefs.getKeys().isNotEmpty;
    if (!hasAnyKey) {
      _prefs.setInt(_kSchemaVersion, currentSchemaVersion);
      return;
    }
    final stored = _prefs.intOrNull(_kSchemaVersion);
    // A negative index is a corrupt/pre-baseline marker. Treat it as version
    // zero so the chain still starts at the baseline migration.
    final from = (stored == null || stored < 0) ? 0 : stored;
    if (from >= currentSchemaVersion) return;
    _schemaMigrationNext = from;
    _schemaMigrationPending = true;
    _schemaMigrationError = null;
    _schemaMigrationScratch.clear();
    unawaited(_persistSchemaMigrations());
  }

  Future<void> _persistSchemaMigrations() {
    final inFlight = _schemaMigrationInFlight;
    if (inFlight != null) return inFlight;
    if (!_schemaMigrationPending) return Future<void>.value();
    late final Future<void> tracked;
    tracked = _drainSchemaMigrations()
        .then<void>(
          (_) {},
          onError: (Object error, StackTrace stack) {
            _recordSchemaMigrationError(error, stack);
          },
        )
        .whenComplete(() {
          if (identical(_schemaMigrationInFlight, tracked)) {
            _schemaMigrationInFlight = null;
          }
        });
    _schemaMigrationInFlight = tracked;
    return tracked;
  }

  Future<void> _drainSchemaMigrations() async {
    if (!_schemaMigrationPending) return;
    _schemaMigrationError = null;
    while (_schemaMigrationPending) {
      if (_schemaMigrationNext >= currentSchemaVersion) {
        try {
          final ok = await _prefs.setInt(_kSchemaVersion, currentSchemaVersion);
          if (!ok) {
            throw StateError('Settings schema version could not be written.');
          }
          _schemaMigrationPending = false;
          _schemaMigrationScratch.clear();
        } catch (error, stack) {
          _recordSchemaMigrationError(error, stack);
          break;
        }
        continue;
      }
      if (_schemaMigrationNext < 0 ||
          _schemaMigrationNext >= _migrations.length) {
        _recordSchemaMigrationError(
          StateError('Unknown settings schema index $_schemaMigrationNext.'),
          StackTrace.current,
        );
        break;
      }
      final index = _schemaMigrationNext;
      try {
        final ok = await _migrations[index](_prefs, _schemaMigrationScratch);
        if (!ok) {
          throw StateError('Settings migration ${index + 1} failed.');
        }
        _schemaMigrationNext = index + 1;
        if (index == 1) {
          // The v2 prefs value is durable now; start (or retry) the file-store
          // migration from that value. This also covers installs whose schema
          // migration started after the constructor's initial check.
          _migrateResumePositionsToStore();
        }
      } catch (error, stack) {
        _recordSchemaMigrationError(error, stack);
        break;
      }
    }
  }

  void _recordSchemaMigrationError(Object error, StackTrace stack) {
    _schemaMigrationError = error;
    if (kDebugMode) {
      debugPrint('Dacx: settings migration failed: $error');
    }
  }

  int get schemaVersion {
    // While a migration is still becoming durable, expose the target version
    // (the same value callers saw when migrations were synchronous) without
    // writing the schema key before the migration succeeds.
    if (_schemaMigrationPending) return currentSchemaVersion;
    final stored = _prefs.intOrNull(_kSchemaVersion);
    if (stored == null || stored < 0) return currentSchemaVersion;
    return stored;
  }

  /// Persisted preference keys. Renaming requires a migration; keep in sync with
  /// [test/services/frozen_identifiers_test.dart].
  static const Set<String> frozenPreferenceKeys = {
    _kSchemaVersion,
    _kVolume,
    _kVolumeBeforeMute,
    _kSpeed,
    _kLoopMode,
    _kUpdateChannel,
    _kAutoPlay,
    _kTheme,
    _kAccent,
    _kAlwaysOnTop,
    _kMinimizeToTray,
    _kRememberWindow,
    _kWindowWidth,
    _kWindowHeight,
    _kWindowX,
    _kWindowY,
    _kWindowMaximized,
    _kRecentFiles,
    _kFileBookmarks,
    _kLastOpenDirectory,
    _kUpdateCheck,
    _kLastUpdateCheck,
    _kHwDec,
    _kWindowOpacity,
    _kWindowBlurEnabled,
    _kWindowBlurStrength,
    _kExperimentalFeaturesEnabled,
    _kLinuxCompositorBlurExperimental,
    _kDebugModeEnabled,
    _kEqEnabled,
    _kEqPreset,
    _kEqBands,
    _kScreenshotDir,
    _kScreenshotFormat,
    _kOsdEnabled,
    _kSeekPreviewEnabled,
    _kShowRemainingTime,
    _kMultiAudioMix,
    _kMediaSession,
    _kKeybinds,
    _kResumeEnabled,
    _kResumePositions,
    _kPlaylistShuffle,
    _kAllowMultipleInstances,
    _kEmptyStateTipDismissed,
    _kAdvancedPlaybackToolsEnabled,
    _kPlaybackAdjustments,
    _kPlaybackMarkers,
    _kSubtitleFontSize,
    _kSubtitlePosition,
    _kSubtitleOutlineSize,
    _kSubtitleTextColor,
    _kSubtitleOutlineColor,
  };

  /// Maximum playback-resume entries kept (per file). LRU pruned.
  static const int maxResumeEntries = 100;

  /// Minimum elapsed seconds before a resume position is recorded.
  static const int resumeMinElapsedSeconds = 30;

  /// Tail offset from end-of-track that suppresses resume save (treat as fully watched).
  static const int resumeTailIgnoreSeconds = 15;

  static const int maxRecentFiles = 20;

  /// Forces the macOS reload-and-lock recents path for tests using an
  /// in-memory platform store. Production selects it for the real macOS store.
  @visibleForTesting
  static bool macRecentFilesLockForTesting = false;

  static const int maxPlaybackAdjustmentSources = 100;
  static const int maxPlaybackMarkersPerSource = 50;
  static const int maxPlaybackMarkerSources = 100;
  static const int playbackDelayLimitMs = 10000;
  static const int playbackDelayStepMs = 100;
  static const int playbackMarkerPositionLimitMs = 24 * 60 * 60 * 1000;
  static const int subtitleFontSizeDefault = 38;
  static const int subtitlePositionDefault = 100;
  static const double subtitleOutlineSizeDefault = 1.65;
  static const String subtitleTextColorDefault = '#FFFFFFFF';
  static const String subtitleOutlineColorDefault = '#000000FF';
  static const int eqBandCount = 10;
  static const List<int> eqBandFrequencies = [
    31,
    62,
    125,
    250,
    500,
    1000,
    2000,
    4000,
    8000,
    16000,
  ];

  static bool isValidSubtitleColor(String value) => _isHexColor(value);

  @override
  List<PlaybackMarker> playbackMarkersFor(String source) {
    final normalized = source.trim();
    if (!_isSafeFilePath(normalized)) return const [];
    final raw = _prefs.stringOrNull(_kPlaybackMarkers);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const [];
      if (decoded.length > maxPlaybackMarkerSources) return const [];
      final entry = decoded[normalized];
      if (entry is! Map ||
          entry['t'] is! int ||
          (entry['t'] as int) <= 0 ||
          entry['markers'] is! List ||
          (entry['markers'] as List).length > maxPlaybackMarkersPerSource) {
        return const [];
      }
      final markers = <PlaybackMarker>[];
      for (final rawMarker in entry['markers'] as List) {
        if (rawMarker is! Map) continue;
        final id = rawMarker['id'];
        final position = rawMarker['p'];
        final label = rawMarker['label'];
        if (id is! String ||
            id.isEmpty ||
            id.length > 128 ||
            !_isSafeMarkerId(id) ||
            position is! int ||
            position < 0 ||
            position > playbackMarkerPositionLimitMs ||
            label is! String ||
            !_isSafeMarkerLabel(label)) {
          continue;
        }
        markers.add(PlaybackMarker(id: id, positionMs: position, label: label));
        if (markers.length >= maxPlaybackMarkersPerSource) break;
      }
      return List<PlaybackMarker>.unmodifiable(markers);
    } catch (_) {
      return const [];
    }
  }

  static bool _isSafeMarkerLabel(String value) {
    if (value.isEmpty || value.length > 80) return false;
    return !value.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f);
  }

  static bool _isSafeMarkerId(String value) {
    return !value.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f);
  }

  double get volume => _readDouble(_kVolume) ?? 100.0;
  set volume(double v) {
    if (v.isNaN) return;
    _commitDeferred(_kVolume, volume, v.clamp(0.0, 100.0));
  }

  /// Volume to restore when unmuting. Stored as 1 to 100.
  double get volumeBeforeMute {
    final stored = _readDouble(_kVolumeBeforeMute);
    if (stored == null || !stored.isFinite) return 100.0;
    return stored.clamp(1.0, 100.0);
  }

  set volumeBeforeMute(double v) {
    if (v.isNaN) return;
    _commitDeferred(_kVolumeBeforeMute, volumeBeforeMute, v.clamp(1.0, 100.0));
  }

  double get speed {
    final raw = _prefs.doubleOrNull(_kSpeed) ?? 1.0;
    return raw.clamp(0.25, 4.0);
  }

  set speed(double v) {
    if (v.isNaN) return;
    final clamped = v.clamp(0.25, 4.0);
    if (speed == clamped) return;
    _prefs.setDouble(_kSpeed, clamped);
    notifyListeners();
  }

  LoopMode get loopMode {
    final s = _prefs.stringOrNull(_kLoopMode);
    return LoopMode.values.firstWhere(
      (m) => m.name == s,
      orElse: () => LoopMode.none,
    );
  }

  UpdateChannel get updateChannel {
    final s = _prefs.stringOrNull(_kUpdateChannel);
    return UpdateChannel.values.firstWhere(
      (c) => c.name == s,
      orElse: () => UpdateChannel.auto,
    );
  }

  set updateChannel(UpdateChannel c) {
    _commitString(_kUpdateChannel, updateChannel.name, c.name);
  }

  set loopMode(LoopMode m) {
    _commitString(_kLoopMode, loopMode.name, m.name);
  }

  bool get autoPlay => _prefs.boolOrNull(_kAutoPlay) ?? true;
  set autoPlay(bool v) {
    _commitBool(_kAutoPlay, autoPlay, v);
  }

  ThemeMode get themeMode {
    final s = _prefs.stringOrNull(_kTheme);
    return switch (s) {
      'light' => ThemeMode.light,
      'system' => ThemeMode.system,
      _ => ThemeMode.dark,
    };
  }

  set themeMode(ThemeMode m) {
    if (themeMode == m) return;
    _prefs.setString(_kTheme, switch (m) {
      ThemeMode.light => 'light',
      ThemeMode.system => 'system',
      ThemeMode.dark => 'dark',
    });
    notifyListeners();
  }

  AccentColor get accentColor {
    final s = _prefs.stringOrNull(_kAccent);
    return AccentColor.values.firstWhere(
      (a) => a.name == s,
      orElse: () => AccentColor.blueGrey,
    );
  }

  set accentColor(AccentColor c) {
    _commitString(_kAccent, accentColor.name, c.name);
  }

  bool get alwaysOnTop => _prefs.boolOrNull(_kAlwaysOnTop) ?? false;
  set alwaysOnTop(bool v) {
    _commitBool(_kAlwaysOnTop, alwaysOnTop, v);
  }

  /// When true, closing the window hides to the system tray instead of quitting.
  bool get minimizeToTray => _prefs.boolOrNull(_kMinimizeToTray) ?? false;
  set minimizeToTray(bool v) {
    _commitBool(_kMinimizeToTray, minimizeToTray, v);
  }

  bool get rememberWindow => _prefs.boolOrNull(_kRememberWindow) ?? true;
  set rememberWindow(bool v) {
    _commitBool(_kRememberWindow, rememberWindow, v);
  }

  static final double windowMinWidth = WindowMetrics.normalMinimumSize.width;
  static final double windowMinHeight = WindowMetrics.normalMinimumSize.height;

  Size? get windowSize {
    final w = _readDouble(_kWindowWidth);
    final h = _readDouble(_kWindowHeight);
    if (w == null || h == null) return null;
    if (!w.isFinite || !h.isFinite) return null;
    if (w < windowMinWidth || h < windowMinHeight) return null;
    return Size(w, h);
  }

  void saveWindowSize(Size size) {
    if (!size.width.isFinite || !size.height.isFinite) return;
    if (_readDouble(_kWindowWidth) != size.width) {
      _deferWrite(_kWindowWidth, size.width);
    }
    if (_readDouble(_kWindowHeight) != size.height) {
      _deferWrite(_kWindowHeight, size.height);
    }
  }

  Offset? get windowPosition {
    final x = _readDouble(_kWindowX);
    final y = _readDouble(_kWindowY);
    if (x != null && y != null) return Offset(x, y);
    return null;
  }

  void saveWindowPosition(Offset pos) {
    if (!pos.dx.isFinite || !pos.dy.isFinite) return;
    if (_readDouble(_kWindowX) != pos.dx) _deferWrite(_kWindowX, pos.dx);
    if (_readDouble(_kWindowY) != pos.dy) _deferWrite(_kWindowY, pos.dy);
  }

  bool get windowMaximized => _prefs.boolOrNull(_kWindowMaximized) ?? false;
  set windowMaximized(bool value) {
    if (windowMaximized == value) return;
    _prefs.setBool(_kWindowMaximized, value);
  }

  @override
  bool _isSafeDirectoryPath(String value) {
    if (value.contains('\u0000')) return false;
    final segments = value.replaceAll('\\', '/').split('/');
    return !segments.any((s) => s == '..');
  }

  /// Looser variant of [_isSafeDirectoryPath] for individual file paths
  /// stored in recents / resume-position records. Files come and go on
  /// disk so we don't gate on existence here, but we still reject obvious
  /// path-traversal payloads and embedded NULs to keep the JSON store
  /// hygienic.
  @override
  bool _isSafeFilePath(String value) {
    if (value.isEmpty) return false;
    if (value.contains('\u0000')) return false;
    final uri = Uri.tryParse(value);
    if (uri != null &&
        uri.hasScheme &&
        (uri.scheme == 'http' || uri.scheme == 'https')) {
      return PlayableSource.isSupportedUrl(value) &&
          PlayableSource.isDisplaySafeUrl(value);
    }
    if (PlayableSource.isSupportedUrl(value)) {
      return PlayableSource.isDisplaySafeUrl(value);
    }
    final segments = value.replaceAll('\\', '/').split('/');
    if (segments.any((s) => s == '..')) return false;
    return true;
  }

  bool get updateCheckEnabled => _prefs.boolOrNull(_kUpdateCheck) ?? true;
  set updateCheckEnabled(bool v) {
    _commitBool(_kUpdateCheck, updateCheckEnabled, v);
  }

  int get lastUpdateCheck => _prefs.intOrNull(_kLastUpdateCheck) ?? 0;
  set lastUpdateCheck(int epoch) {
    if (lastUpdateCheck == epoch) return;
    _prefs.setInt(_kLastUpdateCheck, epoch);
  }

  bool get shouldCheckForUpdate {
    if (!updateCheckEnabled) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (lastUpdateCheck > now) return true;
    return (now - lastUpdateCheck) > const Duration(hours: 24).inMilliseconds;
  }

  String get hwDec {
    final stored = _prefs.stringOrNull(_kHwDec);
    if (stored != null) return stored;
    // Prefer automatic hardware acceleration on fresh installs.
    return 'auto';
  }

  set hwDec(String v) {
    _commitString(_kHwDec, hwDec, v);
  }

  /// Minimum UI translucency when blur is on (Flutter shell alpha).
  static const double windowOpacityMin = 0.55;

  double get windowOpacity {
    final stored = _readDouble(_kWindowOpacity);
    if (stored == null) return 1.0;
    return stored.clamp(windowOpacityMin, 1.0);
  }

  set windowOpacity(double value) {
    if (value.isNaN) return;
    _commitDeferred(
      _kWindowOpacity,
      windowOpacity,
      value.clamp(windowOpacityMin, 1.0),
    );
  }

  bool get windowBlurEnabled => _prefs.boolOrNull(_kWindowBlurEnabled) ?? false;

  set windowBlurEnabled(bool value) {
    _commitBool(_kWindowBlurEnabled, windowBlurEnabled, value);
  }

  double get windowBlurStrength {
    final stored = _readDouble(_kWindowBlurStrength);
    if (stored == null) return 0.55;
    return stored.clamp(0.0, 1.0);
  }

  set windowBlurStrength(double value) {
    if (value.isNaN) return;
    _commitDeferred(
      _kWindowBlurStrength,
      windowBlurStrength,
      value.clamp(0.0, 1.0),
    );
  }

  bool get experimentalFeaturesEnabled =>
      _prefs.boolOrNull(_kExperimentalFeaturesEnabled) ?? false;

  set experimentalFeaturesEnabled(bool value) {
    _commitBool(
      _kExperimentalFeaturesEnabled,
      _prefs.boolOrNull(_kExperimentalFeaturesEnabled) ?? false,
      value,
    );
  }

  bool get linuxCompositorBlurExperimental {
    if (!experimentalFeaturesEnabled) return false;
    return _prefs.boolOrNull(_kLinuxCompositorBlurExperimental) ?? false;
  }

  set linuxCompositorBlurExperimental(bool value) {
    _commitBool(
      _kLinuxCompositorBlurExperimental,
      _prefs.boolOrNull(_kLinuxCompositorBlurExperimental) ?? false,
      value,
    );
  }

  bool get debugModeEnabled => _prefs.boolOrNull(_kDebugModeEnabled) ?? false;

  set debugModeEnabled(bool value) {
    _commitBool(_kDebugModeEnabled, debugModeEnabled, value);
  }

  bool get eqEnabled => _prefs.boolOrNull(_kEqEnabled) ?? false;
  set eqEnabled(bool v) {
    _commitBool(_kEqEnabled, eqEnabled, v);
  }

  String get eqPreset => _readString(_kEqPreset) ?? 'flat';
  set eqPreset(String v) {
    _commitDeferred(_kEqPreset, eqPreset, v);
  }

  /// 10 gain values in dB (-12..+12), one per band.
  List<double> get eqBands {
    final cached = _eqBandsCache;
    if (cached != null) return List<double>.unmodifiable(cached);
    final raw = _readString(_kEqBands);
    List<double> result;
    if (raw == null) {
      result = List<double>.filled(eqBandCount, 0);
    } else {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! List) {
          result = List<double>.filled(eqBandCount, 0);
        } else {
          final out = decoded
              .whereType<num>()
              .map((n) => n.toDouble().clamp(-12.0, 12.0))
              .toList();
          while (out.length < eqBandCount) {
            out.add(0);
          }
          result = out.sublist(0, eqBandCount);
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint('Dacx: EQ bands decode failed: $e');
        }
        result = List<double>.filled(eqBandCount, 0);
      }
    }
    _eqBandsCache = result;
    return List<double>.unmodifiable(result);
  }

  set eqBands(List<double> values) {
    final clamped = List<double>.generate(
      eqBandCount,
      (i) => i < values.length ? values[i].clamp(-12.0, 12.0).toDouble() : 0.0,
    );
    if (listEquals(eqBands, clamped)) return;
    _eqBandsCache = clamped;
    _deferWrite(_kEqBands, jsonEncode(clamped));
    notifyListeners();
  }

  @override
  String? get screenshotDir {
    final v = _prefs.stringOrNull(_kScreenshotDir)?.trim();
    if (v == null || v.isEmpty) return null;
    if (!_isSafeDirectoryPath(v)) return null;
    return v;
  }

  set screenshotDir(String? value) {
    final n = value?.trim() ?? '';
    final previous = _prefs.stringOrNull(_kScreenshotDir);
    if (n.isEmpty || !_isSafeDirectoryPath(n)) {
      if (previous == null) return;
      _prefs.remove(_kScreenshotDir);
    } else {
      if (previous == n) return;
      _prefs.setString(_kScreenshotDir, n);
    }
    _pruneBookmarksToList(_readStoredRecentFiles());
    notifyListeners();
  }

  String get screenshotFormat {
    final v = _prefs.stringOrNull(_kScreenshotFormat);
    if (v == 'png' || v == 'jpg') return v!;
    return 'png';
  }

  set screenshotFormat(String v) {
    if (v != 'png' && v != 'jpg') return;
    _commitString(_kScreenshotFormat, screenshotFormat, v);
  }

  bool get osdEnabled => _prefs.boolOrNull(_kOsdEnabled) ?? true;
  set osdEnabled(bool v) {
    _commitBool(_kOsdEnabled, osdEnabled, v);
  }

  bool get seekPreviewEnabled =>
      _prefs.boolOrNull(_kSeekPreviewEnabled) ?? false;
  set seekPreviewEnabled(bool v) {
    _commitBool(_kSeekPreviewEnabled, seekPreviewEnabled, v);
  }

  bool get showRemainingTime => _prefs.boolOrNull(_kShowRemainingTime) ?? false;
  set showRemainingTime(bool v) {
    _commitBool(_kShowRemainingTime, showRemainingTime, v);
  }

  /// Mix all audio tracks into one output via mpv `lavfi-complex`.
  ///
  /// Withdrawn from the UI (`PlaybackMixPolicy.userFacingEnabled`). The
  /// stored preference is kept for a later return; consumers always see
  /// `false` until that flag is flipped. Experimental Features also gates
  /// the value when mix is user-facing again.
  bool get multiAudioMix {
    if (!PlaybackMixPolicy.userFacingEnabled) return false;
    if (!experimentalFeaturesEnabled) return false;
    return _prefs.boolOrNull(_kMultiAudioMix) ?? false;
  }

  set multiAudioMix(bool v) {
    if (!PlaybackMixPolicy.userFacingEnabled) return;
    _commitBool(
      _kMultiAudioMix,
      _prefs.boolOrNull(_kMultiAudioMix) ?? false,
      v,
    );
  }

  bool get mediaSessionEnabled => _prefs.boolOrNull(_kMediaSession) ?? true;
  set mediaSessionEnabled(bool v) {
    _commitBool(_kMediaSession, mediaSessionEnabled, v);
  }

  /// User-defined keybinds: action name -> list of accelerator strings.
  /// Accelerator format: `modifiers+key`, e.g. `Ctrl+S`, `Shift+Arrow Right`.
  Map<String, List<String>> get keybinds {
    final cached = _keybindsCache;
    if (cached != null) return cached;
    final raw = _prefs.stringOrNull(_kKeybinds);
    Map<String, List<String>> result;
    if (raw == null) {
      result = const {};
    } else {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! Map) {
          result = const {};
        } else {
          final out = <String, List<String>>{};
          decoded.forEach((k, v) {
            if (k is String && v is List) {
              out[k] = v.whereType<String>().toList(growable: false);
            }
          });
          result = Map<String, List<String>>.unmodifiable(out);
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint('Dacx: keybinds decode failed: $e');
        }
        result = const {};
      }
    }
    _keybindsCache = result;
    return result;
  }

  set keybinds(Map<String, List<String>> value) {
    final current = keybinds;
    if (current.length == value.length &&
        value.entries.every((entry) {
          final existing = current[entry.key];
          return existing != null && listEquals(existing, entry.value);
        })) {
      return;
    }
    _keybindsCache = Map<String, List<String>>.unmodifiable(
      value.map((k, v) => MapEntry(k, List<String>.unmodifiable(v))),
    );
    _prefs.setString(_kKeybinds, jsonEncode(value));
    notifyListeners();
  }

  void resetKeybinds() {
    if (keybinds.isEmpty && !_prefs.containsKey(_kKeybinds)) return;
    _keybindsCache = const {};
    _prefs.remove(_kKeybinds);
    notifyListeners();
  }

  @override
  bool get resumePlaybackEnabled => _prefs.boolOrNull(_kResumeEnabled) ?? true;
  set resumePlaybackEnabled(bool v) {
    _commitBool(_kResumeEnabled, resumePlaybackEnabled, v);
  }

  bool get playlistShuffle => _prefs.boolOrNull(_kPlaylistShuffle) ?? false;
  set playlistShuffle(bool v) {
    _commitBool(_kPlaylistShuffle, playlistShuffle, v);
  }

  bool get emptyStateTipDismissed =>
      _prefs.boolOrNull(_kEmptyStateTipDismissed) ?? false;
  set emptyStateTipDismissed(bool v) {
    _commitBool(_kEmptyStateTipDismissed, emptyStateTipDismissed, v);
  }

  bool get allowMultipleInstances =>
      _prefs.boolOrNull(_kAllowMultipleInstances) ?? false;
  set allowMultipleInstances(bool v) {
    if (allowMultipleInstances == v) return;
    _prefs.setBool(_kAllowMultipleInstances, v);
    unawaited(_writeInstanceFlag(v));
    notifyListeners();
  }

  Future<void>? _instanceFlagChain;

  Future<void> _writeInstanceFlag(bool enabled) {
    final previous = _instanceFlagChain;
    final Future<void> next;
    if (previous == null) {
      next = InstanceModeService.setAllowMultipleInstances(enabled);
    } else {
      next = previous.then<void>((_) async {
        await InstanceModeService.setAllowMultipleInstances(enabled);
      });
    }
    final tracked = next.catchError((Object _) {
      // Errors reach the caller through next; the chain only needs to complete.
    });
    _instanceFlagChain = tracked;
    unawaited(
      tracked.whenComplete(() {
        if (identical(_instanceFlagChain, tracked)) _instanceFlagChain = null;
      }),
    );
    return next;
  }

  Future<void> syncInstanceModeFlag() {
    return _writeInstanceFlag(allowMultipleInstances);
  }

  void _invalidateCachedSettings() {
    _recentFilesCache = null;
    _eqBandsCache = null;
    _keybindsCache = null;
    _resumePositionsCache = null;
  }

  /// Clears all stored preferences and reverts to defaults.
  Future<void> resetAll() async {
    _pendingWriteTimer?.cancel();
    _pendingWriteTimer = null;
    // A failed batch must not requeue after reset cleared its pending map.
    final pendingWrites = _pendingWriteInFlight;
    if (pendingWrites != null) {
      await pendingWrites;
    }
    _pendingWrites.clear();
    _settingsPersistenceError = null;
    _recentFilesPersistenceError = null;

    // Settle the schema lane before clearing. If its last attempt failed, the
    // captured source/destination scratch state stays in place so a false
    // platform clear can still be followed by a successful migration retry.
    await _persistSchemaMigrations();

    _resumePersistTimer?.cancel();
    _resumePersistTimer = null;
    _resumePersistRequested = false;
    _resumeAccessCounter = 0;
    _eqBandsCache = null;
    _keybindsCache = null;
    _recentFilesCache = null;
    _resumePositionsCache = null;
    _removedResumeKeys.clear();
    clearAllResumePositions(notify: false);
    await flushResumePositions();
    if (resumeClearPending) {
      throw resumePersistenceError ??
          StateError('Resume positions could not be cleared.');
    }
    await _flushRecentFilesWrites();
    _resumePositionsCache = null;
    final cleared = await _prefs.clear();
    if (!cleared) {
      // SharedPreferences already evicted its cache. Do not discard schema
      // scratch here: it is the only recoverable copy of the pending source.
      throw StateError('Settings could not be reset.');
    }
    // The clear is durable; discard any migration scratch and restamp.
    _schemaMigrationPending = false;
    _schemaMigrationNext = 0;
    _schemaMigrationScratch.clear();
    _schemaMigrationError = null;
    // A listener or rebuild can have refilled a cache while reset was
    // awaiting I/O. Drop every cache again after the clear, and once more
    // immediately before notifying in case the final await rebuilt one.
    _invalidateCachedSettings();
    _startSchemaMigrations();
    await syncInstanceModeFlag();
    _invalidateCachedSettings();
    notifyListeners();
  }
}

typedef _SettingsMigration = Future<bool> Function(
  SharedPreferences prefs,
  Map<String, Object?> scratch,
);

Future<bool> _noopSettingsMigration(
  SharedPreferences prefs,
  Map<String, Object?> scratch,
) async => true;

Future<bool> _migrateResumePositionsV1(
  SharedPreferences prefs,
  Map<String, Object?> scratch,
) async {
  const sourceKey = 'resume_positions_v1';
  const destinationKey = 'resume_positions_v2';
  const capturedKey = 'resume_v1_captured';
  const rawKey = 'resume_v1_raw';
  const destinationStateKey = 'resume_v1_destination';

  if (scratch[capturedKey] != true) {
    if (!prefs.containsKey(sourceKey)) return true;
    scratch[capturedKey] = true;
    scratch[rawKey] = prefs.stringOrNull(sourceKey) ?? '';
  }

  if (!scratch.containsKey(destinationStateKey)) {
    final raw = scratch[rawKey] as String?;
    String? destination;
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final now = DateTime.now().millisecondsSinceEpoch;
          final upgraded = <String, Map<String, int>>{};
          decoded.forEach((key, value) {
            if (key is String && value is int && value > 0) {
              upgraded[key] = {'p': value, 't': now};
            }
          });
          if (upgraded.isNotEmpty) {
            destination = jsonEncode(upgraded);
          }
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint('Dacx: resume_positions_v1 migration failed: $e');
        }
      }
    }
    scratch[destinationStateKey] = destination;
  }

  final destination = scratch[destinationStateKey] as String?;
  if (destination != null) {
    final written = await prefs.setString(destinationKey, destination);
    if (!written) return false;
  }
  // The source may already be gone from the SharedPreferences cache after a
  // failed remove. The captured scratch state proves it still has to be
  // removed from disk, so retries call remove directly.
  final removed = await prefs.remove(sourceKey);
  if (!removed) return false;
  scratch
    ..remove(capturedKey)
    ..remove(rawKey)
    ..remove(destinationStateKey);
  return true;
}

Future<bool> _removePlaylistQueueV1(
  SharedPreferences prefs,
  Map<String, Object?> scratch,
) async {
  const key = 'playlist_queue_v1';
  const pendingKey = 'playlist_queue_v1_pending';
  final pending = scratch[pendingKey] == true;
  if (!pending && !prefs.containsKey(key)) return true;
  scratch[pendingKey] = true;
  final removed = await prefs.remove(key);
  if (!removed) return false;
  scratch.remove(pendingKey);
  return true;
}
