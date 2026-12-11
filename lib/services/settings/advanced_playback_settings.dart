part of '../settings_service.dart';

mixin _AdvancedPlaybackSettings on _SettingsHost {
  /// Master gate for the non-minimal playback tools. Stored values remain
  /// intact when this is disabled, but consumers must treat all tools as
  /// inactive and restore mpv defaults.
  bool get advancedPlaybackToolsEnabled =>
      _prefs.boolOrNull(_kAdvancedPlaybackToolsEnabled) ?? false;

  set advancedPlaybackToolsEnabled(bool value) {
    _commitBool(
      _kAdvancedPlaybackToolsEnabled,
      advancedPlaybackToolsEnabled,
      value,
    );
  }

  PlaybackAdjustment playbackAdjustmentFor(String source) {
    final normalized = source.trim();
    if (!_isSafeFilePath(normalized)) return const PlaybackAdjustment();
    final raw = _prefs.stringOrNull(_kPlaybackAdjustments);
    if (raw == null || raw.isEmpty) return const PlaybackAdjustment();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const PlaybackAdjustment();
      if (decoded.length > SettingsService.maxPlaybackAdjustmentSources) {
        return const PlaybackAdjustment();
      }
      final entry = decoded[normalized];
      if (entry is! Map) return const PlaybackAdjustment();
      final audio = entry['a'];
      final subtitle = entry['s'];
      final touched = entry['t'];
      if (audio is! int ||
          subtitle is! int ||
          touched is! int ||
          touched <= 0 ||
          audio.abs() > SettingsService.playbackDelayLimitMs ||
          subtitle.abs() > SettingsService.playbackDelayLimitMs ||
          audio % SettingsService.playbackDelayStepMs != 0 ||
          subtitle % SettingsService.playbackDelayStepMs != 0) {
        return const PlaybackAdjustment();
      }
      return PlaybackAdjustment(audioMs: audio, subtitleMs: subtitle);
    } catch (_) {
      return const PlaybackAdjustment();
    }
  }

  void setPlaybackAdjustment(
    String source, {
    required int audioMs,
    required int subtitleMs,
  }) {
    final normalized = source.trim();
    if (!_isSafeFilePath(normalized)) return;
    final audio =
        ((audioMs / SettingsService.playbackDelayStepMs).round().clamp(
                  -SettingsService.playbackDelayLimitMs ~/
                      SettingsService.playbackDelayStepMs,
                  SettingsService.playbackDelayLimitMs ~/
                      SettingsService.playbackDelayStepMs,
                ) *
                SettingsService.playbackDelayStepMs)
            .toInt();
    final subtitle =
        ((subtitleMs / SettingsService.playbackDelayStepMs).round().clamp(
                  -SettingsService.playbackDelayLimitMs ~/
                      SettingsService.playbackDelayStepMs,
                  SettingsService.playbackDelayLimitMs ~/
                      SettingsService.playbackDelayStepMs,
                ) *
                SettingsService.playbackDelayStepMs)
            .toInt();
    final currentAdjustment = playbackAdjustmentFor(normalized);
    if (currentAdjustment.audioMs == audio &&
        currentAdjustment.subtitleMs == subtitle) {
      return;
    }
    final map = _readPlaybackAdjustmentMap();
    if (audio == 0 && subtitle == 0) {
      map.remove(normalized);
    } else {
      map[normalized] = {'a': audio, 's': subtitle, 't': _nowAccess()};
    }
    _pruneLruMap(map, SettingsService.maxPlaybackAdjustmentSources);
    if (map.isEmpty) {
      _prefs.remove(_kPlaybackAdjustments);
    } else {
      _prefs.setString(_kPlaybackAdjustments, jsonEncode(map));
    }
    notifyListeners();
  }

  Map<String, dynamic> _readPlaybackAdjustmentMap() {
    final raw = _prefs.stringOrNull(_kPlaybackAdjustments);
    if (raw == null || raw.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, dynamic>{};
      if (decoded.length > SettingsService.maxPlaybackAdjustmentSources) {
        return <String, dynamic>{};
      }
      final result = <String, dynamic>{};
      decoded.forEach((key, value) {
        if (key is! String || !_isSafeFilePath(key) || value is! Map) return;
        final a = value['a'];
        final s = value['s'];
        final t = value['t'];
        if (a is int &&
            s is int &&
            t is int &&
            a.abs() <= SettingsService.playbackDelayLimitMs &&
            s.abs() <= SettingsService.playbackDelayLimitMs &&
            a % SettingsService.playbackDelayStepMs == 0 &&
            s % SettingsService.playbackDelayStepMs == 0 &&
            t > 0) {
          result[key] = {'a': a, 's': s, 't': t};
        }
      });
      return result;
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  int _nowAccess() => DateTime.now().microsecondsSinceEpoch;

  void _pruneLruMap(Map<String, dynamic> map, int limit) {
    if (map.length <= limit) return;
    final ordered = map.entries.toList()
      ..sort((a, b) {
        final at = (a.value is Map ? a.value['t'] : null) as int? ?? 0;
        final bt = (b.value is Map ? b.value['t'] : null) as int? ?? 0;
        return at.compareTo(bt);
      });
    for (var i = 0; i < map.length - limit; i++) {
      map.remove(ordered[i].key);
    }
  }

  void addPlaybackMarker(String source, PlaybackMarker marker) {
    final normalized = source.trim();
    if (!_isSafeFilePath(normalized) ||
        marker.positionMs < 0 ||
        marker.positionMs > SettingsService.playbackMarkerPositionLimitMs ||
        marker.id.isEmpty ||
        marker.id.length > 128 ||
        !SettingsService._isSafeMarkerId(marker.id) ||
        !SettingsService._isSafeMarkerLabel(marker.label)) {
      return;
    }
    final existing = playbackMarkersFor(normalized)
        .where((value) => value.id == marker.id)
        .firstOrNull;
    if (existing != null &&
        existing.positionMs == marker.positionMs &&
        existing.label == marker.label) {
      return;
    }
    final map = _readPlaybackMarkerMap();
    final entry =
        map[normalized] as Map<String, dynamic>? ??
        <String, dynamic>{'t': _nowAccess(), 'markers': <dynamic>[]};
    final markers = (entry['markers'] as List<dynamic>? ?? <dynamic>[])
      ..removeWhere((value) => value is Map && value['id'] == marker.id);
    markers.add({
      'id': marker.id,
      'p': marker.positionMs,
      'label': marker.label,
    });
    if (markers.length > SettingsService.maxPlaybackMarkersPerSource) {
      markers.removeRange(
        0,
        markers.length - SettingsService.maxPlaybackMarkersPerSource,
      );
    }
    entry['t'] = _nowAccess();
    entry['markers'] = markers;
    map[normalized] = entry;
    _pruneLruMap(map, SettingsService.maxPlaybackMarkerSources);
    _writePlaybackMarkerMap(map);
    notifyListeners();
  }

  void updatePlaybackMarker(
    String source,
    String id, {
    String? label,
    int? positionMs,
  }) {
    final markers = playbackMarkersFor(source);
    final current = markers.where((marker) => marker.id == id).firstOrNull;
    if (current == null) return;
    final next = current.copyWith(label: label, positionMs: positionMs);
    if (next.label == current.label && next.positionMs == current.positionMs) {
      return;
    }
    removePlaybackMarker(source, id, notify: false);
    addPlaybackMarker(source, next);
  }

  void removePlaybackMarker(String source, String id, {bool notify = true}) {
    final normalized = source.trim();
    if (!_isSafeFilePath(normalized)) return;
    final map = _readPlaybackMarkerMap();
    final entry = map[normalized];
    if (entry is! Map || entry['markers'] is! List) return;
    final hasMarker = (entry['markers'] as List).any(
      (value) => value is Map && value['id'] == id,
    );
    if (!hasMarker) return;
    final markers = (entry['markers'] as List).where((value) {
      return value is! Map || value['id'] != id;
    }).toList();
    if (markers.isEmpty) {
      map.remove(normalized);
    } else {
      entry['markers'] = markers;
      entry['t'] = _nowAccess();
    }
    _writePlaybackMarkerMap(map);
    if (notify) notifyListeners();
  }

  Map<String, dynamic> _readPlaybackMarkerMap() {
    final raw = _prefs.stringOrNull(_kPlaybackMarkers);
    if (raw == null || raw.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, dynamic>{};
      if (decoded.length > SettingsService.maxPlaybackMarkerSources) {
        return <String, dynamic>{};
      }
      final result = <String, dynamic>{};
      decoded.forEach((key, value) {
        if (key is! String || !_isSafeFilePath(key) || value is! Map) return;
        final t = value['t'];
        final markers = value['markers'];
        if (t is! int ||
            t <= 0 ||
            markers is! List ||
            markers.length > SettingsService.maxPlaybackMarkersPerSource) {
          return;
        }
        result[key] = {
          't': t,
          'markers': markers
              .whereType<Map>()
              .where((marker) {
                final id = marker['id'];
                final p = marker['p'];
                final label = marker['label'];
                return id is String &&
                    id.isNotEmpty &&
                    id.length <= 128 &&
                    SettingsService._isSafeMarkerId(id) &&
                    p is int &&
                    p >= 0 &&
                    p <= SettingsService.playbackMarkerPositionLimitMs &&
                    label is String &&
                    SettingsService._isSafeMarkerLabel(label);
              })
              .take(SettingsService.maxPlaybackMarkersPerSource)
              .map(
                (marker) => {
                  'id': marker['id'],
                  'p': marker['p'],
                  'label': marker['label'],
                },
              )
              .toList(),
        };
      });
      return result;
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  void _writePlaybackMarkerMap(Map<String, dynamic> map) {
    if (map.isEmpty) {
      _prefs.remove(_kPlaybackMarkers);
    } else {
      _prefs.setString(_kPlaybackMarkers, jsonEncode(map));
    }
  }

  @override
  List<PlaybackMarker> playbackMarkersFor(String source) {
    final normalized = source.trim();
    if (!_isSafeFilePath(normalized)) return const [];
    final raw = _prefs.stringOrNull(_kPlaybackMarkers);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const [];
      if (decoded.length > SettingsService.maxPlaybackMarkerSources) {
        return const [];
      }
      final entry = decoded[normalized];
      if (entry is! Map ||
          entry['t'] is! int ||
          (entry['t'] as int) <= 0 ||
          entry['markers'] is! List ||
          (entry['markers'] as List).length >
              SettingsService.maxPlaybackMarkersPerSource) {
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
            !SettingsService._isSafeMarkerId(id) ||
            position is! int ||
            position < 0 ||
            position > SettingsService.playbackMarkerPositionLimitMs ||
            label is! String ||
            !SettingsService._isSafeMarkerLabel(label)) {
          continue;
        }
        markers.add(PlaybackMarker(id: id, positionMs: position, label: label));
        if (markers.length >= SettingsService.maxPlaybackMarkersPerSource) {
          break;
        }
      }
      return List<PlaybackMarker>.unmodifiable(markers);
    } catch (_) {
      return const [];
    }
  }
}
