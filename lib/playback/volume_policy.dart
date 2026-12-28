final class ScrollVolumeAccumulator {
  static const double _notchPixels = 50.0;
  static const Duration _idleReset = Duration(milliseconds: 200);
  static const double _step = 5.0;

  double _accumulated = 0;
  Duration? _lastEvent;

  double add(double scrollDeltaY, Duration timestamp) {
    if (scrollDeltaY == 0 || scrollDeltaY.isNaN) return 0;
    final last = _lastEvent;
    if (last != null && timestamp - last >= _idleReset) {
      _accumulated = 0;
    }
    if (_accumulated != 0 && (_accumulated < 0) != (scrollDeltaY < 0)) {
      _accumulated = 0;
    }
    _lastEvent = timestamp;
    _accumulated += scrollDeltaY;
    if (_accumulated.abs() < _notchPixels) return 0;
    final up = _accumulated < 0;
    _accumulated = 0;
    return up ? _step : -_step;
  }
}

/// Result of a mute toggle decision.
class MuteToggleResult {
  const MuteToggleResult({
    required this.newVolume,
    required this.volumeBeforeMute,
  });

  final double newVolume;
  final double volumeBeforeMute;
}

/// Pure volume rules extracted from [PlayerScreen].
abstract final class VolumePolicy {
  static double clampVolume(double volume) => volume.clamp(0.0, 100.0);

  static double adjustVolume({required double current, required double delta}) {
    return clampVolume(current + delta);
  }

  static MuteToggleResult toggleMute({
    required double currentVolume,
    required double volumeBeforeMute,
  }) {
    if (currentVolume > 0) {
      return MuteToggleResult(newVolume: 0, volumeBeforeMute: currentVolume);
    }
    return MuteToggleResult(
      newVolume: volumeBeforeMute,
      volumeBeforeMute: volumeBeforeMute,
    );
  }
}
