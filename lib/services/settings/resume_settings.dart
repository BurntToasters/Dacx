part of '../settings_service.dart';

mixin _ResumeSettings on _SettingsHost {
  final Set<String> _removedResumeKeys = {};
  final Map<String, ResumeEntry> _pendingResumeSaves = {};
  final Map<String, ResumeEntry> _pendingResumeTouches = {};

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

  void _migrateResumePositionsToStore() {
    if (_resumeStore is PrefsResumePositionStore) return;
    if (!_prefs.containsKey(_kResumePositions)) return;
    final legacy = ResumePositionStore.decode(
      _prefs.stringOrNull(_kResumePositions),
    );
    Map<String, ResumeEntry> disk;
    try {
      disk = _resumeStore.load();
    } catch (_) {
      disk = <String, ResumeEntry>{};
    }
    final merged = Map<String, ResumeEntry>.of(disk);
    legacy.forEach((key, entry) {
      final existing = merged[key];
      if (existing == null || entry.lastAccessMs >= existing.lastAccessMs) {
        merged[key] = entry;
        _pendingResumeSaves[key] = entry;
      }
    });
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
    final result = _resumeStore.load();
    _raiseResumeCounter(result);
    _resumePositionsCache = Map<String, ResumeEntry>.of(result);
    return result;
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
    if (_prefs.containsKey(_kResumePositions)) {
      final removed = await _prefs.remove(_kResumePositions);
      if (!removed) {
        throw StateError('Legacy resume positions could not be removed.');
      }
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
    } else {
      _removedResumeKeys.remove(normalized);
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
        positions.remove(key);
        _pendingResumeSaves.remove(key);
        _pendingResumeTouches.remove(key);
        _removedResumeKeys.add(key);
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
