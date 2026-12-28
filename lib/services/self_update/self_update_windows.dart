part of '../self_update_service.dart';

/// Windows self-update pipeline: lease ownership, the private per-attempt
/// directory, signed-artifact verification, helper staging, and handoff.
extension _SelfUpdateWindows on SelfUpdateService {
  Future<SelfUpdateResult> _applyWindows(
    UpdateInfo info, {
    void Function(SelfUpdateProgress)? onProgress,
  }) async {
    final cancelToken = SelfUpdateCancelToken();
    _activeCancel = cancelToken;
    try {
      return await _applyWindowsGuarded(
        info,
        cancelToken,
        onProgress: onProgress,
      );
    } finally {
      cancelToken.lock();
      if (identical(_activeCancel, cancelToken)) _activeCancel = null;
    }
  }

  Future<SelfUpdateResult> _applyWindowsGuarded(
    UpdateInfo info,
    SelfUpdateCancelToken cancelToken, {
    void Function(SelfUpdateProgress)? onProgress,
  }) async {
    final cacheDir = SelfUpdateService.updateCacheDir();
    // Own the update directory before touching its contents. This is the
    // cross-process guard and must stay ahead of cleanup and downloads.
    final lease = await WindowsUpdateLease.tryAcquire(directory: cacheDir);
    if (lease == null) {
      _log(
        'self_update_already_in_progress',
        message: SelfUpdateService.updateInProgressMessage,
        severity: DebugSeverity.warn,
        detailsBuilder: () => {'cache_dir': cacheDir.path},
      );
      return const SelfUpdateResult(
        SelfUpdateOutcome.spawnFailed,
        message: SelfUpdateService.updateInProgressMessage,
      );
    }

    try {
      await _cleanUpdateCache(cacheDir);
      final asset = SelfUpdateService.pickAssetByPattern(
        info.assets,
        RegExp(r'^Dacx-Windows-x64\.msi$', caseSensitive: false),
      );
      final checksums = SelfUpdateService.pickAsset(
        info.assets,
        'SHA256SUMS-Windows-x64.txt',
      );
      final manifest = SelfUpdateService.pickAsset(
        info.assets,
        SelfUpdateService._windowsManifestName,
      );
      final manifestSignature = SelfUpdateService.pickAsset(
        info.assets,
        SelfUpdateService._windowsManifestSignatureName,
      );
      if (asset == null) {
        return const SelfUpdateResult(SelfUpdateOutcome.missingAsset);
      }
      if (checksums == null) {
        return const SelfUpdateResult(SelfUpdateOutcome.missingChecksums);
      }
      if (manifest == null || manifestSignature == null) {
        return const SelfUpdateResult(SelfUpdateOutcome.missingSignature);
      }

      // Private per-attempt directory: a later attempt can never delete or
      // overwrite this MSI, and a successful helper handoff keeps it safe.
      final attemptDir = await _createUpdateAttemptDir(cacheDir);
      if (attemptDir == null) {
        return const SelfUpdateResult(
          SelfUpdateOutcome.spawnFailed,
          message: 'Could not create a private update attempt directory.',
        );
      }
      final msiPath = File(p.join(attemptDir.path, p.basename(asset.name)));
      var spawned = false;
      SelfUpdateResult? result;
      try {
        result = await _installWindowsMsi(
          info,
          cancelToken,
          asset: asset,
          checksums: checksums,
          manifest: manifest,
          manifestSignature: manifestSignature,
          attemptDir: attemptDir,
          msiPath: msiPath,
          onProgress: onProgress,
        );
        spawned = result.outcome == SelfUpdateOutcome.spawned;
        return result;
      } finally {
        // Any outcome other than a successful spawn leaves nothing behind.
        if (!spawned) {
          await _deleteUpdateAttemptDir(
            attemptDir,
            cancelled: result?.outcome == SelfUpdateOutcome.cancelled,
          );
        }
      }
    } finally {
      await lease.release();
    }
  }

  static final _releaseVersion = RegExp(r'^\d+\.\d+\.\d+(?:[-+].*)?$');

  Future<void> _removeInstalledUpdates(String installedVersion) async {
    if (!Platform.isWindows &&
        SelfUpdateService.updateCacheDirOverride == null) {
      return;
    }
    if (!_releaseVersion.hasMatch(installedVersion)) return;
    final cacheDir = SelfUpdateService.updateCacheDir();
    try {
      if (!await cacheDir.exists()) return;
      final finished = <Directory>[
        await for (final entry in cacheDir.list(followLinks: false))
          if (entry is Directory &&
              p.basename(entry.path).startsWith('attempt-') &&
              await _isInstalled(entry, installedVersion))
            entry,
      ];
      if (finished.isEmpty) return;
      final lease = await WindowsUpdateLease.tryAcquire(directory: cacheDir);
      if (lease == null) return;
      try {
        for (final attempt in finished) {
          await _deleteInstalledUpdate(attempt);
        }
      } finally {
        await lease.release();
      }
    } catch (e) {
      _log(
        'self_update_installed_cleanup_failed',
        message: e.toString(),
        severity: DebugSeverity.warn,
      );
    }
  }

