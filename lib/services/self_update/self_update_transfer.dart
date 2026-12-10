part of '../self_update_service.dart';

extension _SelfUpdateTransfer on SelfUpdateService {
  /// Downloads [url] to [outFile] streaming, calling [onProgress] periodically.
  /// Throws on HTTP error.
  Future<void> _downloadTo(
    String url,
    File outFile, {
    void Function(SelfUpdateProgress)? onProgress,
  }) {
    final override = _downloadToOverride;
    if (override != null) {
      return override(url, outFile, onProgress: onProgress);
    }
    return _downloadToImpl(
      url,
      outFile,
      onProgress: onProgress,
      cancelToken: _activeCancel,
    );
  }

  Future<void> _downloadToImpl(
    String url,
    File outFile, {
    void Function(SelfUpdateProgress)? onProgress,
    SelfUpdateCancelToken? cancelToken,
  }) async {
    if (cancelToken != null && cancelToken.isCancelled) {
      throw const SelfUpdateCancelledException();
    }
    await outFile.parent.create(recursive: true);
    final request = _sendAllowedGet(url, timeout: const Duration(minutes: 5));
    final http.StreamedResponse resp;
    if (cancelToken == null) {
      resp = await request;
    } else {
      final raced = await Future.any<http.StreamedResponse?>([
        request,
        cancelToken.whenCancelled.then<http.StreamedResponse?>((_) => null),
      ]);
      if (raced == null) {
        unawaited(
          request.then<void>(
            (response) => response.stream.listen(null).cancel(),
            onError: (Object _) {},
          ),
        );
        throw const SelfUpdateCancelledException();
      }
      resp = raced;
    }
    if (resp.statusCode != 200) {
      throw StateError('HTTP ${resp.statusCode} from $url');
    }
    final total = resp.contentLength;
    var downloaded = 0;
    final sink = outFile.openWrite();
    var completed = false;
    try {
      final done = Completer<void>();
      final subscription = resp.stream.listen(
        (chunk) {
          sink.add(chunk);
          downloaded += chunk.length;
          onProgress?.call(SelfUpdateProgress(downloaded, total));
        },
        onError: (Object error, StackTrace stack) {
          if (!done.isCompleted) done.completeError(error, stack);
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );
      if (cancelToken != null) {
        unawaited(
          cancelToken.whenCancelled.then<void>((_) async {
            if (done.isCompleted) return;
            await subscription.cancel();
            if (!done.isCompleted) {
              done.completeError(const SelfUpdateCancelledException());
            }
          }),
        );
      }
      await done.future;
      completed = true;
    } finally {
      await sink.flush();
      await sink.close();
      if (!completed) {
        // Drop the partial download so a stalled or failed transfer never
        // lingers in the update cache.
        try {
          await outFile.delete();
        } catch (e) {
          _log(
            'self_update_partial_download_delete_failed',
            message: e.toString(),
            severity: DebugSeverity.warn,
          );
        }
      }
    }
  }

  /// Computes hex SHA256 of [file] by streaming the bytes through digest.
  Future<String> _computeSha256(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString().toLowerCase();
  }

  /// Fetches [url] as text. Throws on HTTP error.
  Future<String> _fetchText(String url) {
    final override = _fetchTextOverride;
    if (override != null) return override(url);
    return _fetchTextImpl(url);
  }

  Future<String> _fetchTextImpl(String url) async {
    final resp = await _sendAllowedGet(
      url,
      timeout: const Duration(seconds: 30),
    );
    if (resp.statusCode != 200) {
      throw StateError('HTTP ${resp.statusCode} from $url');
    }
    return utf8.decode(await resp.stream.toBytes());
  }

  Future<List<int>> _fetchBytes(String url) {
    final override = _fetchBytesOverride;
    if (override != null) return override(url);
    return _fetchBytesImpl(url);
  }

  Future<List<int>> _fetchBytesImpl(String url) async {
    final resp = await _sendAllowedGet(
      url,
      timeout: const Duration(seconds: 30),
    );
    if (resp.statusCode != 200) {
      throw StateError('HTTP ${resp.statusCode} from $url');
    }
    return resp.stream.toBytes();
  }

  Future<http.StreamedResponse> _sendAllowedGet(
    String url, {
    required Duration timeout,
  }) {
    return fetchAllowedGetFollowingRedirects(
      url: url,
      timeout: timeout,
      httpStream: _httpStream,
      isAllowedUrl: SelfUpdateService.isAllowedDownloadUrl,
      maxRedirects: SelfUpdateService._maxDownloadRedirects,
    );
  }

  /// Attempt directories are named `attempt-<epochMs>-<random>`, so
  /// pre-handoff crash leftovers are bounded by their start time even if a
  /// late write touches the directory mtime. Handoff-marked directories are
  /// excluded by the caller before this check. Unknown/legacy names fall back
  /// to the mtime.
  bool _attemptDirIsStale(Directory dir, String name, DateTime cutoff) {
    final parts = name.split('-');
    if (parts.length >= 3) {
      final startedAtMs = int.tryParse(parts[1]);
      if (startedAtMs != null) {
        final startedAt = DateTime.fromMillisecondsSinceEpoch(startedAtMs);
        return !startedAt.isAfter(cutoff);
      }
    }
    return !dir.statSync().modified.isAfter(cutoff);
  }

  /// Sweeps only pre-handoff crash leftovers and legacy fixed-name artifacts.
  /// The caller owns the update-directory lease, but the lease is released
  /// when spawn succeeds while the helper may still own the attempt directory.
  /// Therefore any attempt directory carrying the handoff marker is never
  /// swept, regardless of age or clock changes.
  Future<void> _cleanUpdateCache(Directory dir) async {
    try {
      if (!dir.existsSync()) return;
      final cutoff = DateTime.now().subtract(
        SelfUpdateService._staleUpdateArtifactMaxAge,
      );
      for (final entity in dir.listSync()) {
        final name = p.basename(entity.path).toLowerCase();
        try {
          if (entity is Directory) {
            final isAttempt = name.startsWith('attempt-');
            if (!isAttempt && name != 'extracted') continue;
            if (isAttempt) {
              final handoffMarker = File(
                p.join(
                  entity.path,
                  SelfUpdateService.windowsUpdateHandoffMarkerName,
                ),
              );
              if (handoffMarker.existsSync()) continue;
              if (!_attemptDirIsStale(entity, name, cutoff)) continue;
            }
            entity.deleteSync(recursive: true);
          } else if (entity is File) {
            final isLegacy =
                name.endsWith('.msi') ||
                name.endsWith('.zip') ||
                name.endsWith('.ps1') ||
                name.endsWith('.vbs');
            if (!isLegacy) continue;
            entity.deleteSync();
          }
        } catch (e) {
          // A live Windows helper denies delete sharing on its MSI; leave it.
          _log(
            'self_update_cache_clean_failed',
            message: e.toString(),
            severity: DebugSeverity.warn,
          );
        }
      }
    } catch (e) {
      _log(
        'self_update_cache_clean_failed',
        message: e.toString(),
        severity: DebugSeverity.warn,
      );
    }
  }
}
