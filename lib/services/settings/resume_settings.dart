part of '../settings_service.dart';

mixin _ResumeSettings on _SettingsHost {
  final Set<String> _removedResumeKeys = {};
  final Set<String> _removedResumeKeysWhileSchemaPending = {};
  final Set<String> _savedResumeKeysWhileSchemaPending = {};
  final Map<String, ResumeEntry> _pendingResumeSaves = {};
  final Map<String, ResumeEntry> _pendingResumeTouches = {};
  bool _resumeClearedWhileSchemaPending = false;

  Map<String, ResumeEntry>? _resumePositionsCache;
  Timer? _resumePersistTimer;
  Future<void>? _resumePersistInFlight;
  bool _resumePersistRequested = false;
  bool _resumeClearRequested = false;
  bool _resumeMigrationWritePending = false;
  bool _resumeLegacyKeyPending = false;
  Object? _resumePersistenceError;
  int _resumeCacheRevision = 0;
  int _resumeAccessCounter = 0;
  int _lastResumeTouchWallMs = 0;

  /// Last save/clear error, if the most recent attempt failed. The pending
  /// work remains queued and [flushResumePositions] retries it.
  Object? get resumePersistenceError => _resumePersistenceError;

  /// True while a clear has not completed successfully.
  bool get resumeClearPending => _resumeClearRequested;

  bool get _resumeHasPendingWork =>
      _resumePersistRequested ||
      _resumeClearRequested ||
      _resumeMigrationWritePending ||
      _resumeLegacyKeyPending ||
      _pendingResumeSaves.isNotEmpty ||
      _pendingResumeTouches.isNotEmpty ||
      _removedResumeKeys.isNotEmpty;

  @override
  void _migrateResumePositionsToStore() {
    if (_resumeStore is PrefsResumePositionStore) return;
    // While the schema chain still has to convert v1 -> v2, only populate the
    // in-memory resume view. The file-store write and legacy-key removal wait
    // until the schema destination is durable; otherwise a failed/retried v2
    // write can race the file migration and leave a resurrectable prefs key.
    if (_schemaMigrationNeedsResumeV1) {
      _cacheResumeMigrationEntries();
      return;
    }
    if (_resumeClearRequested || _resumeClearedWhileSchemaPending) {
      // If the clear already completed, disk contains valid post-clear saves;
      // retain them. While the clear is still pending, do not read pre-clear
      // disk into the cache.
      final merged = _mergeResumeWithDisk(
        const <String, ResumeEntry>{},
        queueWrites: false,
        retainDiskAfterClear: !_resumeClearRequested,
      );
      _resumeClearedWhileSchemaPending = false;
      _removedResumeKeysWhileSchemaPending.clear();
      _savedResumeKeysWhileSchemaPending.clear();
      // The legacy view is never imported after a clear, and always release
      // any v2 key the delayed schema write may have created.
      _raiseResumeCounter(merged);
      _resumePositionsCache = Map<String, ResumeEntry>.of(merged);
      _resumeLegacyKeyPending = true;
      _resumePersistRequested = true;
      unawaited(_persistResumePositions());
      return;
    }
    if (!_prefs.containsKey(_kResumePositions)) return;
    final legacy = ResumePositionStore.decode(
      _prefs.stringOrNull(_kResumePositions),
    );
    final merged = _mergeResumeWithDisk(legacy, queueWrites: true);
    _removedResumeKeysWhileSchemaPending.clear();
    _savedResumeKeysWhileSchemaPending.clear();
    _raiseResumeCounter(merged);
    _resumePositionsCache = Map<String, ResumeEntry>.of(merged);
    // The legacy key is released only after a successful durable write to
    // the new store. A failed attempt leaves both the key and this flag set
    // so the next flush retries.
    _resumeMigrationWritePending = true;
    _resumeLegacyKeyPending = true;
    _resumePersistRequested = true;
    unawaited(_persistResumePositions());
  }

  /// Makes legacy resume data visible to first play while the durable schema
  /// conversion is still in flight. Nothing is written or removed here.
  void _cacheResumeMigrationEntries() {
    final Map<String, ResumeEntry> legacy;
    final v2 = _prefs.stringOrNull(_kResumePositions);
    if (v2 != null) {
      legacy = ResumePositionStore.decode(v2);
    } else {
      final v1 = _prefs.stringOrNull('resume_positions_v1');
      if (v1 == null) return;
      legacy = _decodeLegacyResumePositions(v1);
    }
    if (legacy.isEmpty) return;
    final merged = _mergeResumeWithDisk(legacy, queueWrites: false);
    _raiseResumeCounter(merged);
    _resumePositionsCache = Map<String, ResumeEntry>.of(merged);
  }

  Map<String, ResumeEntry> _mergeResumeWithDisk(
    Map<String, ResumeEntry> legacy, {
    required bool queueWrites,
    bool retainDiskAfterClear = false,
  }) {
    Map<String, ResumeEntry> disk;
    try {
      disk = _resumeStore.load();
    } catch (_) {
      disk = <String, ResumeEntry>{};
    }
    final merged = Map<String, ResumeEntry>.of(disk);
    final clearWins = _resumeClearRequested || _resumeClearedWhileSchemaPending;
    if (clearWins) {
      if (!retainDiskAfterClear) merged.clear();
    } else {
      legacy.forEach((key, entry) {
        if (_removedResumeKeys.contains(key) ||
            _removedResumeKeysWhileSchemaPending.contains(key) ||
            _savedResumeKeysWhileSchemaPending.contains(key) ||
            _pendingResumeSaves.containsKey(key)) {
          return;
        }
        final existing = merged[key];
        if (existing == null || entry.lastAccessMs >= existing.lastAccessMs) {
          merged[key] = entry;
          if (queueWrites) _pendingResumeSaves[key] = entry;
        }
      });
    }
    // Overlay edits made while the schema conversion was awaiting. The
    // newest explicit save wins over both disk and the legacy view.
    merged.addAll(_pendingResumeSaves);
    _pendingResumeTouches.forEach((key, local) {
      if (_pendingResumeSaves.containsKey(key)) return;
      final existing = merged[key];
      if (existing == null) return;
      merged[key] = ResumeEntry(
        positionMs: existing.positionMs,
        lastAccessMs: local.lastAccessMs >= existing.lastAccessMs
            ? local.lastAccessMs
            : existing.lastAccessMs,
      );
    });
    for (final key in _removedResumeKeys) {
      merged.remove(key);
    }
    for (final key in _removedResumeKeysWhileSchemaPending) {
      merged.remove(key);
    }
    return merged;
  }

  Map<String, ResumeEntry> _decodeLegacyResumePositions(String raw) {
    final result = <String, ResumeEntry>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return result;
      final now = DateTime.now().millisecondsSinceEpoch;
      decoded.forEach((key, value) {
        if (key is String && value is int && value > 0) {
          result[key] = ResumeEntry(positionMs: value, lastAccessMs: now);
        }
      });
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: legacy resume positions decode failed: $e');
      }
    }
    return result;
  }

  /// Writes any pending resume-position cache to disk now. Completes when
  /// the platform write finishes, so exit paths can await it.
  Future<void> flushResumePositions() {
    _resumePersistTimer?.cancel();
    _resumePersistTimer = null;
    return _persistResumePositions();
  }

  Map<String, ResumeEntry> _readResumePositions() {
    final cached = _resumePositionsCache;
    if (cached != null) {
      return Map<String, ResumeEntry>.of(cached);
    }
    final Map<String, ResumeEntry> result;
    try {
      result = _resumeStore.load();
    } catch (e) {
      // Not cached, so the positions are back once the file can be read.
      if (kDebugMode) debugPrint('Dacx: resume positions read failed: $e');
      return <String, ResumeEntry>{};
    }
    _raiseResumeCounter(result);
    _resumePositionsCache = Map<String, ResumeEntry>.of(result);
    return result;
  }

  /// Picks up what another window saved since the last read.
  void _refreshResumePositions() {
    // A write under way brings the new positions itself.
    if (_resumePositionsCache == null ||
        _resumePersistInFlight != null ||
        _resumeMigrationWritePending ||
        _resumeLegacyKeyPending ||
        _schemaMigrationNeedsResumeV1) {
      return;
    }
    try {
      _applyPersistedResume(_resumeStore.load(), -1);
    } catch (e) {
      // The known positions stay in use.
      if (kDebugMode) debugPrint('Dacx: resume positions read failed: $e');
    }
  }

  void _raiseResumeCounter(Map<String, ResumeEntry> entries) {
    for (final entry in entries.values) {
      if (entry.lastAccessMs > _resumeAccessCounter) {
        _resumeAccessCounter = entry.lastAccessMs;
      }
    }
  }

  /// Returns saved resume position in milliseconds, or null if none.
  int? resumePositionFor(String path) {
    if (!resumePlaybackEnabled) return null;
    final normalized = path.trim();
    if (normalized.isEmpty) return null;
    _refreshResumePositions();
    final positions = _readResumePositions();
    final entry = positions[normalized];
    if (entry == null) return null;
    // Touch the access timestamp so frequently-replayed files survive LRU
    // eviction even when many other files are saved between visits.
    final now = DateTime.now().millisecondsSinceEpoch;
    final alreadyNewest =
        entry.lastAccessMs > 0 && entry.lastAccessMs == _resumeAccessCounter;
    if (alreadyNewest && now - _lastResumeTouchWallMs <= 1000) {
      return entry.positionMs;
    }
    _lastResumeTouchWallMs = now;
    final updated = ResumeEntry(
      positionMs: entry.positionMs,
      lastAccessMs: _nextResumeAccess(entry.lastAccessMs),
    );
    positions[normalized] = updated;
    _pendingResumeTouches[normalized] = updated;
    _resumePositionsCache = Map<String, ResumeEntry>.of(positions);
    _resumeCacheRevision++;
    _scheduleResumePersist();
    return entry.positionMs;
  }

  int _nextResumeAccess(int existing) {
    final now = DateTime.now().millisecondsSinceEpoch;
    var next = now > _resumeAccessCounter ? now : _resumeAccessCounter + 1;
    if (next <= existing) next = existing + 1;
    _resumeAccessCounter = next;
    return next;
  }

  void _scheduleResumePersist() {
    _resumePersistRequested = true;
    _resumePersistTimer?.cancel();
    _resumePersistTimer = Timer(_resumePersistDebounce, () {
      _resumePersistTimer = null;
      unawaited(_persistResumePositions());
    });
  }

  Future<void> _persistResumePositions() {
    final inFlight = _resumePersistInFlight;
    if (inFlight != null) return inFlight;
    if (!_resumeHasPendingWork) return Future<void>.value();
    late final Future<void> tracked;
    tracked = _drainResumePositions()
        .then<void>(
          (_) {},
          onError: (Object error, StackTrace stack) {
            _recordResumePersistenceError(error, stack);
          },
        )
        .whenComplete(() {
          if (identical(_resumePersistInFlight, tracked)) {
            _resumePersistInFlight = null;
          }
        });
    _resumePersistInFlight = tracked;
    return tracked;
  }

  Future<void> _drainResumePositions() async {
    do {
      _resumePersistRequested = false;
      _resumePersistTimer?.cancel();
      _resumePersistTimer = null;
      _resumePersistenceError = null;

      if (_resumeClearRequested) {
        try {
          await _resumeStore.clear();
          _resumeClearRequested = false;
          _resumeMigrationWritePending = false;
          await _removeLegacyResumePrefsKey();
        } catch (error, stack) {
          _recordResumePersistenceError(error, stack);
          break;
        }
        // Entries explicitly saved after the clear are persisted next.
        continue;
      }

      final saves = Map<String, ResumeEntry>.of(_pendingResumeSaves);
      final touches = Map<String, ResumeEntry>.of(_pendingResumeTouches);
      final removed = Set<String>.of(_removedResumeKeys);
      _pendingResumeSaves.clear();
      _pendingResumeTouches.clear();
      _removedResumeKeys.clear();
      final revision = _resumeCacheRevision;
      final migrationWrite = _resumeMigrationWritePending;
      final hasSave = saves.isNotEmpty || removed.isNotEmpty || migrationWrite;

      if (hasSave || touches.isNotEmpty) {
        try {
          Map<String, ResumeEntry>? merged;
          if (hasSave) {
            merged = await _resumeStore.save(saves, removed: removed);
            if (migrationWrite) _resumeMigrationWritePending = false;
          }
          if (touches.isNotEmpty) {
            // Kept separate from save: a touch may update an existing key but
            // must not create one if another window cleared it meanwhile.
            merged = await _resumeStore.touch(touches);
          }
          if (merged != null) _applyPersistedResume(merged, revision);
        } catch (error, stack) {
          // Requeue only work that is still newest. A removal or clear made
          // while the save was in flight must beat the failed snapshot;
          // otherwise the retry would resurrect deleted entries.
          if (!_resumeClearRequested) {
            saves.forEach((key, entry) {
              if (!_removedResumeKeys.contains(key)) {
                _pendingResumeSaves.putIfAbsent(key, () => entry);
              }
            });
            touches.forEach((key, entry) {
              if (!_removedResumeKeys.contains(key)) {
                _pendingResumeTouches.putIfAbsent(key, () => entry);
              }
            });
            for (final key in removed) {
              if (!_pendingResumeSaves.containsKey(key) &&
                  !_pendingResumeTouches.containsKey(key)) {
                _removedResumeKeys.add(key);
              }
            }
            if (migrationWrite) _resumeMigrationWritePending = true;
          }
          _recordResumePersistenceError(error, stack);
          break;
        }
      }

      if (_resumeLegacyKeyPending) {
        try {
          await _removeLegacyResumePrefsKey();
        } catch (error, stack) {
          _recordResumePersistenceError(error, stack);
          break;
        }
      }
    } while (_resumeHasPendingWork);
  }

  Future<void> _removeLegacyResumePrefsKey() async {
    if (!_resumeLegacyKeyPending) return;
    // SharedPreferences removes the key from its in-memory cache before the
    // platform remove completes. After a failed remove containsKey is false
    // even though the key is still on disk, so a pending removal always calls
    // remove instead of using the cache as the source of truth.
    final removed = await _prefs.remove(_kResumePositions);
    if (!removed) {
      throw StateError('Legacy resume positions could not be removed.');
    }
    _resumeLegacyKeyPending = false;
  }

  void _applyPersistedResume(Map<String, ResumeEntry> merged, int revision) {
    if (_resumeClearRequested) return;
    if (revision == _resumeCacheRevision) {
      _raiseResumeCounter(merged);
      _resumePositionsCache = Map<String, ResumeEntry>.of(merged);
      return;
    }
    // Changes arrived while the store was awaiting its lock. Keep the fresh
    // disk view, but overlay everything this window changed after the
    // snapshot so a concurrent edit is never dropped from the cache.
    final next = Map<String, ResumeEntry>.of(merged);
    for (final entry in _pendingResumeSaves.entries) {
      next[entry.key] = entry.value;
    }
    for (final entry in _pendingResumeTouches.entries) {
      if (_pendingResumeSaves.containsKey(entry.key)) continue;
      final disk = merged[entry.key];
      if (disk == null) {
        // The touch could not create the key; do not carry a stale cache
        // entry forward after another window cleared it.
        next.remove(entry.key);
        continue;
      }
      next[entry.key] = ResumeEntry(
        positionMs: disk.positionMs,
        lastAccessMs: entry.value.lastAccessMs >= disk.lastAccessMs
            ? entry.value.lastAccessMs
            : disk.lastAccessMs,
      );
    }
    for (final key in _removedResumeKeys) {
      next.remove(key);
    }
    _raiseResumeCounter(next);
    _resumePositionsCache = next;
  }

  void _recordResumePersistenceError(Object error, StackTrace stack) {
    _resumePersistenceError = error;
    if (kDebugMode) {
      debugPrint('Dacx: resume positions persistence failed: $error');
    }
  }

  /// Stores [positionMs] for [path]. Pass null/0 to clear.
  void saveResumePosition(String path, int? positionMs) {
    final normalized = path.trim();
    if (!_isSafeFilePath(normalized)) return;
    final positions = _readResumePositions();
    if (positionMs == null || positionMs <= 0) {
      if (positions.remove(normalized) == null) return;
      _pendingResumeSaves.remove(normalized);
      _pendingResumeTouches.remove(normalized);
      _removedResumeKeys.add(normalized);
      if (_schemaMigrationNeedsResumeV1) {
        _removedResumeKeysWhileSchemaPending.add(normalized);
        _savedResumeKeysWhileSchemaPending.remove(normalized);
      }
    } else {
      _removedResumeKeys.remove(normalized);
      _removedResumeKeysWhileSchemaPending.remove(normalized);
      if (_schemaMigrationNeedsResumeV1) {
        _savedResumeKeysWhileSchemaPending.add(normalized);
      }
      _pendingResumeTouches.remove(normalized);
      final entry = ResumeEntry(
        positionMs: positionMs,
        lastAccessMs: _nextResumeAccess(
          positions[normalized]?.lastAccessMs ?? 0,
        ),
      );
      positions[normalized] = entry;
      _pendingResumeSaves[normalized] = entry;
    }
    if (positions.length > SettingsService.maxResumeEntries) {
      // True LRU eviction: drop the entries whose lastAccessMs is oldest.
      final entries = positions.entries.toList()
        ..sort((a, b) => a.value.lastAccessMs.compareTo(b.value.lastAccessMs));
      final overflow = positions.length - SettingsService.maxResumeEntries;
      for (var i = 0; i < overflow; i++) {
        final key = entries[i].key;
        // Only here: another window may have used this file since. The store
        // drops the oldest entries itself when it saves.
        positions.remove(key);
        _pendingResumeSaves.remove(key);
        _pendingResumeTouches.remove(key);
        if (_schemaMigrationNeedsResumeV1) {
          _removedResumeKeysWhileSchemaPending.add(key);
          _savedResumeKeysWhileSchemaPending.remove(key);
        }
      }
    }
    _resumePositionsCache = Map<String, ResumeEntry>.of(positions);
    _resumeCacheRevision++;
    _scheduleResumePersist();
  }

  void clearAllResumePositions({bool notify = true}) {
    _resumePersistTimer?.cancel();
    _resumePersistTimer = null;
    _resumePersistRequested = false;
    _resumePositionsCache = <String, ResumeEntry>{};
    _pendingResumeSaves.clear();
    _pendingResumeTouches.clear();
    _removedResumeKeys.clear();
    _removedResumeKeysWhileSchemaPending.clear();
    _savedResumeKeysWhileSchemaPending.clear();
    if (_schemaMigrationNeedsResumeV1) {
      _resumeClearedWhileSchemaPending = true;
    }
    _resumeMigrationWritePending = false;
    if (_prefs.containsKey(_kResumePositions)) _resumeLegacyKeyPending = true;
    _resumeClearRequested = true;
    _resumeCacheRevision++;
    if (notify) notifyListeners();
    // flushResumePositions() joins the lane and therefore completes only
    // after an in-flight save followed by this clear.
    unawaited(_persistResumePositions());
  }
}