  Future<bool> _isInstalled(Directory attempt, String installedVersion) async {
    try {
      final marker = jsonDecode(
        await File(
          p.join(
            attempt.path,
            SelfUpdateService.windowsUpdateHandoffMarkerName,
          ),
        ).readAsString(),
      );
      final target = marker is Map ? marker['target_version'] : null;
      return target is String &&
          _releaseVersion.hasMatch(target) &&
          UpdateService.compareVersions(target, installedVersion) <= 0;
    } on FileSystemException {
      return false;
    } on FormatException {
      return false;
    }
  }

  /// Deletes the marker last: when the helper still runs, the next start tries
  /// again.
  Future<void> _deleteInstalledUpdate(Directory attempt) async {
    var failed = false;
    for (final entry in await attempt.list(followLinks: false).toList()) {
      if (p.basename(entry.path) ==
          SelfUpdateService.windowsUpdateHandoffMarkerName) {
        continue;
      }
      try {
        await entry.delete(recursive: true);
      } on FileSystemException {
        failed = true;
      }
    }
    if (!failed) await attempt.delete(recursive: true);
    _log(
      'self_update_installed_cleanup',
      detailsBuilder: () => {'path': attempt.path, 'complete': !failed},
    );
  }

  Future<Directory?> _createUpdateAttemptDir(Directory cacheDir) async {
    try {
      final startedAtMs = DateTime.now().millisecondsSinceEpoch;
      return await cacheDir.createTemp('attempt-$startedAtMs-');
    } catch (e) {
      _log(
        'self_update_attempt_dir_failed',
        message: e.toString(),
        severity: DebugSeverity.warn,
      );
      return null;
    }
  }

  Future<void> _deleteUpdateAttemptDir(
    Directory attemptDir, {
    bool cancelled = false,
  }) async {
    try {
      final handoffMarker = File(
        p.join(
          attemptDir.path,
          SelfUpdateService.windowsUpdateHandoffMarkerName,
        ),
      );
      if (handoffMarker.existsSync()) {
        // The helper may be live even though the spawn result is unknown.
        _log(
          'self_update_attempt_cleanup_skipped_handoff',
          message: attemptDir.path,
          severity: DebugSeverity.warn,
        );
        return;
      }
      if (attemptDir.existsSync()) await attemptDir.delete(recursive: true);
    } catch (e) {
      _log(
        cancelled
            ? 'self_update_cancel_cleanup_failed'
            : 'self_update_attempt_cleanup_failed',
        message: e.toString(),
        severity: DebugSeverity.warn,
      );
    }
  }

  Future<void> _clearUpdateHandoffMarker(Directory attemptDir) async {
    try {
      final marker = File(
        p.join(
          attemptDir.path,
          SelfUpdateService.windowsUpdateHandoffMarkerName,
        ),
      );
      if (marker.existsSync()) await marker.delete();
    } catch (e) {
      _log(
        'self_update_handoff_marker_clear_failed',
        message: e.toString(),
        severity: DebugSeverity.warn,
      );
    }
  }

