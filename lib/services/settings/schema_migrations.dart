part of '../settings_service.dart';

mixin _SchemaMigrations on _SettingsHost {
  /// `_migrations[i]` upgrades from version `i` to version `i + 1`.
  /// Adding a new migration: append, then bump
  /// [SettingsService.currentSchemaVersion] to match the new list length.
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
      _prefs.setInt(_kSchemaVersion, SettingsService.currentSchemaVersion);
      return;
    }
    final stored = _prefs.intOrNull(_kSchemaVersion);
    // A negative index is a corrupt/pre-baseline marker. Treat it as version
    // zero so the chain still starts at the baseline migration.
    final from = (stored == null || stored < 0) ? 0 : stored;
    if (from >= SettingsService.currentSchemaVersion) return;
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
      if (_schemaMigrationNext >= SettingsService.currentSchemaVersion) {
        try {
          final ok = await _prefs.setInt(
            _kSchemaVersion,
            SettingsService.currentSchemaVersion,
          );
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
    if (_schemaMigrationPending) return SettingsService.currentSchemaVersion;
    final stored = _prefs.intOrNull(_kSchemaVersion);
    if (stored == null || stored < 0) {
      return SettingsService.currentSchemaVersion;
    }
    return stored;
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
