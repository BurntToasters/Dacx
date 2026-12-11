part of '../settings_service.dart';

abstract class _SettingsHost extends ChangeNotifier {
  SharedPreferences get _prefs;
  ResumePositionStore get _resumeStore;
  bool _commitBool(String key, bool current, bool value);
  bool _commitDeferred(String key, Object current, Object value);
  double? _readDouble(String key);
  int? _readInt(String key);
  String? _readString(String key);
  bool _isSafeDirectoryPath(String value);
  bool _isSafeFilePath(String value);
  String? get screenshotDir;
  bool get resumePlaybackEnabled;
  bool get _schemaMigrationNeedsResumeV1;
  void _migrateResumePositionsToStore();
  List<PlaybackMarker> playbackMarkersFor(String source);
}