  Future<SelfUpdateResult> _installWindowsMsi(
    UpdateInfo info,
    SelfUpdateCancelToken cancelToken, {
    required UpdateAsset asset,
    required UpdateAsset checksums,
    required UpdateAsset manifest,
    required UpdateAsset manifestSignature,
    required Directory attemptDir,
    required File msiPath,
    void Function(SelfUpdateProgress)? onProgress,
  }) async {
    String checksumsBody;
    List<int> manifestBytes;
    List<int> manifestSignatureBytes;
    try {
      await attemptDir.create(recursive: true);
      await _downloadTo(asset.downloadUrl, msiPath, onProgress: onProgress);
      if (cancelToken.isCancelled) {
        return const SelfUpdateResult(SelfUpdateOutcome.cancelled);
      }
      cancelToken.lock();
      checksumsBody = await _fetchText(checksums.downloadUrl);
      manifestBytes = await _fetchBytes(manifest.downloadUrl);
      final manifestSignatureBody = await _fetchText(
        manifestSignature.downloadUrl,
      );
      manifestSignatureBytes = base64Decode(manifestSignatureBody.trim());
    } on SelfUpdateCancelledException {
      return const SelfUpdateResult(SelfUpdateOutcome.cancelled);
    } catch (e) {
      return SelfUpdateResult(
        SelfUpdateOutcome.downloadFailed,
        message: e.toString(),
      );
    }

    final manifestResult = await _validateWindowsManifest(
      manifestBytes: manifestBytes,
      signatureBytes: manifestSignatureBytes,
      version: info.version,
      assetName: asset.name,
    );
    if (manifestResult.outcome != SelfUpdateOutcome.spawned) {
      return manifestResult;
    }

    final expectedHash = SelfUpdateService.parseChecksumsFile(
      checksumsBody,
      asset.name,
    );
    if (expectedHash == null) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.checksumMismatch,
        message: 'No entry for asset in SHA256SUMS file',
      );
    }
    final actualHash = await _computeSha256(msiPath);
    if (actualHash != expectedHash) {
      return SelfUpdateResult(
        SelfUpdateOutcome.checksumMismatch,
        message: 'expected $expectedHash, got $actualHash',
      );
    }

    final manifestHash = SelfUpdateService.hashFromWindowsManifest(
      manifestBytes,
      asset.name,
    );
    if (manifestHash == null) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.checksumMismatch,
        message: 'No MSI entry in signed update manifest',
      );
    }
    if (actualHash != manifestHash) {
      return SelfUpdateResult(
        SelfUpdateOutcome.checksumMismatch,
        message: 'signed manifest expected $manifestHash, got $actualHash',
      );
    }

    final signerThumbprint = SelfUpdateService.normalizeCertificateThumbprint(
      _expectedWindowsSignerThumbprintOverride ??
          SelfUpdateService.expectedWindowsSignerThumbprint,
    );
    final signerPublisher =
        (_expectedWindowsSignerPublisherOverride ??
                SelfUpdateService.expectedWindowsSignerPublisher)
            .trim();
    if (signerThumbprint.isNotEmpty || signerPublisher.isNotEmpty) {
      final signature = await _validateWindowsInstallerSignature(msiPath);
      if (signature.outcome != SelfUpdateOutcome.spawned) {
        return signature;
      }
    }

    final installedHelper = SelfUpdateService.resolveWindowsUpdateHelperPath();
    if (installedHelper == null || installedHelper.isEmpty) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.spawnFailed,
        message:
            'dacx-update-helper.exe is missing next to the application. '
            'Reinstall Dacx from the official MSI.',
      );
    }
    final helperPath = SelfUpdateService.stageWindowsUpdateHelper(
      installedHelperPath: installedHelper,
      updatesDirectory: attemptDir.path,
    );
    if (helperPath == null || helperPath.isEmpty) {
      return const SelfUpdateResult(
        SelfUpdateOutcome.spawnFailed,
        message:
            'Could not copy dacx-update-helper.exe out of Program Files '
            'before installing the update.',
      );
    }

    try {
      await File(
        p.join(
          attemptDir.path,
          SelfUpdateService.windowsUpdateHandoffMarkerName,
        ),
      ).writeAsString(
        jsonEncode({
          'target_version': info.version,
          'started_at_ms': DateTime.now().millisecondsSinceEpoch,
        }),
        flush: true,
      );
    } catch (e) {
      // A partial marker must not strand an attempt that never handed off.
      await _clearUpdateHandoffMarker(attemptDir);
      return SelfUpdateResult(
        SelfUpdateOutcome.spawnFailed,
        message: 'Could not mark the update handoff: $e',
      );
    }

    try {
      final helperCmd = SelfUpdateService.buildWindowsUpdateHelperCommandLine(
        helperPath: helperPath,
        dacxPid: pid,
        msiPath: msiPath.path,
        sha256: actualHash,
        thumbprint: signerThumbprint,
        publisher: signerPublisher,
        exePath: Platform.resolvedExecutable,
        relaunch: true,
      );
      final encoded = SelfUpdateService.encodePowerShellCommand(
        SelfUpdateService.buildWindowsHelperWmiBootstrapScript(helperCmd),
      );
      final commandLine = SelfUpdateService.buildWindowsHelperLaunchCommandLine(
        encoded,
      );
      final spawn = await _windowsSpawn(
        commandLine,
        applicationName: WindowsSystemPaths.powershell(),
      );
      if (!spawn.launched) {
        // No bootstrap process was created, so no helper can own the data.
        await _clearUpdateHandoffMarker(attemptDir);
        return SelfUpdateResult(
          SelfUpdateOutcome.spawnFailed,
          message: spawn.error ?? 'CreateProcessW failed',
        );
      }
      if (spawn.exitCode == null) {
        // The helper may have been created before the bootstrap timed out.
        // Keep the marker so no cleanup path deletes possibly-live data.
        return const SelfUpdateResult(
          SelfUpdateOutcome.spawnFailed,
          message: 'helper bootstrap timed out',
        );
      }
      if (spawn.exitCode != 0) {
        // WMI reported failure, so no helper was created.
        await _clearUpdateHandoffMarker(attemptDir);
        return SelfUpdateResult(
          SelfUpdateOutcome.spawnFailed,
          message: 'helper bootstrap exit ${spawn.exitCode}',
        );
      }
    } catch (e) {
      return SelfUpdateResult(
        SelfUpdateOutcome.spawnFailed,
        message: e.toString(),
      );
    }
    _log(
      'self_update_spawned',
      detailsBuilder: () => {
        'platform': 'windows',
        'msi': msiPath.path,
        'helper': helperPath,
        'pid': pid,
      },
    );
    return const SelfUpdateResult(SelfUpdateOutcome.spawned);
  }
}
