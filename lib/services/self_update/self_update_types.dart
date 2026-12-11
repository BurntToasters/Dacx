part of '../self_update_service.dart';

typedef HttpStreamFn = Future<http.StreamedResponse> Function(
  http.BaseRequest request,
);
typedef ProcessRunFn = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);
typedef WindowsSpawnFn = Future<WindowsSpawnResult> Function(
  String commandLine, {
  String? applicationName,
});
typedef SelfUpdateDownloadFn = Future<void> Function(
  String url,
  File outFile, {
  void Function(SelfUpdateProgress)? onProgress,
});
typedef SelfUpdateFetchTextFn = Future<String> Function(String url);
typedef SelfUpdateFetchBytesFn = Future<List<int>> Function(String url);
typedef ValidateWindowsManifestFn = Future<SelfUpdateResult> Function({
  required List<int> manifestBytes,
  required List<int> signatureBytes,
  required String version,
  required String assetName,
});
typedef MacUpdateInstallFn = Future<Map<String, dynamic>?> Function({
  required String zipUrl,
  required String checksumHex,
  required String installedAppPath,
  required String expectedTeamId,
  required String expectedVersion,
  required bool relaunch,
});

enum SelfUpdateOutcome {
  unsupportedPlatform,
  missingAsset,
  missingChecksums,
  missingSignature,
  downloadFailed,
  checksumMismatch,
  extractionFailed,
  signatureInvalid,
  bundleIdentifierMismatch,
  versionMismatch,
  teamIdMismatch,
  gatekeeperRejected,
  notInApplications,
  spawnFailed,
  spawned,
  cancelled,
}

class SelfUpdateCancelledException implements Exception {
  const SelfUpdateCancelledException();

  @override
  String toString() => 'Update cancelled';
}

class SelfUpdateCancelToken {
  final Completer<void> _cancelled = Completer<void>();
  bool _locked = false;

  bool get isCancelled => _cancelled.isCompleted;
  bool get isLocked => _locked;
  Future<void> get whenCancelled => _cancelled.future;

  bool cancel() {
    if (_locked) return false;
    if (!_cancelled.isCompleted) _cancelled.complete();
    return true;
  }

  void lock() {
    _locked = true;
  }
}

class SelfUpdateResult {
  final SelfUpdateOutcome outcome;
  final String? message;
  const SelfUpdateResult(this.outcome, {this.message});
}

class SelfUpdateProgress {
  final int downloadedBytes;
  final int? totalBytes;
  const SelfUpdateProgress(this.downloadedBytes, this.totalBytes);
  double? get fraction => totalBytes != null && totalBytes! > 0
      ? downloadedBytes / totalBytes!
      : null;
}
