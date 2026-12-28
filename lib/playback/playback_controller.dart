import 'load_queue.dart';
import 'chapter_refresh_gate.dart';
import 'media_session_throttle.dart';

/// Coordinates serialized loads, load-generation tokens, and hot-path throttles
/// extracted from [PlayerScreen] for testability.
class PlaybackController {
  final LoadQueue loadQueue = LoadQueue();
  final ChapterRefreshGate chapterGate = ChapterRefreshGate();
  final MediaSessionPositionThrottle mediaSessionThrottle =
      MediaSessionPositionThrottle();

  int _loadGeneration = 0;

  int get loadGeneration => _loadGeneration;

  /// Allocates a new load generation; returns the token for this open attempt.
  int beginLoad() => ++_loadGeneration;

  bool isLoadCurrent(int generation) =>
      !_disposed && generation == _loadGeneration;

  bool _disposed = false;

  void dispose() {
    _disposed = true;
    loadQueue.dispose();
    mediaSessionThrottle.reset();
    chapterGate.invalidate();
  }
}
